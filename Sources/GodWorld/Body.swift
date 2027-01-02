import Foundation
import simd
import VoxelEngine
import WorldSim

/// Bodies, characters and lines of descent: what sets beings apart, what they need, how they feel, love, multiply, grow and grow old.
public final class BodyDomain: Domain {
    public static let name = "body", powers: [Power] = [], urges = BodyMind.urges, entries = linked(BodyTraits.all + BodyMakes.all + BodyGenes.all + BodyFoods.all + BodyMind.entries + snowEntries)
    /// Ties that the code makes and no rule shows: chance hands out and swaps traits, diets decide what is eaten, a meal fills, brains carry the talking.
    private static func linked(_ all: [Entry]) -> [Entry] { let chance = ["gene.\(BodyGenes.jumper)", "make.mirror"], swaps = ["gene.\(BodyGenes.jumper)", "make.restless"]
        let to: [String: [String]] = ["make.speech": ["urge.body.farchat"], "make.farspeakers": ["urge.body.farchat"], "make.dreamwalkers": ["urge.body.dreamwalk", "food.dreams"], "make.sunnyside": ["make.feeling"], "trait.coldhearted": ["make.feeling"], "trait.bookish": ["make.memory"], "trait.bubbleborn": ["status.shielded", "urge.body.hitback"], "urge.body.flee": ["urge.body.look"], "urge.body.fight": ["trait.veteran", "trait.giantslayer"], "urge.body.hitback": ["trait.giantslayer"], "make.uplifted": ["make.reason", "make.memory", "make.feeling", "make.speech"], "make.reason": ["urge.body.potter", "urge.body.stand"]]
        return all.map { e in var e = e; e.affects += (to[e.key] ?? []).filter { !e.affects.contains($0) }; var from: [String] = []
            if e.kind == .trait, e.inborn > 0 { from = chance } else if e.kind == .make, e.group != "Mind", e.group != "How many" { from = swaps } else if e.kind == .food { e.affects.append("status.justfed"); if let g = Good(rawValue: e.id) { from = BodyMakes.diets.filter { BodyFoods.suits(g, $0.diet) }.map { "make." + $0.id } } }
            if BodyMakes.births.contains(e.id), e.kind == .make { e.affects += ["status.afterglow", BodyMakes.births.prefix(2).contains(e.id) ? "urge.body.court" : "urge.body.solo"] }
            e.affectedBy += from.filter { $0 != e.key && !e.affectedBy.contains($0) }; return e } }
    public static let laws = [Law("body.hunger", "Bodies", "Hunger", "Everybody needs to eat. Off: nobody does, and nobody cooks either.", true), Law("body.age", "Bodies", "Old age", "Lives end. Off: birthdays without consequences.", true), Law("body.births", "Bodies", "Children", "Peoples have children.", true), Law("body.littleones", "Bodies", "Young animals", "Beasts have young.", true),
        Law("body.scramble", "Bodies", "Tangled genes", "New makes are woven from whatever is in the drawer.", false), Law("body.oddmakes", "Bodies", "Odd makes", "New makes come with a surprise or two.", false), Law("body.splits", "Bodies", "New makes split off", "Now and then a child founds a make of its own.", true)]
    /// Learned in life, `Soul.skills` in this order.
    static let skills: [Stat] = [.diplomacy, .warfare, .stewardship, .wits]
    enum Due: String, Codable { case egg, belly, bud, root, marked, swapped }
    /// What this part alone knows of somebody.
    struct More: Codable { var dirt: Float = 0, birthday = 0, due: Double?, kind = Due.belly, sire: BodyID?, foe: BodyID?, foeUntil = 0.0, isHidden = false, isAsleep = false, grave: SIMD2<Float>?, lastBirth = -1e9; var preference: UInt8?, singleSince: Double?
        var feeding: BodyID?, waitingFor: BodyID?, ration: Good?, avoiding: String?
        /// Years at each trade; what it is living through; which great events already left their mark; why it has a trait.
        var trades: [String: Double]?, past: Past?, marks: [String]?, why: [TraitID: String]?
        /// Since when it has its lover, and whom it mourns.
        var wed: Double?, graveOf: BodyID?
        /// Children it outlived. They do not count towards a full house.
        var buried: Int?
        /// A decision holds for this pregnancy. Only the last family crisis is singled out in the life story.
        var carriedOn: Bool?, kinStory: String?
        /// Lost a tooth in a fight, and has not had it seen to.
        var isGapped: Bool?
        /// Whoever goes off at the end feels old age coming: when it is over. And whether the goodbyes are said.
        var last: Double?, hasParted: Bool? }
    /// How long, or how often, until it is grown. Of a grown-up only hunger and battles are counted.
    struct Past: Codable { var hungry: Float = 0, scared: Float = 0, lonely: Float = 0, played: Float = 0, lost: Float = 0, battles: Float = 0, famine: Float = 0, lastBattle = -1e9 }
    // Shared by would-be helpers. A newly unhappy person becomes visible at
    // the next census; a candidate is still checked in person before setting out.
    var needsComfort = true
    var more: [BodyID: More] = [:], acts: [BodyID: BodyMind.Act] = [:], crowd: [String: Int] = [:]
    /// What somebody was busy with when something more urgent came up.
    var paused: [BodyID: BodyMind.Act] = [:]
    /// Makes as they were when last worked out, to notice changes whoever makes them.
    var settled: [Ref: (traits: Set<String>, genes: [String])] = [:]
    /// Where something worth a look happened, the newest at the end.
    var sights: [(at: SIMD2<Float>, time: Double)] = []
    /// Somebody's last moments are worked out only once, though the body lies there longer.
    var beat = 1.0
    public init() {}
    public func begin(_ r: Realm) { r.feeder = { [unowned self, unowned r] id, good in eat(id, good, r) }; r.thinker = { [unowned r] id in r.can(id, .reason) } }
    private struct Kept: Codable { var ids: [BodyID], more: [More] }
    public func save(_ r: Realm) throws -> Data { let ids = more.keys.sorted(); return try PropertyListEncoder.binary.encode(Kept(ids: ids, more: ids.map { more[$0]! })) }
    public func load(_ d: Data, _ r: Realm) throws { begin(r); more = [:]; acts = [:]; paused = [:]; settled = [:]; sights = []; lastTime = r.time
        for (g, x) in r.groups where x.ended == nil { if let m = x.make, !m.genes.isEmpty, !Self.isHollow(x.traits) { settled[g] = (x.traits, m.genes) } }
        defer { muster(r) }; guard !d.isEmpty else { return }; let k = try PropertyListDecoder().decode(Kept.self, from: d)
        for (id, m) in zip(k.ids, k.more) { if let now = r.reborn[id] { var m = m; m.sire = m.sire.flatMap { r.reborn[$0] }; m.foe = m.foe.flatMap { r.reborn[$0] }; m.feeding = m.feeding.flatMap { r.reborn[$0] }; m.waitingFor = m.waitingFor.flatMap { r.reborn[$0] }; m.graveOf = m.graveOf.flatMap { r.reborn[$0] }; more[now] = m; if m.isHidden { r.people.hide(now, true) } } } }

    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { act(urge, id, r) }
    private var lastTime = 0.0
    public func step(_ r: Realm) { beat = max(0, min(20, (r.time - lastTime) * 30)); lastTime = r.time
        for t in r.tidings { hear(t, r) }
        let n = Int(r.steps % 30); if n == 0 { muster(r); melt(r) }
        for id in r.rota[n] where !r.held.contains(id) { pulse(id, r) }
        if n == 7 { for id in more.keys.filter({ r.souls[$0] == nil }) { more[id] = nil }; for id in acts.keys.filter({ r.souls[$0] == nil }) { acts[id] = nil }; for id in paused.keys.filter({ r.souls[$0] == nil || r.time - paused[$0]!.left > BodyMind.patience }) { paused[id] = nil } } }
    /// How many of each kind there are, once a second; and makes nobody belongs to any more close their book.
    private func muster(_ r: Realm) { var all: [String: Int] = [:]; needsComfort = false
        for (id, s) in r.souls where !r.dead.contains(id) {
            if !needsComfort, s.mood < -0.25 || s.statuses["mourning"] != nil { needsComfort = true }
            all[s.species, default: 0] += 1; if let m = more[id], m.due != nil, m.kind == .belly || m.kind == .bud || m.kind == .root { all[s.species, default: 0] += 1 } }; crowd = all
        for g in r.groups.values.filter({ $0.kind == .make && $0.ended == nil }).map(\.id).sorted() {
            if r.years - r.groups[g]!.founded > 0.5, (r.members[g] ?? []).isEmpty { r.end(g); settled[g] = nil } else { settle(g, r) }
        } }

    // MARK: Once a second for each
    private func pulse(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), var s = r.souls[id] else { return }
        if s.isEgg { if more[id]?.due == nil { more[id, default: More()].due = r.time + 3 * Realm.month; more[id]!.kind = .egg }; if more[id]!.due! <= r.time { hatch(id, r) }; return }
        if s.turnsBack == nil, s[.make] == 0, let k = Lore.species[s.species], k.birth != .made, k.birth != .none { welcome(id, r); s = r.souls[id]! }
        let st = r.stats(id), diet = r.diet(id), asleep = r.has(status: "asleep", id), p = r.place(id), tile = p.flatMap(r.land.index), t = tile.map { r.land[$0] }, isIn = r.people.being(id)?.isIndoors ?? false, b = Float(beat), full = max(1, st[.health])
        let isBorn = Lore.species[s.species].map { $0.birth != .made && $0.birth != .none } ?? false, isPerson = r.has(id, tag: .person), hasHunger = r.isLaw("body.hunger"); var m = more[id] ?? More(birthday: Int(r.years - s.born))
        // Food, blood and current: whoever lives on one of them alone does without the others.
        let drain = asleep ? (r.isMade(id, "dreamsaver") ? 0 : 0.4) : Float(1), was = s.needs, old = r.build(id)?.old ?? 0
        if let l = s.lover, !r.isAlive(l) || (r.souls[l]?.lover.map { $0 != id } ?? false) { s.lover = nil; r.souls[id]!.lover = nil }
        if isPerson, s.isGrown {
            if m.preference == nil { m.preference = preference(id) }
            if s.lover != nil || s.statuses["mourning"] != nil { m.singleSince = nil }
            else if m.singleSince == nil { m.singleSince = r.time }
        }
        if let f = s.friend, r.souls[f] == nil { r.souls[id]!.friend = nil }
        if hasHunger, !diet.subtracting([.blood, .current, .souls]).isEmpty { s[.food] -= b / 120 * st[.hunger] * drain } else { s[.food] = 1 }
        if hasHunger, diet.contains(.blood) || s.traits.contains("vampirism") { s[.blood] -= b / 240 * drain } else { s[.blood] = 1 }
        if hasHunger, diet.contains(.current) || s.traits.contains("currentfed") { s[.current] -= b / 200 * drain } else { s[.current] = 1 }
        if isBorn { s[.sleep] += asleep ? b / 30 : -b / 150 * (1 + 0.5 * old) }
        if isPerson, r.can(id, .feeling) { s[.company] -= b / 240 }
        // Faith wears off like a meal, only slower: some eight years with nothing to show for it.
        if isPerson { s[.belief] -= b / 480 }
        if let t { let h = Float(t.heat) / 100 - Float(t.frost) / 255; s[.warmth] += isIn || h > -0.15 || r.has(id, tag: .cold) || r.has(id, tag: .beast) && (asleep || m.isHidden || isSnug(id, s, p, t, r)) ? 0.05 * b : h * b / 15 }
        s[.safety] += 0.02 * b
        // Mood drifts to where the needs would have it.
        if isPerson { let worst = min(s[.food], s[.sleep], s[.company] + 0.2, s[.warmth]), base = worst < 0.25 ? -0.4 : (s[.food] + s[.sleep] + s[.company]) / 3 - 0.55; s.mood += (base - s.mood) * min(1, 0.012 * b) }
        if let t { m.dirt = min(1, m.dirt + b * (0.002 + (t.taint > 25 || tile.map { r.level(.blood, at: $0) > 40.0 / 255 } == true ? 0.05 : 0))) }
        let nutrition = s.nutrition ?? s[.food]
        r.souls[id]!.nutrition = nutrition + (s[.food] - nutrition) * min(1, b / Float(Realm.year))
        r.souls[id]!.needs = s.needs; r.souls[id]!.mood = s.mood
        // What a childhood was like shows once it is over. A grown-up remembers a famine after the first full plate.
        var cameThrough = false
        if isPerson, !s.isGrown {
            var x = m.past ?? Past()
            if s[.food] < 0.25 { x.hungry += b }; if s[.safety] < 0.35 { x.scared += b }; if s[.company] < 0.15 { x.lonely += b }; if s.urge == "body.play" || s.urge == "body.snow" { x.played += b }
            m.past = x
        } else if isPerson, hasHunger {
            if s[.food] < 0.12 { var x = m.past ?? Past(); x.famine += b; m.past = x }
            else if s[.food] > 0.5, let n = m.past?.famine, n > 0 { m.past!.famine = 0; cameThrough = n >= 15 }
        }
        if isPerson, !s.isEgg, hasHunger, s[.food] < 0.35 || m.feeding != nil { provisions(id, s, &m, r) }
        if s[.food] <= 0 || s[.blood] <= 0 || s[.current] <= 0 { if was[Need.food.rawValue] > 0, s[.food] <= 0 { r.tell(Tiding(.starved, id, at: p)); muse(id, "starving", r) }; r.afflict(id, "starving", for: 3); r.harm(id, full / 60 * b, .hunger); guard r.isAlive(id) else { more[id] = m; return } }
        // Replacing lost blood takes rest and nourishment; a still-open
        // wound, an empty stomach or a night on watch prevents recovery.
        if asleep, s.statuses["pale"] != nil, s.statuses["bleeding"] == nil, s[.food] > 0.5, s[.warmth] > 0.4,
           let health = r.people.being(id)?.health, health < 1 {
            r.mend(id, full * b * (s[.food] - 0.5) / Float(Realm.year), by: nil)
        }
        // Everything that lives mends by itself, slowly, while it is fed, warm and left alone. A bed does three times as much.
        if isBorn, r.has(id, tag: .living), s[.food] > 0.4, s[.safety] > 0.5, s[.warmth] > 0.3, let health = r.people.being(id)?.health, health < 1,
           !s.statuses.contains(where: { $0.value > r.time && (Self.festers.contains($0.key) || Illnesses.byStatus[$0.key] != nil) }) {
            r.mend(id, full * b / (asleep ? 80 : 240) * st[.healing] * (1 - 0.5 * old), by: nil)
        }
        if s[.warmth] <= 0, !r.has(id, "frostproof") { r.harm(id, full / 80 * b, .frost); if r.dice.roll() < 0.05 { muse(id, "cold", r) }; guard r.isAlive(id) else { more[id] = m; return } }
        if s[.sleep] <= 0, !asleep { r.afflict(id, "asleep", for: 8); muse(id, "dropped", r) }
        // Asleep and awake again.


        if asleep { m.isAsleep = true } else if m.isAsleep { m.isAsleep = false; wake(id, r) }
        if m.isHidden, !asleep, !s.urge.hasSuffix("sleep"), !s.urge.hasSuffix("nap") { m.isHidden = false; r.people.hide(id, false) }
        if m.foe != nil, m.foeUntil < r.time { m.foe = nil }
        let age = r.years - s.born, span = Double(st[.lifespan])
        if !s.isGrown, age >= Self.grownAt(span) { more[id] = m; growUp(id, r); m = more[id] ?? m }
        let isBirthday = Int(age) > m.birthday
        if isBirthday { m.birthday = Int(age); if !s.office.isEmpty { learn(id, 8, r); teach(id, .stewardship, r) }; if s.isGrown, isPerson, r.dice.roll() < 0.05 { muse(id, "birthday", r) } }
        if isBirthday || cameThrough {
            more[id] = m
            if cameThrough { mark(id, "famine", ["generous", "greedy", "secondhelpings"], "Lived through a hungry year", r) }
            if isBirthday { older(id, r) }
            m = more[id] ?? m
        }
        // Whoever whistles, or curses, does it over the work.
        if isPerson, s.mood > 0.25 || s.mood < -0.2, !asleep, !s.job.isEmpty, s.urge.hasPrefix("towns."), s.urge.hasSuffix(s.job) {
            let isMerry = s.mood > 0, urge = isMerry ? "body.sing" : "body.swear"
            if !s.hushed.contains(urge), r.dice.roll() < 0.01 * b * (r.build(id)?.urges[urge] ?? 0) { r.afflict(id, isMerry ? "singing" : "swearing", for: 5); muse(id, isMerry ? "sang" : "swore", r, much: 0.3) }
        }
        if let due = m.due, due <= r.time, s.turnsBack == nil { m.due = nil; let kind = m.kind, sire = m.sire; m.sire = nil; more[id] = m; arrive(id, kind, sire, r); return }
        more[id] = m
        if m.due != nil, m.kind == .belly, m.carriedOn != true, isPerson, s.turnsBack == nil {
            considerPregnancy(id, s, m, r)
        }
        if isPerson, s.isGrown, let p { brink(id, s, at: p, r) }
        if isPerson, s.isGrown, !isIn, !asleep, m.feeding == nil { socialCall(id, s, m, r) }
        let isOver = r.isLaw("body.age") && isBorn && !s.traits.contains("immortal") && age > span
        if let last = more[id]?.last { if !isOver || last <= r.time { more[id]?.last = nil; if isOver { expire(id, r) } } }
        else if isOver, r.dice.roll() < Float((0.02 + 2 * (age / max(1, span) - 1)) / 60 * beat) { if isPerson, s.isGrown, fuse(s, r) > 0 { more[id]?.last = r.time + Self.notice } else { expire(id, r) } } }
    static func grownAt(_ span: Double) -> Double { max(0.5, min(14, span * 0.15)) }
    /// Nothing heals over while one of these goes on. Pale people have their own way back.
    private static let festers: Set<StatusID> = ["bleeding", "burning", "poisoned", "starving", "pale"]
    /// An animal keeps warm where its kind belongs, and among its own.
    private func isSnug(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>?, _ t: Tile, _ r: Realm) -> Bool {
        if Lore.species[s.species]?.biomes.contains(t.biome) == true { return true }
        guard let p else { return false }; var n = 0
        r.people.near(p, 2.5) { if $0.id != id, !$0.isDead, r.souls[$0.id]?.species == s.species { n += 1 }; return n < 2 }
        return n >= 2
    }

    // MARK: What happened
    private func hear(_ t: Tiding, _ r: Realm) { if let p = t.at, [.blast, .struck, .discovered, .crowned, .built, .spell, .feasted, .disaster, .founded].contains(t.event) { sights.append((p, r.time)); if sights.count > 12 { sights.removeFirst() } }
        // Whoever mourns goes where the grave is, not where it happened.
        if t.event == .buried, let dead = t.who, let p = t.at { for (id, m) in more where m.graveOf == dead { more[id]!.grave = p } }
        guard let id = t.who, r.souls[id] != nil else { return }; let isBody = r.isAlive(id)
        switch t.event {
        case .born: // Whoever comes from nowhere is grown and has a past; whoever has a mother is a child.
            if let s = r.souls[id], s.mother == nil, s.father == nil, s.isGrown, !s.isEgg, !HorrorDomain.lesser.contains(s.species), abs(r.years - s.born) < 0.2 { let span = s.species == "vampire" ? r.lifespan("human") : s.traits.contains("vampirism") ? r.lifespan(s.species) : Double(r.stats(id)[.lifespan]), a = Self.grownAt(span); r.souls[id]!.born -= a + (span * 0.45 - a) * Double(r.dice.roll()); if s.turnsBack == nil, s[.make] == 0, let k = Lore.species[s.species], k.birth != .made, k.birth != .none { welcome(id, r) } }
        case .turned: if r.souls[id]!.turnsBack == nil, let g = r.groups[r.souls[id]![.make]]?.make, g.species != r.souls[id]!.species {
            more[id]?.due = nil; more[id]?.sire = nil; more[id]?.carriedOn = nil; for k in ["pregnant", "budding", "rooting"] { r.cure(id, k) }; r.join(id, .make, 0) }
        case .hurt, .bitten: if isBody { scare(id, t, r) }
            guard isBody, let by = t.other, by != id, r.souls[by] != nil, ![Wound.hunger, .age, .sickness, .drowning, .hand].contains(t.cause) else { if isBody, t.cause == .burn { r.souls[id]![.safety] -= 0.2; if r.dice.roll() < 0.02 { r.gain(id, "singed") } }; return }
            // A shot meant for somebody else hurts and annoys, but it makes no enemy.
            r.souls[id]![.safety] -= 0.25; if !r.part(GiftsDomain.self).wasAccident(id, by: by, r) { more[id, default: More()].foe = by; more[id]!.foeUntil = r.time + 12; r.feel(id, for: by, -0.12, isBlow: true) }; if r.has(status: "asleep", id) { r.cure(id, "asleep") }
            if t.cause != .burn { learn(by, 0.4, r); if t.amount > 0.05 { if r.dice.roll() < 0.006 { r.gain(id, "limping") } else if r.dice.roll() < 0.004 { r.gain(id, "oneeyed") }
                // A child's teeth grow back.
                else if t.cause == .claw || t.cause == .crush, r.souls[id]?.isGrown == true, r.has(id, tag: .person), !r.has(id, "goldtooth"), r.dice.roll() < 0.004 { more[id, default: More()].isGapped = true; r.cheer(id, -0.05, "That was a good tooth.") } } }
            if r.has(id, tag: .person) { muse(id, "hurt", r) }
        case .died: fell(id, by: t.other, r)
        case .killed: if let by = t.other { slew(by, id, r) }
        case .stole: if let by = t.other, isBody { if Lore.species[t.word] == nil { muse(id, "robbed", r) }; r.feel(id, for: by, -0.4) }
        case .gave: if let by = t.other { muse(id, "given", r); r.feel(id, for: by, 0.15) }
        case .healed: if let by = t.other, by != id { muse(id, "mended", r); r.feel(id, for: by, 0.2); learn(by, 0.5, r)
            // From the brink is another matter than a plaster.
            if r.has(id, tag: .person), r.can(id, .memory), (r.people.being(id)?.health ?? 1) - t.amount < 0.3 { r.feel(id, for: by, 0.3); r.remember(id, "Was saved by \(r.say(by))", about: by, at: t.at, weight: 0.9) } }
        case .betrayed: muse(id, "betrayed", r); case .crowned: muse(id, "crowned", r); learn(id, 10, r); case .dethroned: muse(id, "dethroned", r); case .learned: learn(id, 1, r); muse(id, "learned", r); case .converted: muse(id, "converted", r); case .discovered: if t.other == nil, t.word != "monster" { muse(id, "found", r); learn(id, 2, r) } // Being found out is no find.
        case .maimed: muse(id, "maimed", r); case .possessed: muse(id, "possessed", r); case .touched: muse(id, "touched", r); case .captured: muse(id, "captured", r); case .struck: muse(id, "struck", r)
        case .joined, .left:
            if case let .group(g)? = t.subject, let kind = r.groups[g]?.kind, kind == .make || kind == .family && t.event == .joined { return }
            if t.event == .left { muse(id, "left", r) } else if t.word != "city", r.time > 5 { muse(id, "joined", r) }
        case .battle: muse(id, "battle", r); learn(id, 3, r)
            // One battle has many clashes.
            if r.has(id, tag: .person) { var x = more[id]?.past ?? Past(); if r.time - x.lastBattle > 2 * Realm.month { x.battles += 1 }; x.lastBattle = r.time; more[id, default: More()].past = x; if x.battles >= 3 { mark(id, "war", ["veteran", "brave", "dove"], "Has been in three battles", r) } }
        case .feasted: muse(id, "feast", r); case .spell: if let by = t.other { learn(by, 0.6, r); teach(by, .wits, r) }
        default: break } }

    /// Whoever leaves something behind leaves it now, and whoever loved them hears of it.
    private func fell(_ id: BodyID, by killer: BodyID?, _ r: Realm) { guard let s = r.souls[id] else { return }; let p = r.place(id), make = r.groups[s[.make]]?.traits ?? [], cause = r.lastBlow[id]?.cause
        if more[id]?.isHidden == true { more[id]!.isHidden = false; r.people.hide(id, false) }
        if let p { if make.contains("partyblood") { r.tell(Tiding(.blast, id, at: p, amount: 6, radius: 1.5)); r.tell(Tiding(.feasted, id, at: p)); r.people.near(p, 9) { muse($0.id, "fireworks", r); return true } }
            if make.contains("hollowheart") { var b = Tiding(.blast, nil, at: p, amount: 200, radius: Self.hollow); b.force = [.harm, .erase]; r.tell(b) }
            if make.contains("greenends") { plant(p, 3, [.flower, .grass, .bush, .tree], r); r.tell(Tiding(.sprouted, at: p)) }
            if cause == .age { if make.contains("oreform") { plant(p, 0, [r.dice.pick([.stone, .copper, .silicon])!], r) }; if make.contains("plantform") { plant(p, 1, [.flower], r) }; if make.contains("treeform") { plant(p, 0, [.tree], r) } }
            if make.contains("fireform"), let q = r.part(LifeDomain.self).hearth(p, r) { r.create("fireElemental", at: q) } }
        guard r.has(id, tag: .person) || !s.feelings.isEmpty else { return }
        func grieve(_ who: BodyID?, _ key: String, _ seconds: Double) { guard let who, r.isAlive(who), r.can(who, .feeling) else { return }; muse(who, key, r); r.afflict(who, "mourning", for: seconds); needsComfort = true; more[who, default: More()].graveOf = id; if let p { more[who]!.grave = p }
            if r.has(who, tag: .person), r.can(who, .memory) {
                let what = (key == "lostchild" ? "Lost a child" : key == "lostparent" ? "Lost a parent" : key == "lostfriend" ? "Lost a friend" : "Lost the one it loved") + (s.name.isEmpty ? "" : ", \(s.name)")
                r.remember(who, what, about: id, at: p, weight: key == "lostfriend" ? 0.8 : 0.95)
                if r.souls[who]!.isGrown { if key == "lostchild" { mark(who, "child", ["gloomy", "strongminded", "kindhearted"], what, r) } } else { live(who, \.lost, 1) }
            }
            if let k = killer, k != who, r.knowsKiller(k, of: id, witness: who) { r.feel(who, for: k, -0.7) } }
        if let l = s.lover { if r.souls[l]?.lover == id { r.souls[l]!.lover = nil }; grieve(l, "lostlove", 90) }; if let f = s.friend { if r.souls[f]?.friend == id { r.souls[f]!.friend = nil }; grieve(f, "lostfriend", 60) }
        for parent in [s.mother, s.father] { if let parent, r.isAlive(parent) { more[parent, default: More()].buried = (more[parent]?.buried ?? 0) + 1 } }
        grieve(s.mother, "lostchild", 90); grieve(s.father, "lostchild", 90); for c in r.members[s[.make]] ?? [] where r.souls[c]?.mother == id || r.souls[c]?.father == id { grieve(c, "lostparent", 60) }
        for (o, v) in s.feelings.sorted(by: { $0.key < $1.key }) where v < -0.6 && r.isAlive(o) && (r.souls[o]?.feelings[id] ?? 0) < -0.5 { muse(o, "rivaldied", r) } }
    /// Different growths on free ground about a place.
    func plant(_ p: SIMD2<Float>, _ radius: Int, _ kinds: [Growth], _ r: Realm) { for i in r.land.under(p, Brush(radius: radius)) { let t = r.land[i]; guard !t.isBuilt, !t.soil.isSea, !t.isBarred, t.growth == .none || t.growth == .grass, radius == 0 || r.dice.roll() < 0.5, let k = r.dice.pick(kinds) else { continue }; r.land.edit(i) { $0.growth = k; $0.stage = [.stone, .copper, .silicon, .gold, .moonstone].contains(k) ? 160 : 1; $0.isTouched = true } } }
    private func slew(_ id: BodyID, _ prey: BodyID, _ r: Realm) { guard let s = r.souls[id], let v = r.souls[prey] else { return }
        if !v.isGrown, v.mother == id || v.father == id { return } // No martial distinction for killing one's own child.
        let worth = Float(max(1, v.level)) * 2 + r.stats(prey)[.health] / 40; learn(id, worth, r); teach(id, .warfare, r); let isPerson = r.has(id, tag: .person)
        r.souls[id]!.renown += 1 + v.renown / 10; if isPerson { muse(id, r.regard(id, prey) < -0.3 ? "revenge" : r.has(prey, tag: .person) ? "killedperson" : "killedbeast", r) }
        if s.kills >= 12 { r.gain(id, "veteran") }; if r.has(prey, tag: .giant) { r.gain(id, "giantslayer") }; if r.has(prey, tag: .royal), isPerson { r.gain(id, "crownbreaker") }; if r.has(prey, tag: .mage) { r.gain(id, "spellbreaker") } }

    // MARK: Learning
    public func learn(_ id: BodyID, _ x: Float, _ r: Realm) { guard var s = r.souls[id], s.level < 40 else { return }; s.experience += x; var up = false; while s.experience >= Float(12 * s.level + 2 * s.level * s.level), s.level < 40 { s.experience -= Float(12 * s.level + 2 * s.level * s.level); s.level += 1; up = true }
        r.souls[id]!.experience = s.experience; if up { r.souls[id]!.level = s.level; r.renew(id); r.tell(Tiding(.levelled, id, at: r.place(id), amount: Float(s.level))); muse(id, "levelled", r) } }
    /// Practice. The more somebody knows, the less one lesson adds.
    public func teach(_ id: BodyID, _ skill: Stat, _ r: Realm) { guard let i = Self.skills.firstIndex(of: skill), let s = r.souls[id] else { return }; r.souls[id]!.skills[i] += 0.4 / (1 + s.skills[i]); r.renew(id) }

    // MARK: What a life leaves behind
    /// From here on somebody is a master of the trade.
    static let mastery = 6.0
    private static let lessons: [String: Stat] = ["carter": .diplomacy, "hunter": .warfare, "soldier": .warfare, "healer": .wits, "herbalist": .wits, "cook": .wits, "smith": .wits]
    /// What a trade makes of people who stay with it.
    static let stamps: [String: TraitID] = ["soldier": "brave", "healer": "kindhearted", "herbalist": "kindhearted", "carter": "wanderer", "hunter": "sharpeyed", "farmer": "content", "fisher": "content", "beekeeper": "content", "shepherd": "kindhearted", "smith": "strong", "builder": "strong", "woodcutter": "strong", "roadmaker": "strong", "cook": "secondhelpings", "miner": "tough", "digger": "tough", "gatherer": "quickhands"]
    static func title(_ trade: String) -> String { (Lore.find(.job, trade)?.name ?? trade).lowercased() }
    /// More time at a trade. Every full year teaches something, and at some point there is nothing left to be taught.
    func practise(_ id: BodyID, _ trade: String, _ years: Double, _ r: Realm) {
        guard years > 0, !trade.isEmpty, r.souls[id] != nil else { return }
        let was = more[id]?.trades?[trade] ?? 0, now = was + years
        var all = more[id]?.trades ?? [:]; all[trade] = now; more[id, default: More()].trades = all
        if Int(now) > Int(was) { teach(id, Self.lessons[trade] ?? .stewardship, r) }
        guard was < Self.mastery, now >= Self.mastery, r.has(id, tag: .person) else { return }
        muse(id, "levelled", r); mark(id, "trade." + trade, Self.stamps[trade].map { [$0] } ?? [], "Worked for years as a \(Self.title(trade))", r, weight: 0.7)
    }
    /// The trade it knows best, once it knows one at all.
    func calling(_ id: BodyID) -> String? { more[id]?.trades?.filter { $0.value >= 1 }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
    /// Another bit of childhood.
    func live(_ id: BodyID, _ what: WritableKeyPath<Past, Float>, _ much: Float) { var x = more[id]?.past ?? Past(); x[keyPath: what] += much; more[id, default: More()].past = x }
    /// One of these traits, if any goes with what it already is, and the reason for it.
    @discardableResult func leave(_ id: BodyID, _ traits: [TraitID], _ why: String, _ r: Realm) -> TraitID? {
        guard let s = r.souls[id], let t = r.dice.pick(traits.filter { Self.fits($0, s.traits) }) else { return nil }
        r.gain(id, t); var all = more[id]?.why ?? [:]; all[t] = why; more[id, default: More()].why = all; return t
    }
    /// Something great happened in a grown-up's life. It is remembered, and may change who that is; each kind of event only once.
    func mark(_ id: BodyID, _ event: String, _ traits: [TraitID], _ why: String, _ r: Realm, weight: Double = 0.9) {
        guard let s = r.souls[id], r.isAlive(id), r.has(id, tag: .person), more[id]?.marks?.contains(event) != true else { return }
        more[id, default: More()].marks = (more[id]?.marks ?? []) + [event]
        if r.can(id, .memory) { r.remember(id, why, about: nil, at: r.place(id), weight: weight) }
        guard let t = leave(id, traits, why, r), s.isFavourite || !s.office.isEmpty else { return }
        r.record("\(r.say(id)) has changed. \(why), and it shows: \((Lore.find(.trait, t)?.name ?? t).lowercased()).", at: r.place(id), in: .rulers, of: .being(id), as: .own)
    }
    /// That was close. The place is not forgotten, nor who did it.
    private func scare(_ id: BodyID, _ t: Tiding, _ r: Realm) {
        guard let cause = t.cause, ![Wound.hunger, .age, .sickness, .hand, .frost, .curse].contains(cause), let health = r.people.being(id)?.health, health < 0.25, r.has(id, tag: .person), r.can(id, .memory),
              r.souls[id]?.memories.contains(where: { $0.what == Self.close && r.years - $0.year < 0.2 }) == false else { return }
        r.remember(id, Self.close, about: t.other == id ? nil : t.other, at: t.at ?? r.place(id), weight: 0.85)
    }
    static let close = "Nearly died here", closeTail = String(close.dropFirst())
    /// Another birthday. What nobody kept alive fades, long marriages settle, and old bones begin to show.
    private func older(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id] else { return }
        if !s.feelings.isEmpty {
            var kept = s.feelings
            for (o, v) in s.feelings where o != s.lover && o != s.friend && o != s.mother && o != s.father && r.souls[o]?.mother != id && r.souls[o]?.father != id { kept[o] = abs(v) < 0.03 ? nil : v * 0.9 }
            r.souls[id]!.feelings = kept
            if let bruises = s.bruises { r.souls[id]!.bruises = bruises.compactMapValues { $0 < 0.03 ? nil : $0 * 0.9 } }
        }
        // The smile is mended in gold, as soon as there is the money for it and the village has the gold.
        if more[id]?.isGapped == true, s.money >= 20, let v = r.groups[s[.village]], v.goods[.gold, default: 0] > 0 {
            more[id]!.isGapped = nil; r.souls[id]!.money -= 20; r.groups[v.id]!.money += 20; r.groups[v.id]!.goods[.gold, default: 0] -= 1
            leave(id, ["goldtooth"], "Lost a tooth in a fight, and had it done in gold", r)
        }
        if let l = s.lover, r.isAlive(l) {
            if let since = more[id]?.wed { if r.years - since >= 15 { mark(id, "wed", ["content", "sunny"], "Spent fifteen years with \(r.say(l))", r) } } else { more[id, default: More()].wed = r.years }
        } else { more[id]?.wed = nil }
        let span = Double(r.stats(id)[.lifespan]), age = r.years - s.born
        guard age >= span * 0.75 else { return }
        r.renew(id)
        guard r.has(id, tag: .elder), r.has(id, tag: .person), more[id]?.marks?.contains("elder") != true else { return }
        r.cheer(id, 0, "My knees knew about the rain before I did.")
        // Old alone is not wise. Having been through things is.
        mark(id, "elder", (more[id]?.marks?.count ?? 0) >= 2 ? ["wise"] : [], "Grew old", r, weight: 0.6)
    }

    // MARK: Eating
    /// A meal of a good that somebody has or took.
    public func eat(_ id: BodyID, _ good: Good, _ r: Realm) { feast(id, good == .fruit ? fruit(for: id, r) : good.rawValue, good, r) }
    /// Fruit from the store is whatever grows on the village's own ground.
    private func fruit(for id: BodyID, _ r: Realm) -> String {
        guard let v = r.souls[id]?[.village], v != 0 else { return Good.fruit.rawValue }
        let tile = r.dice.pick(r.part(TownsDomain.self).towns[v]?.fruit ?? []) ?? r.groups[v].flatMap { r.land.index($0.middle) }
        return tile.flatMap { BodyFoods.fruit[r.land[$0].biome] } ?? Good.fruit.rawValue
    }
    func feast(_ id: BodyID, _ food: String, _ good: Good, _ r: Realm) { guard let s = r.souls[id] else { return }; let isFavourite = s.favouriteFood == good, alreadyPoisoned = s.statuses["poisoned"] != nil
        r.souls[id]![.food] += BodyFoods.worth(food); if let e = Lore.find(.food, food) { for x in e.rules { r.follow(x, Moment(me: id, other: nil, at: r.place(id), key: e.key)) } }
        guard r.souls[id] != nil else { return }
        if !alreadyPoisoned, r.has(status: "poisoned", id), r.has(id, tag: .person), let p = r.place(id) {
            more[id, default: More()].avoiding = food
            r.cheer(id, -0.05, "That made me ill. I will leave it alone.")
            for (o, _) in r.around(p, 5, most: 12) where o != id && r.has(o, tag: .person) && r.souls[o]?[.village] == s[.village] && !r.has(o, "clumsy") {
                more[o, default: More()].avoiding = food
            }
        }
        r.afflict(id, "justfed", for: 25); r.tell(Tiding(.ate, id, at: r.place(id), word: good.rawValue)); learn(id, 0.1, r); if r.has(id, tag: .person) { muse(id, isFavourite ? "favourite" : "ate", r) } }

    // MARK: Looks
    public func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { guard let s = r.souls[id] else { return }; let make = r.groups[s[.make]]?.traits ?? []
        if s.isEgg { let e = make.sorted().lazy.compactMap { BodyMakes.egg[$0] }.first; t.size = e?.size ?? 0.4; t.tint = e?.colour ?? 0xF4F1E6; t.tinted = 1; t.glow = e?.tag == .bright ? 0.6 : 0; return }
        let traits = make.sorted()
        if let coat = traits.lazy.compactMap({ BodyMakes.coat[$0] }).first { t.tint = coat.colour; t.tinted = 0.45 }
        if let body = traits.lazy.compactMap({ BodyMakes.body[$0] }).first {
            t.tint = body.colour; t.tinted = body.tinted; t.glow = max(t.glow, body.glow); t.hover = max(t.hover, body.hover); t.size *= body.size
        }
        if make.contains("aglow") || s.traits.contains("lamplit") || s.traits.contains("cometchild") { t.glow = max(t.glow, 0.5) }; if make.contains("hovering") { t.hover = max(t.hover, 0.35) }
        if s.traits.contains("photocopy") { t.tint = 0xC9CDD2; t.tinted = max(t.tinted, 0.35) }
        // Age takes the colour out, unless something else is stronger.
        let grey = 0.3 * (r.build(id)?.old ?? 0); if t.tinted < grey { t.tint = 0xC9C6C0; t.tinted = grey } }
}

public extension Realm {
    /// How well somebody does a trade today: 1 is an ordinary grown-up with a few years behind them. Practice, mood, grief and age all have a say.
    func knack(_ id: BodyID, _ trade: String) -> Float {
        guard let s = souls[id] else { return 1 }
        let years = Float(practice(id, trade))
        return (0.8 + 0.5 * (1 - exp(-years / 6))) * (1 + 0.15 * s.mood) * (1 - 0.2 * (build(id)?.old ?? 0)) * (has(status: "mourning", id) ? 0.7 : 1)
    }
    func practise(_ id: BodyID, _ trade: String, _ years: Double) { part(BodyDomain.self).practise(id, trade, years, self) }
    func practice(_ id: BodyID, _ trade: String) -> Double { part(BodyDomain.self).more[id]?.trades?[trade] ?? 0 }
    func calling(_ id: BodyID) -> String? { part(BodyDomain.self).calling(id) }
    enum Gift: String { case reason, memory, feeling, speech }
    /// Whether its make thinks, remembers, feels or speaks. Without a make: as its kind usually does.
    func can(_ id: BodyID, _ g: Gift) -> Bool { guard let s = souls[id] else { return false }; if let m = groups[s[.make]] { return m.traits.contains(g.rawValue) }; return Lore.species[s.species]?.isSapient ?? false }
    func isMade(_ id: BodyID, _ trait: String) -> Bool { souls[id].flatMap { groups[$0[.make]] }?.traits.contains(trait) ?? false }
    /// What it can live on: its make's, or else its kind's.
    func diet(_ id: BodyID) -> Diet { guard let s = souls[id] else { return [] }; return groups[s[.make]]?.make?.diet ?? Lore.species[s.species]?.diet ?? [] }
}
