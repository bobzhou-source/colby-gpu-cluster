import Foundation
import simd
import VoxelEngine
import WorldSim

// Bringing somebody into the world: one kind at a click, made to measure, or a whole family, army, village or kingdom at once.
// A set-up is `Value.fields`; its keys are the names of the controls in `setUp`.

extension HandDomain {
    static let everybody: [Species] = Lore.species.values.sorted { ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id) }
    static func isBoat(_ s: Species) -> Bool { [.boat, .fishingBoat, .tradeBoat, .ferryBoat].contains(s.kind) }
    static let spawnPowers: [Power] = everybody.map { s in let e = Lore.find(.species, s.id), t = e?.tags ?? []
        let group = isBoat(s) ? "Boats" : t.contains(.giant) ? "Giants" : s.isSapient ? "Peoples" : t.contains(.undead) ? "Undead" : t.contains(.monster) || t.contains(.spirit) ? "Monsters" : t.contains(.insect) ? "Small things" : t.contains(.person) ? "Characters" : t.contains(.machine) || t.contains(.mechanical) ? "Machines" : s.habitat == .water ? "Water animals" : "Animals"
        return Power("hand.spawn.\(s.id)", s.isSapient ? .peoples : .life, group, e?.name ?? s.id, e?.line ?? "", .brush, icon: e?.icon.count == 8 ? e!.icon : []) }
    static let madePowers: [Power] = [
        Power("hand.made", .life, "Made to measure", "Made to measure", "Set somebody up in every detail, then put them down.", .basket),
        Power("hand.kept", .life, "Made to measure", "Kept set-up", "Puts down the set-up chosen on the world's page.", .brush),
        Power("hand.family", .peoples, "Whole groups", "Family", "Two parents, their children, one opinion each.", .basket),
        Power("hand.army", .peoples, "Whole groups", "Army", "A captain and everybody who does as he says.", .basket),
        Power("hand.village", .peoples, "Whole groups", "Village", "A dozen people who already know whose turn it is.", .basket),
        Power("hand.kingdom", .peoples, "Whole groups", "Kingdom", "A capital, a crown and a guard to keep both.", .basket)]
    static func name(_ s: Species) -> String { Words.species(s.id) }
    static func choices(_ k: Entry.Kind) -> [(id: String, name: String)] { Lore.all(k).map { ($0.id, $0.name) }.sorted { $0.name < $1.name } }
    static let peoples = everybody.filter(\.isSapient)

    /// The window before the first stroke. `now`: what was entered so far.
    public static func setUp(_ power: String, _ now: Value?) -> Page? {
        func text(_ k: String, _ label: String, _ was: String = "") -> Page.Line { .init(label, power: k, control: .text(now?[k]?.text ?? was)) }
        func number(_ k: String, _ label: String, _ was: Double, _ range: ClosedRange<Double>) -> Page.Line {
            var value = now?[k]?.number ?? was
            if k == "look", value > 255 { value = value.truncatingRemainder(dividingBy: 256) }
            return .init(label, power: k, control: .number(value, min(range.lowerBound, value)...max(range.upperBound, value)))
        }
        func one(_ k: String, _ label: String, _ all: [(id: String, name: String)], _ was: String) -> Page.Line { .init(label, power: k, control: .choice(all, now: [now?[k]?.pick ?? was], many: false)) }
        func many(_ k: String, _ label: String, _ all: [(id: String, name: String)]) -> Page.Line { .init(label, power: k, control: .choice(all, now: now?[k]?.picks ?? [], many: true)) }
        func kinds(_ a: [Species]) -> [(id: String, name: String)] { a.map { ($0.id, name($0)) }.sorted { $0.1 < $1.1 } }
        let gear = choices(.item), stuff = [("", "Usual")] + choices(.material)
        switch power {
        case "hand.made": return Page(nil, "Made to measure", "Everything left alone comes as it usually does.", [
            Page.Section("Who", [one("species", "Kind", kinds(everybody), "human"), text("name", "Name"), one("sex", "Sex", [("", "Either"), ("female", "Female"), ("male", "Male")], ""), number("age", "Age in years", -1, -1...1000), number("look", "Looks", -1, -1...255), number("level", "Level", 1, 1...200), number("money", "Money", 0, 0...1_000_000), number("mood", "Mood", 0, -1...1), .init("Favourite", power: "favourite", control: .toggle(now?["favourite"]?.isOn ?? false)), .init("An egg", power: "egg", control: .toggle(now?["egg"]?.isOn ?? false))]),
            Page.Section("Traits", [many("traits", "Traits", choices(.trait))]), Page.Section("Statuses", [many("statuses", "Under", choices(.status))]), Page.Section("Gear", [many("items", "Wears", gear), one("material", "Made of", stuff, "")]), Page.Section("Magic", [many("spells", "Knows", choices(.spell))]), Page.Section("Belongs", [text("village", "Village, by name"), many("offices", "Is", [("king", "King"), ("leader", "Village leader")])])])
        case "hand.family": return Page(nil, "Family", "", [Page.Section("Who", [one("species", "Kind", kinds(everybody.filter { $0.birth == .live || $0.birth == .eggs }), "human"), text("name", "Family name"), number("count", "Children", 3, 0...20)])])
        case "hand.army": return Page(nil, "Army", "", [Page.Section("Who", [one("species", "Kind", kinds(peoples), "human"), text("name", "Name"), number("count", "Soldiers", 12, 1...200), many("items", "Each carries", gear), one("material", "Made of", stuff, "")])])
        case "hand.village", "hand.kingdom": return Page(nil, power == "hand.village" ? "Village" : "Kingdom", "", [Page.Section("Who", [one("species", "People", kinds(peoples), "human"), text("name", "Name"), number("count", "Inhabitants", power == "hand.village" ? 12 : 24, 2...200)])])
        case "hand.traits": return Page(nil, "Basket of traits", "Tip it over anybody.", [Page.Section("In it", [many("give", "Give", choices(.trait)), many("take", "Take away", choices(.trait))])])
        case "hand.statuses": return Page(nil, "Basket of statuses", "Tip it over anybody.", [Page.Section("In it", [many("give", "Give", choices(.status)), many("take", "Cure", choices(.status)), number("years", "Lasting, in months", 6, 1...1200)])])
        case "hand.items": return Page(nil, "Basket of gear", "Tip it over anybody, or over the bare ground.", [Page.Section("In it", [many("give", "Give", gear), one("material", "Made of", stuff, "")])])
        case "hand.turn": return Page(nil, "Change of kind", "Same person, other feet.", [Page.Section("Into", [one("species", "Kind", kinds(everybody), "wolf"), number("months", "Months, 0 for good", 0, 0...1200)])])
        case "hand.groups": return Page(nil, "New papers", "Whoever is under it belongs elsewhere from now on.", [Page.Section("Into", [one("kind", "What", GroupKind.belonging.map { ("\($0)", Words.title("\($0)")) }, "village"), text("name", "Its name; empty: none")])])
        default: return nil } }
    /// What a being would be entered as: to keep somebody as a set-up.
    func mould(of id: BodyID, _ r: Realm) -> Value? { guard let x = r.souls[id] else { return nil }; let kinds = x.items.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { r.items[$0.value] }
        var f: [String: Value] = ["species": .text(x.species), "name": .text(x.name), "sex": .text(x.sex == .none ? "" : "\(x.sex)"), "age": .number((r.years - x.born).rounded()), "look": .number(Double((r.people.being(id)?.look ?? 0) & 0xff)), "level": .number(Double(x.level)), "money": .number(Double(x.money)), "mood": .number(Double(x.mood)), "traits": .list(x.traits.sorted()), "statuses": .list(x.statuses.filter { $0.value > 1e9 }.keys.sorted()), "items": .list(kinds.map(\.kind)), "material": .text(kinds.first?.material ?? ""), "spells": .list(x.spells.sorted()), "favourite": .switched(x.isFavourite)]
        if let v = r.groups[x[.village]] { f["village"] = .text(v.name) }; if x.office == "king" || x.office == "leader" { f["offices"] = .list([x.office]) }; return .fields(f) }

    // MARK: Putting down
    /// With its line of descent: near its like it joins theirs, elsewhere it begins a new one.
    @discardableResult func bring(_ species: String, at p: SIMD2<Float>, _ v: Value? = nil, _ r: Realm, parents: (BodyID, BodyID)? = nil) -> BodyID? { guard let k = Lore.species[species] else { return nil }; let life = r.lifespan(species), age = v?["age"]?.number.flatMap { $0 < 0 ? nil : $0 }
        let old = age ?? (parents != nil ? Double(r.dice.roll()) * life * 0.15 : life * (0.22 + 0.2 * Double(r.dice.roll()))), kin = r.makeNear(species, p)
        guard let id = r.create(species, at: p, shape: { s in s.born = r.years - old; s.isGrown = old >= life * 0.18 || k.birth == .none || k.birth == .made; if let x = v?["sex"]?.pick, s.sex != .none { if x == "female" { s.sex = .female } else if x == "male" { s.sex = .male } }
            if let n = v?["name"]?.text, !n.isEmpty { s.name = String(n.prefix(30)); s.isTouched = true }; if let t = v?["traits"]?.picks { s.traits.formUnion(t.filter { Lore.find(.trait, $0) != nil }) }; if let t = v?["spells"]?.picks { s.spells.formUnion(t) }
            if let x = v?["level"]?.number { s.level = max(1, Int(x.rounded())) }; if let x = v?["money"]?.number { s.money = max(0, Int(x.rounded())) }; if let x = v?["mood"]?.number { s.mood = max(-1, min(1, Float(x))) }; s.isFavourite = v?["favourite"]?.isOn ?? false; if v?["egg"]?.isOn == true { s.isEgg = true; s.isGrown = false; s.born = r.years }
            if let (a, b) = parents { (s.mother, s.father) = (a, b); s.generation = (r.souls[a]?.generation ?? 0) + 1 } }) else { return nil }
        // A set of traits may hold two that exclude each other: the later one wins, as on a page.
        if let t = v?["traits"]?.picks { for x in t { r.lose(id, x); r.gain(id, x) } }
        if let x = v?["look"]?.number, x >= 0, let b = r.people.being(id) { r.people.turn(id, into: k.kind, look: (b.look & 0xff00) | UInt16(x.rounded().truncatingRemainder(dividingBy: 256))) }
        if r.souls[id]![.make] == 0, k.birth != .none { let m = kin ?? r.found(.make, "\(Words.species(species)) of \(r.christen(.make, by: id))", by: nil) { $0.make = Make(species: species, diet: k.diet); $0.middle = p }; r.join(id, .make, m) }
        if r.souls[id]!.name.isEmpty { r.souls[id]!.name = k.isSapient ? r.christen(.family, by: id) : "" }
        for x in v?["statuses"]?.picks ?? [] { r.afflict(id, x, for: 0) }; let stuff = v?["material"]?.pick ?? ""; for x in v?["items"]?.picks ?? [] { equip(id, x, stuff, r) }
        if let n = v?["village"]?.text, !n.isEmpty, let g = r.groups.values.filter({ $0.kind == .village && $0.ended == nil && $0.name.caseInsensitiveCompare(n) == .orderedSame }).min(by: { $0.id < $1.id }) { settle(id, .village, g.id, r); for o in v?["offices"]?.picks ?? [] { enthrone(id, o, r) } }
        if v == nil { r.afflict(id, "newcomer", for: 60) }; return id }
    func equip(_ id: BodyID, _ item: String, _ stuff: String, _ r: Realm) { make(item, stuff, .being(id), r) }
    /// Copper unless the god or the thing itself says otherwise.
    @discardableResult func make(_ item: String, _ stuff: String, _ to: Item.Holder, _ r: Realm) -> Ref? { guard let e = Lore.find(.item, item) else { return nil }; guard let m = [stuff, "copper"].first(where: { !$0.isEmpty && Things.isMade(e, of: $0) }) ?? Lore.all(.material).map(\.id).sorted().first(where: { Things.isMade(e, of: $0) }) else { return nil }; return r.part(GiftsDomain.self).forge(item, of: m, for: to, r) }
    /// Spots for so many, in a small crowd around the pointer.
    private func spots(_ n: Int, _ s: Stroke, _ r: Realm) -> [SIMD2<Float>] { if n == 1 { return [s.at] }; let wide = max(s.brush.radius, Int(Double(n).squareRoot() / 2)), a = r.land.under(s.at, Brush(radius: wide, shape: s.brush.shape)); return (0..<n).map { _ in (r.dice.pick(a).map(r.land.middle) ?? s.at) + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 0.8 } }
    func spawn(_ species: String, _ s: Stroke, _ r: Realm, _ v: Value? = nil) -> String? { guard Lore.species[species] != nil else { return "Nobody knows this kind." }
        // A trail is thinner than the first handful.
        let n = min(200, s.isFirst ? max(1, s.amount) : max(1, s.amount / 10)), made = spots(n, s, r).compactMap { bring(species, at: $0, v, r) }; r.counts["spawned", default: 0] += made.count
        if made.isEmpty { return "\(Words.species(species)) cannot stand here." }; return s.isFirst ? made.count == 1 ? "\(Words.species(species)): \(r.groups[r.souls[made[0]]![.make]]?.name ?? "one of a kind")." : "\(made.count) arrive." : nil }
    /// Before the click: joins whom, or begins what. The thread shows to whom.
    public func foretell(_ s: Stroke, _ r: Realm) -> String? { thread = nil; let part = s.power.split(separator: ".").map(String.init); guard part.first == "hand", part.count > 1 else { return nil }
        let kind: String? = switch part[1] { case "spawn": part.count > 2 ? part[2] : nil; case "made", "family", "army", "village", "kingdom": s.value?["species"]?.pick ?? "human"; case "kept": keptNow?.value["species"]?.pick; default: nil }
        if let kind, let k = Lore.species[kind] { guard r.people.footing(near: s.at) != nil || k.habitat != .land && r.land.index(s.at).map({ r.land[$0].soil.isSea }) == true else { return "\(Words.species(kind)) cannot stand here." }
            guard k.birth != .none else { return "One of a kind, wherever it stands." }
            if let m = r.makeNear(kind, s.at), let g = r.groups[m] { let next = (r.members[m] ?? []).compactMap { id in r.people.being(id).map { (id, simd_distance(SIMD2($0.place.x, $0.place.y), s.at)) } }.min { ($0.1, $0.0) < ($1.1, $1.0) }; if let next, let b = r.people.being(next.0) { thread = (SIMD3(s.at, b.place.z + 0.6), b.place + SIMD3(0, 0, 0.6)) }; return "Joins \(g.name)." }
            return "Begins a new line of \(Words.species(kind))." }
        let n = { self.meant(s, r).count }
        switch part[1] { case "magnet", "pack", "clone", "erase", "kill", "heal", "revive", "traits", "statuses", "turn", "groups", "home", "favourite": let k = n(); return k == 0 ? "Nobody here." : k == 1 ? "One is meant." : "\(k) are meant."
        case "unpack": return basket.isEmpty ? "The basket is empty." : "\(name(basket[0], r)) comes out first."; case "stamp": return cut == nil ? "Copy some land first." : "Lays \(cut!.tiles.count) tiles down."
        case "send": return r.people.footing(near: s.at) == nil ? "Nobody can stand there." : nil; default: return nil } }

    // MARK: Whole groups
    func raise(_ what: String, _ s: Stroke, _ r: Realm) -> String? { let v = s.value, species = v?["species"]?.pick ?? "human", called = v?["name"]?.text ?? ""; guard Lore.species[species] != nil else { return "Nobody knows this kind." }
        guard r.people.footing(near: s.at) != nil else { return "Nobody can stand here." }
        func crowd(_ n: Int, _ v: Value? = nil) -> [BodyID] { spots(n, s, r).compactMap { bring(species, at: $0, v, r) } }
        switch what {
        case "family": guard let a = bring(species, at: s.at + [0.4, 0], .fields(["sex": .text("female")]), r), let b = bring(species, at: s.at - [0.4, 0], .fields(["sex": .text("male")]), r) else { return "There is no room here." }
            let g = r.found(.family, called.isEmpty ? r.christen(.family, by: a) : called, by: a) { $0.isNamedByGod = !called.isEmpty }; r.souls[a]!.lover = b; r.souls[b]!.lover = a; r.feel(a, for: b, 0.8); r.feel(b, for: a, 0.8); var all = [a, b]
            for p in spots(max(0, Int(v?["count"]?.number ?? 3)), s, r) { if let c = bring(species, at: p, nil, r, parents: (a, b)) { all.append(c); r.souls[a]!.children += 1; r.souls[b]!.children += 1; r.feel(a, for: c, 0.7); r.feel(c, for: a, 0.7); r.feel(b, for: c, 0.7) } }
            for id in all { r.join(id, .family, g) }; return "The family \(r.groups[g]!.name) moves in."
        case "army": let all = crowd(max(1, min(200, Int((v?["count"]?.number ?? 12).rounded())))); guard !all.isEmpty else { return "There is no room here." }; let own = r.owner(at: s.at)
            // Soldiers without a village to come home to go their own ways: in the wild they pitch one.
            let home = r.groups[own]?.kind == .village ? own : settleHere(all, at: s.at, "", r); guard home != 0 else { return "\(all.count) arrive, but an army needs a village and none can stand here." }; let king = r.groups[home]!.parent, c = all.first { r.souls[$0]!.office.isEmpty } ?? all[0]
            let g = r.found(.army, called.isEmpty ? "\(Words.species(species)) company" : called, by: c) { $0.parent = king; $0.seat = home; $0.isNamedByGod = !called.isEmpty }; r.souls[c]!.office = "captain"; let gear = v?["items"]?.picks ?? ["sword"], stuff = v?["material"]?.pick ?? ""
            for id in all { settle(id, .army, g, r); for x in gear { equip(id, x, stuff, r) }; r.renew(id) }
            return "\(r.groups[g]!.name): \(all.count) strong, in the service of \(r.groups[king]?.name ?? r.groups[home]!.name)."
        default: let all = crowd(max(2, min(200, Int((v?["count"]?.number ?? (what == "kingdom" ? 24 : 12)).rounded())))); guard let first = all.first else { return "There is no room here." }
            let g = settleHere(all, at: s.at, called, r); guard g != 0 else { return "A village cannot stand here." }
            guard what == "kingdom" else { return "\(r.groups[g]!.name) is founded." }
            var k = r.groups[g]!.parent; if k == 0 { let st = r.part(StatesDomain.self); _ = st.found(.kingdom, by: first, r); k = r.groups[g]!.parent }; guard k != 0 else { return "\(r.groups[g]!.name) is founded, but it will not have a king." }
            if !called.isEmpty { r.heed(.group(k)); r.groups[k]!.name = called; r.groups[k]!.isNamedByGod = true }; if r.groups[k]!.leader == nil { enthrone(first, "king", r) }
            for id in all.suffix(all.count / 4) { equip(id, "sword", "", r) }; return "\(r.groups[k]!.name) begins, with \(all.count) people and a crown." } }
    /// A village of these people here; 0 if it cannot be.
    func settleHere(_ ids: [BodyID], at p: SIMD2<Float>, _ called: String, _ r: Realm) -> Ref { var s = Stroke("towns.found", at: p); s.chosen = ids; s.from = ids.first.map(Subject.being); _ = r.ask(s); let g: Ref = ids.compactMap { r.souls[$0]?[.village] }.first { $0 != 0 } ?? 0; guard g != 0 else { return 0 }
        for id in ids where r.souls[id]?[.village] != g { settle(id, .village, g, r) }; if !called.isEmpty { r.heed(.group(g)); r.groups[g]!.name = called; r.groups[g]!.isNamedByGod = true }; return g }

    /// Another just like it, a stranger to its home, its crown and its love. The original counts as its parent.
    func double(_ id: BodyID, at p: SIMD2<Float>, _ r: Realm) -> BodyID? { guard let x = r.souls[id], let b = r.people.being(id), let n = r.create(x.species, at: p, shape: { s in s = x; s.groups = .zero; s.items = [:]; s.lover = nil; s.job = ""; s.office = ""; s.home = 0; s.urge = ""; s.task = ""; s.nearly = []; s.rests = [:]; s.memories = x.memories; s.mother = id; s.father = nil; s.children = 0; s.kills = 0; s.isTouched = true
            for k in ["possessed", "carried", "ordered", "follower"] { s.statuses[k] = nil } }) else { return nil }
        r.people.turn(n, into: b.kind, look: b.look); for k in [GroupKind.make, .clan, .family, .culture, .religion, .language] where x[k] != 0 { r.join(n, k, x[k]) }
        for i in x.items.values.sorted() { guard var c = r.items[i] else { continue }; c.id = r.ref(); c.holder = .ground(0); c.past = []; c.isFavourite = false; r.items[c.id] = c; r.give(c.id, to: n) }
        for q in Part.allCases where x.lost & q.mark != 0 { r.people.sever(n, q, velocity: .zero) }; if b.health < 1, b.health > 0 { r.people.hurt(n, 1 - b.health, push: .zero, cause: .hand) }; r.cheer(n, -0.05, "There is another one of me."); r.cheer(id, 0.02, "Somebody finally understands me."); return n }
}
extension GroupKind { /// Those that people are in, as opposed to wars, plots and books.
    static let belonging: [GroupKind] = [.village, .kingdom, .clan, .family, .culture, .religion, .language, .army, .make] }
extension Realm { /// Years a kind usually lives, before traits and genes.
    func lifespan(_ species: String) -> Double { let e = Lore.find(.species, species); return max(1, Double((Stats.plain[.lifespan] + (e?.add[.lifespan] ?? 0)) * (e?.times[.lifespan] ?? 1))) } }
