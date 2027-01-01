import Foundation
import simd
import WorldSim

/// A made-up god with dice, for finding out which mechanics work and which exist only on paper. Equal seeds give equal trials.
/// It works through every power in its own order and presses whatever the cards offer. Only a world stepped by hand has one.
struct Trial {
    /// What one tool or button did over the whole run.
    struct Use { var tries = 0, changed = 0, said: [String: Int] = [:] }
    var dice: Dice, deck: [Power] = [], next = 0
    /// Deeds per year: none at all, a light hand, a busy one, a restless one.
    let rate: Double
    var heard: [String: Int] = [:], looks = 0, due = 0.0, uses: [String: Use] = [:], seen: [String: Int] = [:], faults: [String: Double] = [:], times: [String: Double] = [:]
    /// These switch whole parts of the world off, or tell the screen what to show.
    static func isBarred(_ id: String) -> Bool { id.hasPrefix("hand.run") || id == "hand.unhurt" || ["gore.off", "gore.some", "gore.full"].contains(id) || id.hasPrefix("tales.") }
    static let laws = Realm.lawBook.filter { !isBarred($0.id) }, powers = Realm.powers.filter { !isBarred($0.id) }
    init(seed: UInt64) { dice = Dice(seed: seed ^ 0x7121A1); rate = [0, 1, 4, 15][Int(seed % 4)]; deck = dice.shuffled(Self.powers) }

    /// A world of any shape, size, climate and wildlife.
    static func plan(_ seed: UInt64) -> WorldPlan {
        var d = Dice(seed: seed), p = WorldPlan(); p.seed = seed; p.name = "Trial \(seed)"
        p.shape = d.pick(WorldPlan.Shape.allCases.filter { $0 != .city && $0 != .blank })!; p.side = d.pick([96, 128, 160])!
        for k in ["water", "mountains", "forest", "wildlife", "ores", "roughness"] + Realm.knobs.map(\.key) { p.amounts[k] = d.roll() < 0.2 ? Double(d.below(2)) : Double((d.roll() + d.roll()) / 2) }
        for k in ["peoples", "monsters"] + Realm.switches.map(\.key) where d.roll() < 0.2 { p.switches[k] = true }
        return p
    }
}
extension Dice { mutating func shuffled<T>(_ x: [T]) -> [T] { var x = x; for i in x.indices.dropLast() { x.swapAt(i, i + below(x.count - i)) }; return x } }

extension Desk {
    public static func trialPlan(_ seed: UInt64) -> WorldPlan { Trial.plan(seed) }
    /// Other laws, other ages, other peoples; then the god's first deed is due.
    public func startTrial(_ seed: UInt64) {
        guard let r = realm else { return }
        var t = Trial(seed: seed)
        let flips: Float = t.dice.pick([0, 0.1, 0.3])!
        for l in Trial.laws where t.dice.roll() < flips { r.setLaw(l.id, !l.isOnAtFirst) }
        r.ages.slots = t.dice.shuffled(Age.allCases); r.setAge(r.ages.slots[0])
        r.trial = t
        for _ in 0..<2 + r.trial!.dice.below(4) { r.trialSettle() }
        if r.trial!.rate > 0 { r.trial!.due = r.years + 0.5 }
    }
    /// Where a trial's seconds go, part by part.
    public func timeTrial() { realm?.trial?.times = [:]; realm?.measure = { [weak r = realm] in r?.trial?.times[$0, default: 0] += Double($1) / 1e9 } }
    public var trialTimes: String { (realm?.trial?.times ?? [:]).sorted { $0.value > $1.value }.map { "\($0.key) \(($0.value * 10).rounded() / 10)" }.joined(separator: ", ") }
    public func stepTrial() { realm?.stepTrial() }
    /// What the trial was, what it used and saw, and the whole book, so that whatever never happened can be named.
    public func trialReport() throws -> Data {
        guard let r = realm, let t = r.trial, var all = try JSONSerialization.jsonObject(with: auditReport()) as? [String: Any] else { return Data() }
        all["trial"] = ["seed": "\(r.plan.seed)", "shape": "\(r.plan.shape)", "side": r.plan.side, "amounts": r.plan.amounts, "switches": r.plan.switches, "rate": t.rate, "years": r.years,
                        "laws": r.laws, "ages": r.ages.slots.map(\.rawValue)] as [String: Any]
        all["uses"] = t.uses.mapValues { ["tries": $0.tries, "changed": $0.changed, "said": $0.said] as [String: Any] }
        all["seen"] = t.seen; all["heard"] = t.heard; all["whens"] = Dictionary(grouping: Lore.entries.flatMap { e in e.rules.map { ("\($0.when)", e.key) } }, by: \.0).mapValues { Set($0.map(\.1)).sorted() }; all["faults"] = t.faults
        all["book"] = ["entries": Lore.entries.map(\.key).sorted(), "urges": Lore.urges.map(\.id).sorted(), "events": Event.allCases.map(\.rawValue), "powers": Trial.powers.map(\.id),
                       "laws": Trial.laws.map(\.id), "ruled": Lore.entries.filter { !$0.rules.isEmpty }.map(\.key).sorted(), "names": Dictionary(Lore.entries.map { ($0.key, $0.name) }) { a, _ in a }] as [String: Any]
        return try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys])
    }
}

extension Realm {
    func stepTrial() {
        guard trial != nil else { return }
        trialLook()
        while trial!.rate > 0, years >= trial!.due {
            trial!.due += Double(0.3 + 1.4 * trial!.dice.roll()) / trial!.rate
            let x = trial!.dice.roll()
            if x < 0.06, let l = trial!.dice.pick(Trial.laws) { setLaw(l.id, !isLaw(l.id)); trialNote("law." + l.id, true, nil) }
            else if x < 0.08 { setAge(trial!.dice.pick(Age.allCases)!) }
            else if x < 0.3 { trialPress() } else { trialWield() }
        }
    }
    /// What is in the world now, once a second: half-yearly samples miss whatever lasts a minute. The ground and the links, which cost most, every five.
    private func trialLook() {
        trial!.looks += 1; guard trial!.looks % 3 == 0 else { return }
        var plain: [String: Set<String>] = [:], bands: [GroupKind: Set<String>] = [:]
        func note(_ kind: String, _ x: String) { if !x.isEmpty { plain[kind, default: []].insert(x) } }
        var species = Set<String>(), traits = Set<String>(), statuses = Set<String>(), jobs = Set<String>(), offices = Set<String>(), urges = Set<String>(), spells = Set<String>()
        for (id, s) in souls where !dead.contains(id) {
            species.insert(s.species); traits.formUnion(s.traits); for t in s.statuses.keys { statuses.insert(t) }; spells.formUnion(s.spells); jobs.insert(s.job); offices.insert(s.office); urges.insert(s.urge)
        }
        plain = ["species": species, "trait": traits, "status": statuses, "spell": spells, "job": jobs.subtracting([""]), "office": offices.subtracting([""]), "age": [age.rawValue], "urge": urges.subtracting([""])]
        for s in structures.values where s.health > 0 { note(Lore.find(.building, s.kind) == nil ? "landmark" : "building", s.kind) }
        for c in clouds.values { note("weather", c.kind) }
        for i in items.values { note("item", i.kind); note("material", i.material); for q in i.qualities.keys { note("quality", q) } }
        for g in groups.values where g.ended == nil { bands[g.kind, default: []].formUnion(g.traits); if g.kind == .plot { note("plot", g.text) }; for x in g.make?.genes ?? [] { note("gene", x) } }
        for (k, x) in bands { note("group", "\(k)"); plain["\(k)", default: []].formUnion(x) }
        if trial!.looks % 15 == 0 {
            var biomes = Set<Biome>(), growths = Set<Growth>(), covers = Set<Cover>(), last: Tile?
            for t in land.tiles where t.biome != last?.biome || t.growth != last?.growth || t.cover != last?.cover { last = t; biomes.insert(t.biome); growths.insert(t.growth); covers.insert(t.cover) }
            plain["biome"] = Set(biomes.map { "\($0)" }); plain["growth"] = Set(growths.map { "\($0)" }); plain["cover"] = Set(covers.map { "\($0)" })
            for f in faults() where trial!.faults[f] == nil && trial!.faults.count < 200 { trial!.faults[f] = years }
        }
        for (kind, all) in plain { for x in all { trial!.seen[kind + "." + x, default: 0] += 1 } }
    }
    private func trialNote(_ key: String, _ changed: Bool, _ said: String?) {
        trial!.uses[key, default: .init()].tries += 1; if changed { trial!.uses[key]!.changed += 1 }; if let said { trial!.uses[key]!.said[said, default: 0] += 1 }
    }
    func trialSettle() {
        let ground = land.tiles.indices.filter { land[$0].takesHouse }
        let kinds = Lore.species.values.filter(\.isSapient).map(\.id).sorted(), kind = trial!.dice.pick(kinds)!, had = groups.values.count { $0.kind == .village }
        // Narrow or wet ground turns a village away: look further.
        for _ in 0..<12 { guard groups.values.count(where: { $0.kind == .village }) == had, let i = trial!.dice.pick(ground) else { return }
            var s = Stroke("hand.village", at: land.middle(i)); s.isLast = true; s.amount = 10 + trial!.dice.below(8); s.value = .fields(["species": .text(kind)]); trialDo(s, as: s.power) }
    }
    private func trialBeing(_ people: Float = 0.7) -> BodyID? {
        let all = souls.keys.filter { isAlive($0) && souls[$0]?.isEgg == false && place($0) != nil }.sorted(), folk = all.filter { has($0, tag: .person) }
        return trial!.dice.roll() < people ? trial!.dice.pick(folk) ?? trial!.dice.pick(all) : trial!.dice.pick(all)
    }
    private func trialValue(_ c: Page.Control) -> Value? {
        switch c {
        case .button: nil
        case let .toggle(on): .switched(!on)
        case .text: .text("Biscuit")
        case let .number(_, range): .number(range.lowerBound + Double(trial!.dice.roll()) * (range.upperBound - range.lowerBound))
        case .colour: .colour(UInt32(trial!.dice.below(0x1000000)))
        case let .choice(options, _, many): trial!.dice.pick(options).map { many ? .list([$0.id]) : .text($0.id) }
        }
    }
    /// The next power of the deck, on somebody or something it can work on.
    private func trialWield() {
        guard !trial!.deck.isEmpty else { return }
        let p = trial!.deck[trial!.next % trial!.deck.count]; trial!.next += 1
        // What nothing came of is tried on something else: a body, a house, a thing, a field, the sea.
        for turn in 0..<8 where trialWield(p, turn) { return }
    }
    private func trialWield(_ p: Power, _ turn: Int) -> Bool {
        var s = Stroke(p.id, brush: Brush(radius: trial!.dice.below(5), shape: trial!.dice.pick(Brush.Shape.allCases)!)); s.isLast = true
        let who = turn == 6 ? trial!.dice.pick(dead.sorted()) ?? trialBeing() : turn == 7 ? trialBeing(0) : trialBeing(), spot = trial!.dice.below(land.tiles.count)
        if let who, let q = place(who), p.aim == .person || p.aim == .pair || trial!.dice.roll() < 0.6 { s.at = q; s.hit = .being(who) } else { s.at = land.middle(spot); s.hit = .tile(spot) }
        if p.aim != .person, p.aim != .pair {
            if turn % 4 == 1, let n = trial!.dice.pick(structures.values.filter { $0.health > 0 }.map(\.id).sorted()) { s.at = structures[n]!.middle; s.hit = .structure(n) }
            if turn % 4 == 2, let (n, q) = trial!.dice.pick(items.keys.sorted().compactMap { n in lies(n).map { (n, $0) } }) { s.at = q; s.hit = .item(n) }
            if turn % 4 == 3, let i = trial!.dice.pick(land.tiles.indices.filter { land.owner[$0] != 0 && land[$0].takesHouse }) { s.at = land.middle(i); s.hit = .tile(i) }
        }
        if p.aim == .pair, let other = trialBeing() { s.from = .being(other) }
        if p.use == .hold || p.use == .sling { s.held = 0.3 + 2 * trial!.dice.roll(); s.pull = SIMD2(trial!.dice.roll() * 8 - 4, trial!.dice.roll() * 8 - 4) }
        if let page = Self.setUp(p.id, nil) {
            var fields: [String: Value] = [:]
            for case let .lines(lines) in page.sections.flatMap(\.blocks) { for l in lines { if let k = l.power, let c = l.control, trial!.dice.roll() < 0.6, let v = trialValue(c) { fields[k] = v } } }
            s.value = .fields(fields)
        }
        return trialDo(s, as: p.id)
    }
    private func lies(_ n: Ref) -> SIMD2<Float>? { switch items[n]?.holder { case let .ground(i)?: land.middle(i); case let .being(b)?: place(b); default: nil } }
    /// Any button on any card, as a curious player would press it.
    private func trialPress() {
        func any<K: Comparable, V>(_ x: [K: V]) -> K? { trial!.dice.pick(x.keys.sorted()) }
        let subject: Subject? = switch trial!.dice.below(8) {
        case 0, 1, 2: trialBeing().map(Subject.being)
        case 3, 4: trial!.dice.pick(groups.values.filter { $0.ended == nil }.map(\.id).sorted()).map(Subject.group)
        case 5: any(structures).map(Subject.structure)
        case 6: any(items).map(Subject.item)
        default: trial!.dice.roll() < 0.3 ? any(clouds).map(Subject.cloud) : .tile(trial!.dice.below(land.tiles.count)) }
        guard let subject else { return }
        let sheet = page(subject); var offers: [(String, Value?)] = []
        for b in sheet.sections.flatMap(\.blocks) { switch b {
            case let .lines(lines): for l in lines where l.why == nil { if let k = l.power, let c = l.control { offers.append((k, trialValue(c))) } }
            case let .board(cells, _, power): if let power, !cells.isEmpty { let k = trial!.dice.below(cells.count); offers.append((power, .cell(k, cells[k].id))) }
            case .graph: break } }
        guard let (power, value) = trial!.dice.pick(offers.filter { !Trial.isBarred($0.0) }) else { return }
        if laws[power] != nil { setLaw(power, !isLaw(power)); return trialNote("law." + power, true, nil) }
        var s = Stroke(power, hit: subject, value: value); s.isLast = true
        switch subject { case let .being(b): s.at = place(b) ?? .zero; case let .structure(k): s.at = structures[k]!.middle; case let .group(g): s.at = groups[g]!.middle; case let .tile(i): s.at = land.middle(i); case let .cloud(c): s.at = SIMD2(clouds[c]!.at.x, clouds[c]!.at.y); default: break }
        trialDo(s, as: "card." + power)
    }
    /// Does it, and looks whether the world is another one. One deed in ten is taken back, and everything must be as before.
    @discardableResult private func trialDo(_ s: Stroke, as key: String) -> Bool {
        struct Print: Equatable { var tiles: [Tile], owners: [Ref], souls: Int, groups, things, items, clouds: Set<Ref> }
        func print() -> Print { Print(tiles: land.tiles, owners: land.owner, souls: souls.count, groups: Set(groups.keys), things: Set(structures.keys), items: Set(items.keys), clouds: Set(clouds.keys)) }
        let was = print(), who = ([s.hit, s.from].compactMap { if case let .being(id)? = $0 { id } else { nil } }), before = who.map { (souls[$0].flatMap { try? JSONEncoder.sorted.encode($0) }, people.being($0)?.health, place($0)) }
        let told = history.count, sums = counts.filter { $0.key != "hand.deeds" }, law = laws, years = self.years
        var parts: [Data?] { [try? JSONEncoder.sorted.encode(groups), try? JSONEncoder.sorted.encode(structures), try? JSONEncoder.sorted.encode(items), try? JSONEncoder.sorted.encode(clouds)] }
        let inside = parts, hasUndo = undone.last?.deed, said = wield(s)
        let after = who.map { (souls[$0].flatMap { try? JSONEncoder.sorted.encode($0) }, people.being($0)?.health, place($0)) }
        let changed = was != print() || told != history.count || sums != counts.filter { $0.key != "hand.deeds" } || law != laws || years != self.years || parts != inside || !zip(before, after).allSatisfy { $0.0.0 == $0.1.0 && $0.0.1 == $0.1.1 && $0.0.2 == $0.1.2 }
        trialNote(key, changed, said)
        guard trial!.dice.roll() < 0.1, undone.last?.deed != hasUndo else { return changed }
        _ = undo(); if print() != was { trial!.faults["Taking back \(key) left something behind", default: self.years] = self.years }
        return changed
    }

    /// Every link that leads nowhere and every number that is none: a healthy world has none of them.
    func faults() -> [String] {
        var out: [String] = []
        func check(_ ok: Bool, _ detail: @autoclosure () -> String) { if !ok { out.append(detail()) } }
        func group(_ g: Ref) -> Bool { g == 0 || groups[g] != nil }
        func exists(_ x: Subject) -> Bool {
            switch x {
            case .world: true
            case .being(let id): souls[id] != nil
            case .group(let g): groups[g] != nil
            case .structure(let s): structures[s] != nil
            case .item(let i): items[i] != nil
            case .tile(let i): land.tiles.indices.contains(i)
            case .cloud(let c): clouds[c] != nil
            }
        }
        var joined = Set<BodyID>(), actual = 0, expected = 0
        for (g, ids) in members {
            guard let kind = groups[g]?.kind else { check(false, "missing group \(g) in membership list"); continue }
            joined.removeAll(keepingCapacity: true); actual += ids.count
            for id in ids { check(joined.insert(id).inserted && souls[id]?[kind] == g, "invalid member \(id) of \(kind) \(g)") }
        }
        for (g, x) in groups {
            check(x.id == g && group(x.parent) && group(x.make?.line ?? 0), "\(x.kind) \(g) parent or lineage missing")
            if x.seat != 0, x.kind != .book { check(group(x.seat), "\(x.kind) \(g) seat \(x.seat) missing") }
            for id in [x.leader, x.heir].compactMap({ $0 }) { check(souls[id] != nil, "\(x.kind) \(g) names missing leader/heir \(id)") }
            if let target = x.target { check(exists(target), "\(x.kind) \(g) targets missing \(target)") }
            check(x.sides.joined().allSatisfy(group) && x.regard.keys.allSatisfy(group), "\(x.kind) \(g) has missing counterpart")
            check(x.goods.values.allSatisfy { $0 >= 0 }, "\(x.kind) \(g) owes goods")
        }
        for (id, s) in souls {
            guard let b = people.being(id) else { check(false, "missing body \(id)"); continue }
            check(b.velocity.x.isFinite && b.velocity.y.isFinite && b.velocity.z.isFinite && b.health.isFinite, "nonfinite velocity or health \(id)")
            check(s.mood.isFinite && (0..<8).allSatisfy { s.needs[$0].isFinite }, "nonfinite needs \(id)")
            for k in GroupKind.allCases where s[k] != 0 { expected += 1; check(groups[s[k]]?.kind == k, "\(id) missing \(k) \(s[k])") }
            if let stats = builds[id]?.stats.all { check((0..<SIMD32<Float>.scalarCount).allSatisfy { stats[$0].isFinite }, "nonfinite stats for \(id)") }
            for n in [s.home, s.maker] where n != 0 { check(structures[n] != nil, "\(id) missing home/maker \(n)") }
            for (slot, i) in s.items { check(items[i]?.slot == slot && items[i]?.holder == .being(id), "\(id) invalid \(slot) \(i)") }
        }
        // The reverse edges above are unique and valid, so equality also proves none were omitted.
        check(expected == actual, "\(expected) memberships but \(actual) reverse links")
        for (i, x) in items {
            let valid: Bool = switch x.holder {
            case .being(let id): souls[id]?.items[x.slot] == i
            case .ground(let t): land.tiles.indices.contains(t)
            case .group(let g): groups[g] != nil
            }
            check(i == x.id && valid, "item \(i) invalid holder \(x.holder)")
        }
        for (n, x) in structures { check(x.id == n && group(x.group) && x.residents.allSatisfy { souls[$0] != nil }, "\(x.kind) \(n) missing group or resident") }
        for w in wars { check(groups[w.x]?.kind == .kingdom && groups[w.y]?.kind == .kingdom, "missing side in war \(w)") }
        for g in Set(land.owner) where g != 0 { check(groups[g]?.kind == .village, "missing land owner \(g)") }
        return out
    }
}
private extension JSONEncoder { static var sorted: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan"); return e } }
