import Foundation
import simd
import VoxelEngine
import WorldSim

/// The god's own hands: bringing anybody into the world, taking them about, becoming them, and changing everything about anything.
public final class HandDomain: Domain {
    public static let name = "hand"
    public static let powers: [Power] = [
        Power("hand.magnet", .life, "By hand", "Crane magnet", "Lifts whoever is under it. They dangle, and grumble.", .brush, icon: ["..rrrr..", ".rr..rr.", ".rr..rr.", ".rr..rr.", ".rr..rr.", ".gg..gg.", ".ww..ww.", "........"]),
        Power("hand.flick", .life, "By hand", "Rubber band", "Pull somebody back, let go, apologise later.", .sling, icon: ["n......n", "ny....yn", "n.y..y.n", "n..yy..n", "n..ss..n", ".n....n.", "..nnnn..", "...nn..."]),
        Power("hand.pack", .life, "By hand", "Into the basket", "Room for everybody. They keep their names, loves and grudges.", .brush, icon: ["........", "..nnnn..", ".n....n.", "nnnnnnnn", "nsnsnsnn", "nnsnsnsn", ".nsnsnn.", "..nnnn.."]),
        Power("hand.unpack", .life, "By hand", "Out of the basket", "In the order in which they went in, a little rumpled.", .brush, icon: ["...ee...", "..eeee..", "...ee...", "nnnnnnnn", "nsnsnsnn", "nnsnsnsn", ".nsnsnn.", "..nnnn.."]),
        Power("hand.clone", .life, "By hand", "Carbon copy", "Another just like it, blotting paper included.", .brush, icon: ["bbbb....", "bwwb....", "bwwbcccc", "bbbbcwwc", "....cwwc", "....cccc", "........", "........"]),
        Power("hand.erase", .life, "By hand", "Eraser", "Rubs out the living. It does not do houses.", .brush, icon: ["........", "....mmm.", "...mmmmm", "..mmmmm.", ".wmmmm..", "wwwmm...", ".ww.....", "gg.g.g.."]),
        Power("hand.heal", .gifts, "By hand", "Mend", "Everything back where it belongs, limbs included.", .brush, icon: ["........", "...rr...", "...rr...", ".rrrrrr.", ".rrrrrr.", "...rr...", "...rr...", "........"]),
        Power("hand.revive", .gifts, "By hand", "On second thoughts", "Whoever just died did not.", .brush),
        Power("hand.kill", .ruin, "By hand", "Off switch", "It was only a switch.", .brush, icon: ["..gggg..", ".g....g.", "g..rr..g", "g..rr..g", "g......g", "g......g", ".g....g.", "..gggg.."]),
        Power("hand.stork", .life, "By hand", "Stork", "Delivers at once. Takes nothing back.", .brush, icon: ["..ww....", ".owww...", "oo.www..", "...wwwkk", "..rrwwk.", ".wrrw...", ".ww.o...", "....o..."]),
        Power("hand.home", .life, "Orders", "Send home", "It is late, and somebody left the lamp on.", .brush),
        Power("hand.send", .life, "Orders", "Send there", "Whoever is in your loop feels that something nice is over there.", .click),
        Power("hand.gather", .life, "Orders", "Call the favourites", "Everybody with a porch light comes here.", .click),
        Power("hand.fight", .life, "Orders", "Make them fight", "One click for each. They will find a reason.", .pair),
        Power("hand.love", .life, "Orders", "Make them love", "They bump into each other. The rest is up to them.", .pair),
        Power("hand.befriend", .life, "Orders", "Make them friends", "It starts with borrowing a ladder.", .pair),
        Power("hand.follow", .life, "Orders", "Follow somebody", "The first walks after the second until it forgets why.", .pair),
        Power("hand.convert", .peoples, "Orders", "Convert", "The first takes over the second's faith, tongue and ways.", .pair),
        Power("hand.join", .peoples, "Orders", "Move to a village", "The first gets the papers of wherever the second click lands.", .pair),
        Power("hand.own", .life, "Orders", "Give an animal", "The animal first, then whoever gets it. It comes with instructions. It has eaten them.", .pair),
        Power("hand.possess", .life, "Orders", "Become", "Take the wheel. The strong-minded write you a ticket.", .click),
        Power("hand.favourite", .life, "Orders", "Porch light", "Marks a favourite with a warm little lamp.", .click, icon: ["...kk...", "..kyyk..", ".kywwyk.", ".kywwyk.", ".kyyyyk.", "..kkkk..", "...kk...", "...kk..."]),
        Power("hand.traits", .gifts, "Baskets", "Basket of traits", "Fill it, then tip it over a crowd.", .basket),
        Power("hand.statuses", .gifts, "Baskets", "Basket of statuses", "Fill it, then tip it over a crowd.", .basket),
        Power("hand.items", .gifts, "Baskets", "Basket of gear", "Fill it, then tip it over a crowd or an empty field.", .basket),
        Power("hand.turn", .gifts, "Baskets", "Change of kind", "Same person, other feet.", .basket),
        Power("hand.groups", .peoples, "Baskets", "New papers", "Another village, faith or family for whoever is under it.", .basket),
        Power("hand.copy", .land, "Copy and stamp", "Copy land", "Remembers the ground under the brush.", .click, icon: ["w.w.w.w.", ".......w", "w.eee...", "..eeee.w", "w.eeee..", "...ee..w", "w.......", ".w.w.w.w"]),
        Power("hand.stamp", .land, "Copy and stamp", "Stamp land", "Lays the same ground down again, somewhere else.", .click, icon: ["...nn...", "...nn...", "...nn...", "..nnnn..", ".nnnnnn.", ".NNNNNN.", "........", ".eeeeee."])] + madePowers + spawnPowers
    public static let urges = urgesOfHand, entries = entriesOfUrges
    static let hatch = "Maintenance hatch"
    public static let laws: [Law] = [
        Law("hand.unhurt", hatch, "Nobody dies by hand", "Your flicks and drops never hurt.", false),
        Law("hand.run.land", hatch, "The ground lives", "Plants spread and rivers flow.", true),
        Law("hand.run.sky", hatch, "Weather happens", "Clouds carry rain and snow.", true),
        Law("hand.run.body", hatch, "Bodies age and hunger", "Creatures grow old and need food.", true),
        Law("hand.run.life", hatch, "Animals behave", "Animals hunt, flee and breed.", true),
        Law("hand.run.horror", hatch, "The night has teeth", "Horrors wake and stalk their prey.", true),
        Law("hand.run.gore", hatch, "Blood flows and dries", "Wounds leave trails that fade.", true),
        Law("hand.run.towns", hatch, "Towns work", "Villagers farm and build houses.", true),
        Law("hand.run.states", hatch, "Politics happen", "Rulers make peace and start wars.", true),
        Law("hand.run.ruin", hatch, "Disasters happen", "Disasters run their course.", true),
        Law("hand.run.gifts", hatch, "Illness and magic run", "Diseases spread and spells take effect.", true),
        Law("hand.prayers", "Peoples", "Prayers", "People in trouble ask you for help.", true)
    ]

    // What the hand holds at the moment, and what is kept with the world.
    var tasks: [BodyID: Task] = [:], blows: [BodyID: Double] = [:], chosenSpell = ""
    var hung: [Load] = [], crane = SIMD2<Float>.zero, basket: [Cargo] = [], lift: Realm.Before.Lift?, falling: [Flight] = []
    var pull = SIMD2<Float>.zero
    /// Your last deeds, and those whose end is still open.
    var acts: [Act] = [], stories: [Story] = []
    /// What is asked of you, the gravest first.
    var prayers: [Prayer] = []
    /// In which year a place ("12.hunger") or somebody ("b3.child") last got up from a prayer.
    var prayed: [String: Double] = [:]
    /// The same, for what was asked in vain.
    var unheard: [String: Double] = [:]
    /// When the last plate with a prayer went away, what it was about, and whether you hold a power just now.
    var quietSince: Double?, rang: Prayer.Kind?, isHandFull = false
    /// What somebody made to measure could not be given, for the answer.
    var lacking = ""
    struct Kept: Codable { var name: String, value: Value }
    var kept: [Kept] = [], keptIndex = 0; var keptNow: Kept? { kept.indices.contains(keptIndex) ? kept[keptIndex] : kept.first }
    struct Cut { var tiles: [SIMD2<Int32>: Tile] }
    var cut: Cut?
    public init() {}
    public func begin(_ r: Realm) {
        guard r.plan.shape != .city else { return }
        func start(_ kind: String, count: Int) {
            let ground = r.land.tiles.indices.filter { !r.land[$0].soil.isSea && !r.land[$0].isBuilt && !r.land[$0].cover.isWall }
            for _ in 0..<count { if let tile = r.dice.pick(ground) { bring(kind, at: r.land.middle(tile), nil, r) } }
        }
        if r.plan.switches["peoples"] == true { r.part(LifeDomain.self).settlers("human", r) }
        if r.plan.switches["monsters"] == true {
            let kinds = Self.everybody.filter { !$0.isSapient && $0.habitat != .water && Lore.find(.species, $0.id)?.tags.contains(.monster) == true }
            if let kind = r.dice.pick(kinds) { start(kind.id, count: 2) }
        }
    }

    func physics(_ r: Realm) { steer(r); if !hung.isEmpty { dangle(r) }; if !falling.isEmpty { fall(r) } }
    public func step(_ r: Realm) { physics(r); story(r); attend(r)
        if r.steps % 300 == 0 { tasks = tasks.filter { r.souls[$0.key] != nil && r.time - $0.value.until < 10 }; blows = blows.filter { r.time - $0.value < 60 } } }

    public func wield(_ s: Stroke, _ r: Realm) -> String? { let p = s.power.split(separator: ".", omittingEmptySubsequences: false).map(String.init); guard p.count > 1 else { return nil }; let rest = p.dropFirst(2).joined(separator: ".")
        switch p[1] {
        case "spawn": return spawn(rest, s, r); case "made": return spawn(s.value?["species"]?.pick ?? "human", s, r, s.value ?? .fields([:]))
        case "kept": guard let k = keptNow else { return "Nothing is kept. A being's page can keep it as a set-up." }; 
            // A set-up remembers which window it was made in.
            if let w = k.value["power"]?.text, !["hand.made", "hand.kept"].contains(w) { var t = s; (t.power, t.value) = (w, k.value); return r.ask(t) }; return spawn(k.value["species"]?.pick ?? "human", s, r, k.value)
        case "family", "army", "village", "kingdom": return raise(p[1], s, r)
        case "be": return change(rest, s, r); case "group": return changeGroup(rest, s, r); case "thing": return changeThing(rest, s, r); case "tile": return changeTile(rest, s, r); case "world": return changeWorld(rest, s, r); case "cloud": return changeCloud(rest, s, r)
        case "magnet", "lift": return magnet(s, r); case "flick": return flick(s, r); case "pack": return pack(s, r); case "unpack": return unpack(s, r); case "send": return send(s, r); case "possess": return possess(meant(s, r, isBrush: false), r)
        case "copy": return copy(s, r); case "stamp": return stamp(s, r)
        case "clone": var n = 0; for id in meant(s, r) where r.isAlive(id) && !r.held.contains(id) && r.souls[id]!.born < r.years { guard let at = r.place(id) else { continue }; n += double(id, at: at + SIMD2(0.7, 0.3), r) == nil ? 0 : 1 }; return n == 0 ? "Nobody here to copy." : n == 1 ? "One more of the same." : "\(n) more of the same."
        case "stork": var done: Set<BodyID> = [], n = 0
            for id in meant(s, r) where r.isAlive(id) && !r.held.contains(id) && !done.contains(id) {
                guard let x = r.souls[id], x.isGrown, let k = Lore.species[x.species], k.birth != .none, k.birth != .made, k.birth != .pattern else { continue }
                // One parcel for the two of them.
                done.insert(id); if let l = x.lover { done.insert(l) }
                if r.giveBirth(id) == nil { n += 1 }
            }
            return n == 0 ? "Nobody here to hand a child to." : n == 1 ? "A parcel for one house." : "\(n) parcels."
        case "erase": let ids = meant(s, r); rubOut(ids, r); return ids.isEmpty ? nil : ids.count == 1 ? "Rubbed out." : "\(ids.count) rubbed out."
        case "kill": return switchOff(meant(s, r).filter(r.isAlive), r)
        case "heal": let ids = meant(s, r).filter(r.isAlive); for id in ids { heal(id, r) }; return ids.isEmpty ? nil : ids.count == 1 ? "Good as new." : "\(ids.count) as good as new."
        case "revive": let ids = meant(s, r).filter { !r.isAlive($0) } + r.part(GoreDomain.self).exhume(s, r); for id in ids { heal(id, r); r.cheer(id, 0.1, "I had the strangest rest.") }; return ids.isEmpty ? "Nobody here is dead." : ids.count == 1 ? "\(name(ids[0], r)) sits up." : "\(ids.count) sit up."
        case "home": var n = 0; for id in meant(s, r) { if goHome(id, r) { n += 1 } }; return n == 0 ? "Nobody here has a home to go to." : "\(n) on the way home."
        case "gather": var t = s; t.chosen = r.souls.keys.sorted().filter { r.souls[$0]!.isFavourite && r.isAlive($0) }; t.hit = nil; return t.chosen.isEmpty ? "Nobody has a porch light yet." : send(t, r)
        case "fight", "love", "befriend", "follow", "convert", "join", "own": return couple(p[1], s, r)
        case "favourite": return favour(s, r)
        case "traits", "statuses", "items", "turn", "groups": return tip(p[1], s, r)
        case "poke": guard let id = being(s.hit) ?? s.chosen.first, r.souls[id] != nil else { return nil }; r.heed(.being(id)); return poke(id, r)
        case "keep": guard let v = s.value else { return nil }; keep(v, r); return "Kept."
        default: return nil } }

    // MARK: Powers on somebody
    func name(_ id: BodyID, _ r: Realm) -> String { guard let s = r.souls[id] else { return "Somebody" }; return s.name.isEmpty ? "the \(Words.species(s.species).lowercased())" : s.name }
    func heal(_ id: BodyID, _ r: Realm) { r.heed(.being(id)); for p in Part.allCases { r.people.restore(id, p) }; r.souls[id]!.lost = 0; r.mend(id, 1e6); for k in r.souls[id]!.statuses.keys.sorted() where Self.ills.contains(k) { r.cure(id, k) }; r.souls[id]!.needs = simd_max(r.souls[id]!.needs, .init(repeating: 0.7)); r.renew(id); r.tell(Tiding(.healed, id, at: r.place(id))) }
    /// Whatever takes health away by itself, or that others call a sickness.
    static let ills: Set<String> = Set(Lore.all(.status).filter { e in e.tags.contains(.infected) || e.group.lowercased().contains("ill") || e.rules.contains { $0.when == .always && $0.thens.contains { if case let .health(x, _) = $0 { x < 0 } else { false } } } }.map(\.id)).union(["bleeding", "poisoned", "sick", "infected", "spored", "burning", "stunned", "pale", "bitten", "starving", "coughing"])
    func goHome(_ id: BodyID, _ r: Realm) -> Bool { guard r.isAlive(id), let x = r.souls[id] else { return false }; let p = r.structures[x.home].map { SIMD2($0.middle.x, $0.low.y - 0.6) } ?? r.groups[x[.village]].flatMap { $0.ended == nil ? $0.middle : nil }; guard let p else { return false }; tell([id], Task(kind: .home, goal: p, other: nil, until: r.time + 120), r); return true }
    private func being(_ s: Subject?) -> BodyID? { if case let .being(id)? = s { id } else { nil } }
    func couple(_ what: String, _ s: Stroke, _ r: Realm) -> String? { let a = s.chosen.isEmpty ? (being(s.from).map { [$0] } ?? []) : s.chosen
        if what == "join" { let to: Ref = being(s.hit).flatMap { r.souls[$0]?[.village] } ?? { if case let .structure(b)? = s.hit { r.structures[b]?.group } else if case let .group(g)? = s.hit { g } else { nil } }() ?? r.owner(at: s.at); guard let g = r.groups[to], g.ended == nil, !a.isEmpty else { return "Click a person first, then a village." }; for id in a { settle(id, g.kind, to, r) }; return "Welcome to \(g.name)." }
        guard let b = being(s.hit), !a.isEmpty, a != [b], r.isAlive(b) else { return "That takes two." }; let x = a.filter { $0 != b && r.isAlive($0) }; guard !x.isEmpty else { return "That takes two." }; r.heed(.being(b))
        if what == "love", !(r.souls[x[0]]?.isGrown ?? false) || !(r.souls[b]?.isGrown ?? false) { return "They are children. Let them build a tree house." }
        switch what {
        case "own": let life = r.part(LifeDomain.self); guard let pet = x.first(where: { life.mayOwn(b, $0, r) }) else { return x.contains { r.has($0, tag: .beast) } ? "\(name(b, r)) cannot look after that." : "An animal first, then somebody to look after it." }
            life.bestow(pet, on: b, r); return "\(name(pet, r)) belongs to \(name(b, r)) now. So does the vacuuming."
        case "fight": for id in x { r.feel(id, for: b, -0.6); r.feel(b, for: id, -0.6) }; tell(x, Task(kind: .attack, other: b, until: r.time + 90), r); tell([b], Task(kind: .attack, other: x[0], until: r.time + 90), r); return "\(name(x[0], r)) said something about \(name(b, r))'s hat."
        case "love", "befriend": tell([x[0]], Task(kind: what == "love" ? .court : .befriend, other: b, until: r.time + 90), r); tell([b], Task(kind: .follow, other: x[0], until: r.time + 90), r); return what == "love" ? "\(name(x[0], r)) has noticed \(name(b, r))." : "\(name(x[0], r)) needs to borrow a ladder."
        case "follow": tell(x, Task(kind: .follow, other: b, until: r.time + 240), r); return "\(name(x[0], r)) goes after \(name(b, r))."
        default: var n = 0; for id in x { for k in [GroupKind.religion, .language, .culture] { let g = r.souls[b]![k]; if g != 0, r.souls[id]![k] != g { settle(id, k, g, r); n += 1; r.tell(Tiding(.converted, id, by: b, at: r.place(id), subject: .group(g))) } } }; return n == 0 ? "They already agree on everything." : "\(name(x[0], r)) sees it \(name(b, r))'s way now." } }
    func favour(_ s: Stroke, _ r: Realm) -> String? { var on = false; func flip(_ x: inout Bool) { x.toggle(); on = x }
        switch s.hit { case let .group(g)?: guard r.groups[g] != nil else { return nil }; flip(&r.groups[g]!.isFavourite); case let .item(i)?: guard r.items[i] != nil else { return nil }; flip(&r.items[i]!.isFavourite); case let .structure(b)?: guard r.structures[b] != nil else { return nil }; flip(&r.structures[b]!.isFavourite)
        default: let ids = s.beings.filter { r.souls[$0] != nil }; guard !ids.isEmpty else { return "Click somebody or something." }; on = !ids.allSatisfy { r.souls[$0]!.isFavourite }; for id in ids { r.heed(.being(id)); r.souls[id]!.isFavourite = on } }
        return on ? "The porch light is on." : "The porch light is off." }
    func tip(_ what: String, _ s: Stroke, _ r: Realm) -> String? { let v = s.value, ids = meant(s, r).filter(r.isAlive), give = v?["give"]?.picks ?? [], take = v?["take"]?.picks ?? []
        switch what {
        case "traits": guard !(give + take).isEmpty else { return "The basket is empty." }; for id in ids { for x in take { r.lose(id, x) }; for x in give where Lore.find(.trait, x) != nil { r.gain(id, x) }; touch(id, r) }
        case "statuses": guard !(give + take).isEmpty else { return "The basket is empty." }; let t = (v?["years"]?.number ?? 6) * Realm.month; for id in ids { for x in take { r.cure(id, x) }; for x in give where Lore.find(.status, x) != nil { impose(x, on: id, for: t, r) } }
        case "items": guard !give.isEmpty else { return "The basket is empty." }; let stuff = v?["material"]?.pick ?? ""; for id in ids { for x in give { equip(id, x, stuff, r) } }
            if ids.isEmpty, let i = r.land.index(s.at) { for x in give { make(x, stuff, .ground(i), r) }; return "It lies there, waiting for somebody." }
        case "turn": let k = v?["species"]?.pick ?? "wolf"; guard Lore.species[k] != nil else { return "Into what?" }; for id in ids { r.turn(id, into: k, forSeconds: (v?["months"]?.number ?? 0) * Realm.month); touch(id, r) }
        default: guard let k = GroupKind.belonging.first(where: { "\($0)" == v?["kind"]?.pick ?? "village" }) else { return nil }; let n = v?["name"]?.text ?? "", g = n.isEmpty ? 0 : r.groups.values.filter { $0.kind == k && $0.ended == nil && $0.name.caseInsensitiveCompare(n) == .orderedSame }.map(\.id).min(); guard let g else { return "There is no \(k) called \(n)." }; for id in ids { settle(id, k, g, r) } }
        return ids.isEmpty ? nil : ids.count == 1 ? "\(name(ids[0], r)) got it all." : "\(ids.count) got it all." }
    /// Your word counts for more than having had it once.
    func impose(_ status: StatusID, on id: BodyID, for t: Double, _ r: Realm) { if let i = Illnesses.byStatus[status] { r.lose(id, i.immunity) }; r.afflict(id, status, for: t) }
    func touch(_ id: BodyID, _ r: Realm) { r.heed(.being(id)); r.souls[id]?.isTouched = true }
    func keep(_ v: Value, _ r: Realm) { let n = v["keep"]?.text ?? v["name"]?.text ?? ""; kept.append(Kept(name: n.isEmpty ? "\(Words.species(v["species"]?.pick ?? "human")) \(kept.count + 1)" : n, value: v)); let was = keptIndex; keptIndex = kept.count - 1; r.onUndo { [weak self] _ in guard let self, !self.kept.isEmpty else { return }; self.kept.removeLast(); self.keptIndex = was } }

    // MARK: Land under glass
    func copy(_ s: Stroke, _ r: Realm) -> String? { guard let c = r.land.index(s.at) else { return nil }; let w = r.land.width; var t: [SIMD2<Int32>: Tile] = [:]; for i in r.land.under(s.at, s.brush) { t[SIMD2(Int32(i % w - c % w), Int32(i / w - c / w))] = r.land[i] }; cut = Cut(tiles: t); return "\(t.count) tiles copied." }
    func stamp(_ s: Stroke, _ r: Realm) -> String? { guard let cut else { return "Copy some land first." }; guard let c = r.land.index(s.at) else { return nil }; let w = r.land.width, d = r.land.depth, x = c % w, y = c / w; var n = 0
        for (o, t) in cut.tiles.sorted(by: { ($0.key.y, $0.key.x) < ($1.key.y, $1.key.x) }) { let q = SIMD2(x + Int(o.x), y + Int(o.y)); guard q.x >= 0, q.y >= 0, q.x < w, q.y < d, !r.land[q.y * w + q.x].isBuilt else { continue }; n += 1; r.land.edit(q.y * w + q.x) { $0 = t.stamped } }; return n == 0 ? "The city stands here." : "\(n) tiles laid." }

    struct Saved: Codable { var tasks: [BodyID: Task], basket: [BodyID]?, kept: [Kept], keptIndex: Int, contents: [Cargo]?, drops: [Drop]?, acts: [Act]?, stories: [Story]?, prayers: [Prayer]?, prayed: [String: Double]?, unheard: [String: Double]?, quietSince: Double?, rang: Prayer.Kind? }
    public func save(_ r: Realm) throws -> Data {
        var drops = falling.map(\.drop)
        if !hung.isEmpty { drops.append(Drop(load: hung, from: crane, velocity: .zero, time: r.seconds)) }
        return try PropertyListEncoder.binary.encode(Saved(tasks: tasks, basket: nil, kept: kept, keptIndex: keptIndex, contents: basket, drops: drops, acts: acts, stories: stories, prayers: prayers, prayed: prayed, unheard: unheard, quietSince: quietSince, rang: rang))
    }
    public func load(_ d: Data, _ r: Realm) throws { guard !d.isEmpty else { return }; let s = try PropertyListDecoder().decode(Saved.self, from: d); (kept, keptIndex) = (s.kept, s.keptIndex); tasks = [:]
        basket = (s.contents ?? (s.basket ?? []).map(Cargo.body)).compactMap { $0.reopened(r) }
        acts = s.acts ?? []; stories = (s.stories ?? []).compactMap { x in
            var x = x; if x.kind != .harm && x.kind != .thing { guard let a = x.a.flatMap({ r.reborn[$0] }), let b = x.b.flatMap({ r.reborn[$0] }) else { return nil }; (x.a, x.b) = (a, b) }
            return x
        }
        // Bodies get new numbers on loading, places keep theirs.
        func carried(_ all: [String: Double]?) -> [String: Double] {
            var out: [String: Double] = [:]
            for (k, y) in all ?? [:] { guard k.hasPrefix("b") else { out[k] = y; continue }
                let p = k.dropFirst().split(separator: "."); guard p.count == 3, let id = BodyID(key: "\(p[0]).\(p[1])").flatMap({ r.reborn[$0] }) else { continue }
                out["b\(id.key).\(p[2])"] = y }
            return out
        }
        (prayed, unheard, quietSince, rang) = (carried(s.prayed), carried(s.unheard), s.quietSince, s.rang)
        prayers = (s.prayers ?? []).compactMap { x in
            guard let asker = r.reborn[x.asker] else { return nil }
            var x = x; x.asker = asker; x.with = x.with.compactMap { r.reborn[$0] }; x.about = x.about.flatMap { r.reborn[$0] }; return x
        }
        lift = nil; hung = []; falling = []
        for var drop in s.drops ?? [] {
            drop.load = drop.load.compactMap { x in x.cargo.reopened(r).map { Load(cargo: $0, offset: x.offset, scale: x.scale) } }
            for x in drop.load { if case let .body(id) = x.cargo { r.held.insert(id); r.people.order(id, .stay) } }
            falling.append(Flight(drop: drop, lift: Realm.Before.Lift()))
        }
        fall(r)
        for (id, t) in s.tasks { guard let n = r.reborn[id] else { continue }; var t = t; if let o = t.other { guard let m = r.reborn[o] else { continue }; t.other = m }; tasks[n] = t }
        for x in basket { switch x {
        case let .body(id): r.held.insert(id); r.people.hide(id, true); r.people.order(id, .stay)
        case let .part(part): (r.people as? CrowdWorld)?.movePart(part.id, to: part.place, held: true, hidden: true)
        default: break
        } }
        for id in r.souls.keys.sorted() { r.cure(id, "possessed"); r.cure(id, "carried") } }
}
