import Foundation
import simd
import VoxelEngine
import WorldSim

/// Bodies, characters and lines of descent: what sets beings apart, what they need, how they feel, love, multiply, grow and grow old.
public final class BodyDomain: Domain {
    public static let name = "body", powers: [Power] = [], urges = BodyMind.urges, entries = linked(BodyTraits.all + BodyMakes.all + BodyGenes.all + BodyFoods.all + BodyMind.entries)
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
        var feeding: BodyID?, waitingFor: BodyID?, ration: Good?, avoiding: String? }
    // Shared by would-be helpers. A newly unhappy person becomes visible at
    // the next census; a candidate is still checked in person before setting out.
    var needsComfort = true
    var more: [BodyID: More] = [:], acts: [BodyID: BodyMind.Act] = [:], crowd: [String: Int] = [:]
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
    public func load(_ d: Data, _ r: Realm) throws { begin(r); more = [:]; acts = [:]; settled = [:]; sights = []; lastTime = r.time
        for (g, x) in r.groups where x.ended == nil { if let m = x.make, !m.genes.isEmpty { settled[g] = (x.traits, m.genes) } }
        muster(r); guard !d.isEmpty else { return }; let k = try PropertyListDecoder().decode(Kept.self, from: d)
        for (id, m) in zip(k.ids, k.more) { if let now = r.reborn[id] { var m = m; m.sire = m.sire.flatMap { r.reborn[$0] }; m.foe = m.foe.flatMap { r.reborn[$0] }; m.feeding = m.feeding.flatMap { r.reborn[$0] }; m.waitingFor = m.waitingFor.flatMap { r.reborn[$0] }; more[now] = m; if m.isHidden { r.people.hide(now, true) } } } }

    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { act(urge, id, r) }
    private var lastTime = 0.0
    public func step(_ r: Realm) { beat = max(0, min(20, (r.time - lastTime) * 30)); lastTime = r.time
        for t in r.tidings { hear(t, r) }
        let n = Int(r.steps % 30); if n == 0 { muster(r) }
        for id in r.rota[n] where !r.held.contains(id) { pulse(id, r) }
        if n == 7 { for id in more.keys.filter({ r.souls[$0] == nil }) { more[id] = nil }; for id in acts.keys.filter({ r.souls[$0] == nil }) { acts[id] = nil } } }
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
        let drain = asleep ? (r.isMade(id, "dreamsaver") ? 0 : 0.4) : Float(1), was = s.needs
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
        if isBorn { s[.sleep] += asleep ? b / 30 : -b / 150 }
        if isPerson, r.can(id, .feeling) { s[.company] -= b / 240 }
        if let t { let h = Float(t.heat) / 100 - Float(t.frost) / 255; s[.warmth] += isIn || h > -0.15 || r.has(id, tag: .cold) ? 0.05 * b : h * b / 15 }
        s[.safety] += 0.02 * b
        // Mood drifts to where the needs would have it.
        if isPerson { let worst = min(s[.food], s[.sleep], s[.company] + 0.2, s[.warmth]), base = worst < 0.25 ? -0.4 : (s[.food] + s[.sleep] + s[.company]) / 3 - 0.55; s.mood += (base - s.mood) * min(1, 0.012 * b) }
        if let t { m.dirt = min(1, m.dirt + b * (0.002 + (t.taint > 25 || tile.map { r.level(.blood, at: $0) > 40.0 / 255 } == true ? 0.05 : 0))) }
        let nutrition = s.nutrition ?? s[.food]
        r.souls[id]!.nutrition = nutrition + (s[.food] - nutrition) * min(1, b / Float(Realm.year))
        r.souls[id]!.needs = s.needs; r.souls[id]!.mood = s.mood
        if isPerson, !s.isEgg, hasHunger, s[.food] < 0.35 || m.feeding != nil { provisions(id, s, &m, r) }
        if s[.food] <= 0 || s[.blood] <= 0 || s[.current] <= 0 { if was[Need.food.rawValue] > 0, s[.food] <= 0 { r.tell(Tiding(.starved, id, at: p)); muse(id, "starving", r) }; r.afflict(id, "starving", for: 3); r.harm(id, full / 60 * b, .hunger); guard r.isAlive(id) else { more[id] = m; return } }
        // Replacing lost blood takes rest and nourishment; a still-open
        // wound, an empty stomach or a night on watch prevents recovery.
        if asleep, s.statuses["pale"] != nil, s.statuses["bleeding"] == nil, s[.food] > 0.5, s[.warmth] > 0.4,
           let health = r.people.being(id)?.health, health < 1 {
            r.mend(id, full * b * (s[.food] - 0.5) / Float(Realm.year), by: nil)
        }
        if s[.warmth] <= 0, !r.has(id, "frostproof") { r.harm(id, full / 80 * b, .frost); if r.dice.roll() < 0.05 { muse(id, "cold", r) }; guard r.isAlive(id) else { more[id] = m; return } }
        if s[.sleep] <= 0, !asleep { r.afflict(id, "asleep", for: 8); muse(id, "dropped", r) }
        // Asleep and awake again.


        if asleep { m.isAsleep = true } else if m.isAsleep { m.isAsleep = false; wake(id, r) }
        if m.isHidden, !asleep, !s.urge.hasSuffix("sleep"), !s.urge.hasSuffix("nap") { m.isHidden = false; r.people.hide(id, false) }
        if m.foe != nil, m.foeUntil < r.time { m.foe = nil }
        let age = r.years - s.born, span = Double(st[.lifespan])
        if !s.isGrown, age >= Self.grownAt(span) { more[id] = m; growUp(id, r); m = more[id] ?? m }
        if Int(age) > m.birthday { m.birthday = Int(age); if !s.office.isEmpty { learn(id, 8, r); teach(id, .stewardship, r) }; if s.isGrown, isPerson, r.dice.roll() < 0.05 { muse(id, "birthday", r) } }
        if let due = m.due, due <= r.time, s.turnsBack == nil { m.due = nil; let kind = m.kind, sire = m.sire; m.sire = nil; more[id] = m; arrive(id, kind, sire, r); return }
        more[id] = m
        if isPerson, s.isGrown, !isIn, !asleep, m.feeding == nil { socialCall(id, s, m, r) }
        if r.isLaw("body.age"), isBorn, !s.traits.contains("immortal"), age > span, r.dice.roll() < Float((0.02 + 2 * (age / max(1, span) - 1)) / 60 * beat) { expire(id, r) } }
    static func grownAt(_ span: Double) -> Double { max(0.5, min(14, span * 0.15)) }

    // MARK: What happened
    private func hear(_ t: Tiding, _ r: Realm) { if let p = t.at, [.blast, .struck, .discovered, .crowned, .built, .spell, .feasted, .disaster, .founded].contains(t.event) { sights.append((p, r.time)); if sights.count > 12 { sights.removeFirst() } }
        guard let id = t.who, r.souls[id] != nil else { return }; let isBody = r.isAlive(id)
        switch t.event {
        case .born: // Whoever comes from nowhere is grown and has a past; whoever has a mother is a child.
            if let s = r.souls[id], s.mother == nil, s.father == nil, s.isGrown, !s.isEgg, !HorrorDomain.lesser.contains(s.species), abs(r.years - s.born) < 0.2 { let span = s.species == "vampire" ? r.lifespan("human") : s.traits.contains("vampirism") ? r.lifespan(s.species) : Double(r.stats(id)[.lifespan]), a = Self.grownAt(span); r.souls[id]!.born -= a + (span * 0.45 - a) * Double(r.dice.roll()); if s.turnsBack == nil, s[.make] == 0, let k = Lore.species[s.species], k.birth != .made, k.birth != .none { welcome(id, r) } }
        case .turned: if r.souls[id]!.turnsBack == nil, let g = r.groups[r.souls[id]![.make]]?.make, g.species != r.souls[id]!.species {
            more[id]?.due = nil; more[id]?.sire = nil; for k in ["pregnant", "budding", "rooting"] { r.cure(id, k) }; r.join(id, .make, 0) }
        case .hurt, .bitten: guard isBody, let by = t.other, by != id, r.souls[by] != nil, ![Wound.hunger, .age, .sickness, .drowning, .hand].contains(t.cause) else { if isBody, t.cause == .burn { r.souls[id]![.safety] -= 0.2; if r.dice.roll() < 0.02 { r.gain(id, "singed") } }; return }
            r.souls[id]![.safety] -= 0.25; more[id, default: More()].foe = by; more[id]!.foeUntil = r.time + 12; r.feel(id, for: by, -0.12); if r.has(status: "asleep", id) { r.cure(id, "asleep") }
            if t.cause != .burn { learn(by, 0.4, r); if t.amount > 0.05 { if r.dice.roll() < 0.006 { r.gain(id, "limping") } else if r.dice.roll() < 0.004 { r.gain(id, "oneeyed") } } }
            if r.has(id, tag: .person) { muse(id, "hurt", r) }
        case .died: fell(id, by: t.other, r)
        case .killed: if let by = t.other { slew(by, id, r) }
        case .stole: if let by = t.other, isBody { muse(id, "robbed", r); r.feel(id, for: by, -0.4) }
        case .gave: if let by = t.other { muse(id, "given", r); r.feel(id, for: by, 0.15) }
        case .healed: if let by = t.other, by != id { muse(id, "mended", r); r.feel(id, for: by, 0.2); learn(by, 0.5, r) }
        case .betrayed: muse(id, "betrayed", r); case .crowned: muse(id, "crowned", r); learn(id, 10, r); case .dethroned: muse(id, "dethroned", r); case .learned: learn(id, 1, r); muse(id, "learned", r); case .converted: muse(id, "converted", r); case .discovered: muse(id, "found", r); learn(id, 2, r)
        case .maimed: muse(id, "maimed", r); case .possessed: muse(id, "possessed", r); case .touched: muse(id, "touched", r); case .captured: muse(id, "captured", r); case .struck: muse(id, "struck", r)
        case .joined, .left:
            if case let .group(g)? = t.subject, let kind = r.groups[g]?.kind, kind == .make || kind == .family && t.event == .joined { return }
            if t.event == .left { muse(id, "left", r) } else if t.word != "city", r.time > 5 { muse(id, "joined", r) }
        case .battle: muse(id, "battle", r); learn(id, 3, r); case .feasted: muse(id, "feast", r); case .spell: if let by = t.other { learn(by, 0.6, r); teach(by, .wits, r) }
        default: break } }

    /// Whoever leaves something behind leaves it now, and whoever loved them hears of it.
    private func fell(_ id: BodyID, by killer: BodyID?, _ r: Realm) { guard let s = r.souls[id] else { return }; let p = r.place(id), make = r.groups[s[.make]]?.traits ?? [], cause = r.lastBlow[id]?.cause
        if more[id]?.isHidden == true { more[id]!.isHidden = false; r.people.hide(id, false) }
        if let p { if make.contains("partyblood") { r.tell(Tiding(.blast, id, at: p, amount: 6, radius: 1.5)); r.tell(Tiding(.feasted, id, at: p)); r.people.near(p, 9) { muse($0.id, "fireworks", r); return true } }
            if make.contains("hollowheart") { var b = Tiding(.blast, nil, at: p, amount: 200, radius: 6); b.force = [.harm, .erase]; r.tell(b) }
            if make.contains("greenends") { plant(p, 3, [.flower, .grass, .bush, .tree], r); r.tell(Tiding(.sprouted, at: p)) }
            if cause == .age { if make.contains("oreform") { plant(p, 0, [r.dice.pick([.stone, .copper, .silicon])!], r) }; if make.contains("plantform") { plant(p, 1, [.flower], r) }; if make.contains("treeform") { plant(p, 0, [.tree], r) } }
            if make.contains("fireform"), let e = Lore.species["fireElemental"]?.id { r.create(e, at: p) } }
        guard r.has(id, tag: .person) || !s.feelings.isEmpty else { return }
        func grieve(_ who: BodyID?, _ key: String, _ seconds: Double) { guard let who, r.isAlive(who), r.can(who, .feeling) else { return }; muse(who, key, r); r.afflict(who, "mourning", for: seconds); needsComfort = true; if let p { more[who, default: More()].grave = p }; if let k = killer, k != who { r.feel(who, for: k, -0.7) } }
        if let l = s.lover { if r.souls[l]?.lover == id { r.souls[l]!.lover = nil }; grieve(l, "lostlove", 90) }; if let f = s.friend { if r.souls[f]?.friend == id { r.souls[f]!.friend = nil }; grieve(f, "lostfriend", 60) }
        grieve(s.mother, "lostchild", 90); grieve(s.father, "lostchild", 90); for c in r.members[s[.make]] ?? [] where r.souls[c]?.mother == id || r.souls[c]?.father == id { grieve(c, "lostparent", 60) }
        for (o, v) in s.feelings.sorted(by: { $0.key < $1.key }) where v < -0.6 && r.isAlive(o) && (r.souls[o]?.feelings[id] ?? 0) < -0.5 { muse(o, "rivaldied", r) } }
    /// Different growths on free ground about a place.
    func plant(_ p: SIMD2<Float>, _ radius: Int, _ kinds: [Growth], _ r: Realm) { for i in r.land.under(p, Brush(radius: radius)) { let t = r.land[i]; guard !t.isBuilt, !t.soil.isSea, !t.isBarred, t.growth == .none || t.growth == .grass, radius == 0 || r.dice.roll() < 0.5, let k = r.dice.pick(kinds) else { continue }; r.land.edit(i) { $0.growth = k; $0.stage = [.stone, .copper, .silicon, .gold, .moonstone].contains(k) ? 160 : 1; $0.isTouched = true } } }
    private func slew(_ id: BodyID, _ prey: BodyID, _ r: Realm) { guard let s = r.souls[id], let v = r.souls[prey] else { return }; let worth = Float(max(1, v.level)) * 2 + r.stats(prey)[.health] / 40; learn(id, worth, r); teach(id, .warfare, r); let isPerson = r.has(id, tag: .person)
        r.souls[id]!.renown += 1 + v.renown / 10; if isPerson { muse(id, r.regard(id, prey) < -0.3 ? "revenge" : r.has(prey, tag: .person) ? "killedperson" : "killedbeast", r) }
        if s.kills >= 12 { r.gain(id, "veteran") }; if r.has(prey, tag: .giant) { r.gain(id, "giantslayer") }; if r.has(prey, tag: .royal), isPerson { r.gain(id, "crownbreaker") }; if r.has(prey, tag: .mage) { r.gain(id, "spellbreaker") } }

    // MARK: Learning
    public func learn(_ id: BodyID, _ x: Float, _ r: Realm) { guard var s = r.souls[id], s.level < 40 else { return }; s.experience += x; var up = false; while s.experience >= Float(12 * s.level + 2 * s.level * s.level), s.level < 40 { s.experience -= Float(12 * s.level + 2 * s.level * s.level); s.level += 1; up = true }
        r.souls[id]!.experience = s.experience; if up { r.souls[id]!.level = s.level; r.renew(id); r.tell(Tiding(.levelled, id, at: r.place(id), amount: Float(s.level))); muse(id, "levelled", r) } }
    /// Practice. The more somebody knows, the less one lesson adds.
    public func teach(_ id: BodyID, _ skill: Stat, _ r: Realm) { guard let i = Self.skills.firstIndex(of: skill), let s = r.souls[id] else { return }; r.souls[id]!.skills[i] += 0.4 / (1 + s.skills[i]); r.renew(id) }

    // MARK: Eating
    /// A meal of a good that somebody has or took.
    public func eat(_ id: BodyID, _ good: Good, _ r: Realm) { feast(id, good.rawValue, good, r) }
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
        if s.traits.contains("photocopy") { t.tint = 0xC9CDD2; t.tinted = max(t.tinted, 0.35) } }
}

public extension Realm {
    enum Gift: String { case reason, memory, feeling, speech }
    /// Whether its make thinks, remembers, feels or speaks. Without a make: as its kind usually does.
    func can(_ id: BodyID, _ g: Gift) -> Bool { guard let s = souls[id] else { return false }; if let m = groups[s[.make]] { return m.traits.contains(g.rawValue) }; return Lore.species[s.species]?.isSapient ?? false }
    func isMade(_ id: BodyID, _ trait: String) -> Bool { souls[id].flatMap { groups[$0[.make]] }?.traits.contains(trait) ?? false }
    /// What it can live on: its make's, or else its kind's.
    func diet(_ id: BodyID) -> Diet { guard let s = souls[id] else { return [] }; return groups[s[.make]]?.make?.diet ?? Lore.species[s.species]?.diet ?? [] }
}
