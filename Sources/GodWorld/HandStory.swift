import Foundation
import simd
import WorldSim

// What your hand leaves behind: what those it touched, and those who saw it, make of it; and how each deed ended.

extension HandDomain {
    /// The last things you did, for what comes of them later.
    struct Act: Codable { var deed: Int, power: String, at: SIMD2<Float>, time: Double }
    /// A deed whose end is still open.
    struct Story: Codable {
        enum Kind: String, Codable { case harm, love, friendship, fight, thing }
        var deed: Int, kind: Kind, power: String, time: Double, last: Double, at: SIMD2<Float>
        var village: Ref = 0, dead = 0, slain = 0, houses = 0, stood = -1
        var a: BodyID?, b: BodyID?, item: Ref = 0, name = "", other = "", mourner = ""
        /// Its first end has been told; what became of the place, or of the two, is still to come.
        var isTold = false
    }
    private struct Feeling { var amount: Double, mine: String, others: String, isRescue = false }

    private static let kindnesses: Set<StatusID> = ["blessed", "shielded", "hasty", "enlarged", "enchanted", "sparkling", "inspired", "festive", "inlove"]
    private static let cruelties: Set<StatusID> = ["cursed", "mad", "angry", "afraid", "asleep", "silenced", "slowed", "stunned", "confused", "frozen", "charged"]
    /// Who cannot kneel, run or shout just now.
    private static let busy: Set<StatusID> = ["burning", "stunned", "flung", "asleep", "frozen", "carried", "possessed", "ordered", "follower"]

    /// Strokes in a window or over the map: nobody down there sees a hand.
    private static func isPaper(_ power: String) -> Bool {
        let p = power.split(separator: ".").map(String.init)
        guard p.count > 1, p[0] != "tales", p[0] != "city" else { return true }
        return p[0] == "hand" && ["group", "thing", "tile", "world", "cloud", "copy", "keep", "favourite", "send", "gather", "possess"].contains(p[1])
    }

    // MARK: What it does to people

    /// After every stroke: whoever was changed by it, their families and whoever stood by remember it.
    func noticed(_ b: Realm.Before, _ s: Stroke, _ r: Realm) {
        help(b, s, r)
        guard !Self.isPaper(s.power) else { return }
        // A change made on somebody's page is felt, but nobody sees a hand coming.
        let isSeen = !s.power.hasPrefix("hand.be.")
        if !acts.contains(where: { $0.deed == b.deed }) {
            acts.append(Act(deed: b.deed, power: s.power, at: s.at, time: r.time)); if acts.count > 30 { acts.removeFirst() }
        }
        var rescued: [BodyID] = [], touched = 0
        for id in b.souls.keys.sorted() {
            guard let old = b.souls[id], let f = feeling(id, old, s, r), let p = r.place(id) else { continue }
            let isNew = r.witness(id, f.amount, f.mine, about: nil, at: p)
            let isAnimal = r.isKept(id); if f.isRescue, !isAnimal { rescued.append(id) }
            guard isNew || !r.has(id, tag: .person) else { continue }
            if isSeen, !isAnimal { react(id, f.amount, from: s.at, r) }
            touched += 1; if touched <= 12 { spread(f, id, p, isSeen, r) }
        }
        ground(b, r)
        if let id = rescued.first { thank(id, rescued.count, b.souls[id]!.health <= 0, r) }
        follow(s, b, r)
        guard isSeen, s.isFirst else { return }
        // Some have met your hand before.
        for x in r.around(s.at, 5, most: 24) { let awe = r.souls[x.id]?.awe ?? 0
            if awe <= -0.4 { order(.hide, x.id, from: s.at, r) } else if awe >= 0.6 { order(.kneel, x.id, from: s.at, r) }
        }
    }

    /// How much better or worse off somebody is than before the stroke, and how it would put that.
    private func feeling(_ id: BodyID, _ old: Realm.Before.Body, _ s: Stroke, _ r: Realm) -> Feeling? {
        guard let now = r.souls[id], r.isAlive(id), let body = r.people.being(id) else { return nil }
        let was = old.soul; guard r.has(id, tag: .person) || r.isKept(id) || Lore.find(.species, was.species)?.tags.contains(.person) == true else { return nil }
        if old.health <= 0 { return Feeling(amount: 0.9, mine: "I was dead, and a hand from the sky brought me back", others: "A hand from the sky brought % back from the dead", isRescue: true) }
        if was.species != now.species {
            return now.was == nil ? Feeling(amount: 0.6, mine: "A hand from the sky made me myself again", others: "A hand from the sky turned % back again")
                : Feeling(amount: -0.6, mine: "A hand from the sky made me into something else", others: "A hand from the sky turned % into something else")
        }
        func count(_ set: Set<StatusID>, in x: Soul, butNot y: Soul) -> Int { x.statuses.keys.reduce(0) { $0 + (set.contains($1) && y.statuses[$1] == nil ? 1 : 0) } }
        let health = Double(body.health - old.health), well = count(Self.ills, in: was, butNot: now), ill = count(Self.ills, in: now, butNot: was)
        let taken = (now.lost & ~was.lost) != 0, given = (was.lost & ~now.lost) != 0, things = now.items.count - was.items.count
        var x = 0.8 * health + 1.2 * Double(now.mood - was.mood)
        x += 0.2 * Double(min(2, count(Self.kindnesses, in: now, butNot: was)) - min(2, count(Self.cruelties, in: now, butNot: was)))
        if well > 0 { x += 0.3 }; if ill > 0 { x -= 0.3 }; if given { x += 0.5 }; if taken { x -= 0.5 }
        if things > 0 { x += 0.3 } else if things < 0 { x -= 0.2 }
        if now.money > was.money { x += 0.15 } else if now.money < was.money { x -= 0.15 }
        x += 0.4 * max(0, Double(now[.food] - was[.food]))
        guard abs(x) >= 0.06 else { return nil }; x = max(-1, min(1, x))
        if x > 0 {
            if given { return Feeling(amount: x, mine: "A hand from the sky gave me back what I had lost", others: "A hand from the sky made % whole again", isRescue: true) }
            if well > 0 || health > 0.03 { return Feeling(amount: x, mine: "A hand from the sky made me well", others: "A hand from the sky made % well", isRescue: well > 0 || (old.health < 0.35 && health > 0.1)) }
            if things > 0 || now.money > was.money { return Feeling(amount: x, mine: "A present fell from the sky, for me", others: "A present fell from the sky for %") }
            return Feeling(amount: x, mine: "Something kind came down from the sky", others: "Something from the sky was kind to %")
        }
        if taken || health < -0.03 { return Feeling(amount: x, mine: "A hand from the sky hurt me", others: "A hand from the sky hurt %") }
        if ["hand.lift", "hand.magnet", "hand.pack", "hand.unpack", "hand.flick"].contains(s.power) { return Feeling(amount: x, mine: "A hand from the sky picked me up", others: "A hand from the sky picked % up") }
        return Feeling(amount: x, mine: "Something cruel came down from the sky", others: "Something from the sky was cruel to %")
    }

    /// Those it belongs to, and how each would call it. Of the dead and the erased only what they knew is left, so the soul comes along.
    func kin(_ id: BodyID, _ s: Soul, _ r: Realm) -> [(id: BodyID, calls: String, role: String)] {
        let who = s.displayName; var out: [(id: BodyID, calls: String, role: String)] = []
        func add(_ k: BodyID?, _ calls: String, _ role: String) {
            guard let k, k != id, r.isAlive(k), r.has(k, tag: .person), !out.contains(where: { $0.id == k }) else { return }
            out.append((k, calls, role))
        }
        func title(_ k: BodyID?, _ she: String, _ he: String, _ any: String) -> String { switch k.flatMap({ r.souls[$0]?.sex }) { case .female?: she; case .male?: he; default: any } }
        add(s.mother, "my child \(who)", title(s.mother, "mother", "father", "parent")); add(s.father, "my child \(who)", title(s.father, "mother", "father", "parent"))
        add(s.lover, "my beloved \(who)", title(s.lover, "wife", "husband", "beloved"))
        for k in r.members[s[.family]] ?? [] where r.souls[k]?.mother == id || r.souls[k]?.father == id { add(k, s.sex == .female ? "my mother \(who)" : s.sex == .male ? "my father \(who)" : "my parent \(who)", title(k, "daughter", "son", "child")) }
        add(s.friend, "my friend \(who)", "friend")
        // What is done to an animal is done to whoever feeds it.
        if let o = s.owner { add(o, "my \(Words.species(s.species).lowercased())\(s.name.isEmpty ? "" : " " + s.name)", "owner") }
        else if let v = s.keeper { add(r.part(TownsDomain.self).drover(of: v, r), "one of our herd", "shepherd"); add(r.groups[v]?.leader, "one of our herd", "mayor") }
        return out
    }
    private static func whose(_ s: Soul) -> String { s.sex == .female ? "Her" : s.sex == .male ? "His" : "Its" }

    /// On to those who love or hate it, and to whoever stands by.
    private func spread(_ f: Feeling, _ id: BodyID, _ p: SIMD2<Float>, _ isSeen: Bool, _ r: Realm) {
        let s = r.souls[id]!, family = kin(id, s, r)
        for k in family {
            let x = max(-0.7, min(0.7, f.amount * 1.2)); guard abs(x) >= 0.06 else { continue }
            if r.witness(k.id, x, f.others.replacingOccurrences(of: "%", with: k.calls), about: id, at: p), isSeen { react(k.id, x, from: p, r) }
        }
        guard abs(f.amount) > 0.2, isSeen else { return }
        for x in r.around(p, 6, most: 12) where x.id != id && !family.contains(where: { $0.id == x.id }) && r.has(x.id, tag: .person) {
            let hates = r.regard(x.id, id) < -0.3, amount = f.amount * (hates ? -0.3 : 0.5)
            if r.witness(x.id, amount, f.others.replacingOccurrences(of: "%", with: s.displayName), about: id, at: p) { react(x.id, amount, from: p, r) }
        }
    }

    /// Rain on thirsty fields, a fire put out, a fire begun.
    private func ground(_ b: Realm.Before, _ r: Realm) {
        var wet: Int?, out: Int?, lit: Int?
        for (i, old) in b.tiles where r.land.owner[i] != 0 { let t = r.land[i]
            if old.cover == .field, old.water < 12, t.water >= old.water + 8 { wet = min(wet ?? i, i) }
            if old.fire > 0, t.fire == 0 { out = min(out ?? i, i) } else if old.fire == 0, t.fire > 0 { lit = min(lit ?? i, i) }
        }
        func tell(_ i: Int?, _ amount: Double, _ word: String) { guard let i else { return }; let p = r.land.middle(i)
            for x in r.around(p, 8, most: 12) where r.witness(x.id, amount, word, about: nil, at: p) { react(x.id, amount, from: p, r) }
        }
        tell(out, 0.4, "The sky put out the fire"); tell(lit, -0.3, "The sky set fire to our land")
        guard let wet, let v = r.groups[r.land.owner[wet]] else { return }; let isHungry = v.numbers["famine"] != nil
        tell(wet, isHungry ? 0.5 : 0.15, isHungry ? "It rained on our field when the store was empty" : "It rained on our field and nowhere else")
        if isHungry { once("You sent rain to \(v.name) when the store was empty.", 0x6FBF73, at: r.land.middle(wet), of: .group(v.id), r) }
    }

    private func once(_ text: String, _ colour: UInt32, at p: SIMD2<Float>?, of s: Subject? = nil, _ r: Realm) {
        guard !r.history.suffix(40).contains(where: { $0.deed == r.deed && $0.section == .god }) else { return }
        r.record(text, colour, at: p, in: .god, of: s)
    }
    /// Somebody who was already under the ground comes home.
    func welcome(_ id: BodyID, _ r: Realm) {
        guard let s = r.souls[id], let p = r.place(id) else { return }
        r.witness(id, 0.9, "I was dead, and a hand from the sky brought me back", about: nil, at: p)
        for k in kin(id, s, r) {
            r.witness(k.id, 0.6, "A hand from the sky brought \(k.calls) back from the dead", about: id, at: p)
            let body = r.part(BodyDomain.self); if body.more[k.id]?.graveOf == id { body.more[k.id]?.graveOf = nil; body.more[k.id]?.grave = nil; r.cure(k.id, "mourning") }
        }
        once("You brought \(s.displayName) back from the dead.", 0x6FBF73, at: p, of: .being(id), r)
    }
    /// Written down, and said aloud: you have long been busy with something else.
    func report(_ text: String, _ colour: UInt32, at p: SIMD2<Float>?, of s: Subject?, _ r: Realm) {
        r.record(text, colour, at: p, in: .god, of: s); if let h = r.history.last { r.part(TalesDomain.self).announce(h) }
    }
    private func thank(_ id: BodyID, _ n: Int, _ wasDead: Bool, _ r: Realm) {
        guard let s = r.souls[id] else { return }; let who = s.displayName, all = n == 1 ? who : "\(who) and \(Self.few(n - 1)) \(n == 2 ? "other" : "others")"
        let saw = n == 1 ? kin(id, s, r).first { r.far($0.id, id) < 12 } : nil
        once((wasDead ? "You brought \(all) back from the dead." : "You healed \(all).") + (saw.map { " \(Self.whose(s)) \($0.role) saw it." } ?? ""), 0x6FBF73, at: r.place(id), of: .being(id), r)
    }

    // MARK: What people do about it

    /// The same hand is a horror to one and holy to the next.
    private func react(_ id: BodyID, _ x: Double, from p: SIMD2<Float>, isBereaved: Bool = false, _ r: Realm) {
        guard let s = r.souls[id] else { return }
        if x <= -0.1 { order(s.traits.contains("brave") || (isBereaved && !s.traits.contains("coward")) ? .curse : .hide, id, from: p, r) }
        else if x >= 0.1, s.awe ?? 0 > 0.3 { order(.kneel, id, from: p, r) }
    }
    @discardableResult func order(_ kind: Task.Kind, _ id: BodyID, from p: SIMD2<Float>, to: SIMD2<Float>? = nil, _ r: Realm) -> Bool {
        guard let s = r.souls[id], r.isAlive(id), !s.isEgg, r.has(id, tag: .person), !r.driven.contains(id), !r.held.contains(id), tasks[id] == nil,
              let here = r.place(id), r.people.being(id)?.isIndoors == false, !s.statuses.keys.contains(where: Self.busy.contains) else { return false }
        // Nobody kneels in the middle of a fight; anybody may run.
        let layer = Lore.urge[s.urge]?.layer ?? .idle; guard layer.rawValue < (kind == .hide ? Urge.Layer.now : .pressing).rawValue else { return false }
        var t = Task(kind: kind, goal: to ?? here, until: r.time + (kind == .offer || kind == .pray ? 40 : kind == .hide ? 4 : 3)); t.deed = r.deed
        if kind == .hide { var away = here - p; if simd_length(away) < 0.1 { away = SIMD2(cos(Float(id.index)), sin(Float(id.index))) }; t.goal = here + simd_normalize(away) * 7 }
        if kind == .curse { r.afflict(id, "swearing", for: 3) }
        tell([id], t, r)
        // It knows very well why it did that, so the errand must not end in a shrug of its own accord.
        r.souls[id]?.statuses["ordered"] = t.until + 1
        if kind == .kneel { r.renew(id); r.changes.show(.rite, id, r) }
        return true
    }
    /// Those tasks that are about you and nobody else. Nil: not one of them.
    func answer(_ t: Task, _ id: BodyID, at p: SIMD2<Float>, _ r: Realm) -> Pursuit? {
        switch t.kind {
        case .kneel: r.people.order(id, .stay); let wish = prayer(of: id)?.wish; r.souls[id]?.task = wish.map { "Praying for \($0)" } ?? "Kneeling"; return .going
        case .pray:
            if simd_distance(p, t.goal) > 1, let q = r.people.footing(near: t.goal), simd_distance(SIMD2(q.x, q.y), p) > 0.7 { r.souls[id]?.task = "Going to pray"; r.people.order(id, .go(q, run: false)); return .going }
            // There, and down.
            var x = t; (x.kind, x.until) = (.kneel, r.time + 6); tasks[id] = x; r.souls[id]?.statuses["ordered"] = x.until + 1
            r.people.order(id, .stay); r.renew(id); r.changes.show(.rite, id, r); return .going
        case .curse: r.people.order(id, .stay); r.souls[id]?.task = "Shouting at the sky"; return .going
        case .hide: r.souls[id]?.task = "Hiding from the sky"
            if simd_distance(p, t.goal) > 0.8, let q = r.people.footing(near: t.goal), simd_distance(SIMD2(q.x, q.y), p) > 0.8 { r.people.order(id, .go(q, run: true)) } else { r.people.order(id, .stay) }
            return .going
        case .offer: r.souls[id]?.task = "Taking something to the fire, for the sky"
            if simd_distance(p, t.goal) > 1.5 { guard let q = r.people.footing(near: t.goal) else { return .failed }; if simd_distance(SIMD2(q.x, q.y), p) > 0.7 { r.people.order(id, .go(q, run: false)); return .going } }
            leave(at: p, id, r); return .done
        default: return nil
        }
    }
    /// A flower by the village fire, for whoever is up there.
    private func leave(at p: SIMD2<Float>, _ id: BodyID, _ r: Realm) {
        guard let i = r.land.index(p) else { return }; var spot: Int?
        for j in [i] + r.land.under(p, Brush(radius: 1)) where spot == nil { let t = r.land[j]; if !t.isBuilt, !t.soil.isSea, t.cover == .none, t.fire == 0, t.growth == .none || t.growth == .grass { spot = j } }
        if let spot { r.land.edit(spot) { $0.growth = .flower; $0.stage = 0; $0.strain = $0.biome } }
        r.changes.show(.gift, id, r); r.cheer(id, 0.05, "I left something at the fire, for whoever is up there.")
    }
    public func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { if let x = tasks[id], x.kind == .kneel, x.until > r.time { t.manner = .feeding } }

    /// Once a month for each: what you did pales, and some act on what is left.
    private func fade(_ r: Realm) {
        for id in r.rota[Int(r.steps % 30)] { guard let s = r.souls[id], let was = s.awe else { continue }
            let awe = was * 0.9885; r.souls[id]!.awe = abs(awe) < 0.02 && !s.memories.contains(where: \.isYours) ? nil : awe
            guard abs(awe) > 0.5, s.isGrown, r.isAlive(id), let p = r.place(id), r.dice.roll() < 0.03 else { continue }
            if awe < 0 { if !s.traits.contains("coward") { order(.curse, id, from: p, r) }; continue }
            let v = s[.village]; guard v != 0, let fire = r.structures.values.filter({ $0.group == v && $0.kind == "fire" && $0.health > 0 }).min(by: { $0.id < $1.id }) else { order(.kneel, id, from: p, r); continue }
            order(.offer, id, from: p, to: SIMD2(fire.middle.x, fire.low.y - 0.6), r)
        }
    }

    // MARK: What came of it

    /// The end of some deeds can only be waited for.
    private func follow(_ s: Stroke, _ b: Realm.Before, _ r: Realm) {
        guard !stories.contains(where: { $0.deed == b.deed }) else { return }
        func open(_ kind: Story.Kind, _ fill: (inout Story) -> Void) { var x = Story(deed: b.deed, kind: kind, power: s.power, time: r.time, last: r.time, at: s.at); fill(&x); stories.append(x) }
        let pairs: [String: (Story.Kind, Task.Kind)] = ["hand.love": (.love, .court), "hand.befriend": (.friendship, .befriend), "hand.fight": (.fight, .attack)]
        if let (kind, task) = pairs[s.power], case let .being(two)? = s.hit {
            var first = s.chosen.first { $0 != two }; if s.chosen.isEmpty, case let .being(x)? = s.from { first = x }
            guard let one = first, tasks[one]?.kind == task, tasks[one]?.other == two, let x = r.souls[one], let y = r.souls[two], kind != .love || x.lover != two else { return }
            open(kind) { ($0.a, $0.b, $0.name, $0.other) = (one, two, x.displayName, y.displayName) }
        } else if ["gifts.drop", "gifts.legend", "hand.items"].contains(s.power), let item = b.made.first(where: { if case .ground? = r.items[$0]?.holder { true } else { false } }) {
            open(.thing) { $0.item = item; $0.name = r.items[item]!.name }
        }
    }
    /// The story of a deed that did harm, begun with the first who suffers by it.
    private func harmed(_ deed: Int, at p: SIMD2<Float>?, _ r: Realm, _ change: (inout Story) -> Void) {
        var i = stories.firstIndex { $0.deed == deed && $0.kind == .harm }
        if i == nil { guard let a = acts.last(where: { $0.deed == deed }) else { return }; stories.append(Story(deed: deed, kind: .harm, power: a.power, time: r.time, last: r.time, at: p ?? a.at)); i = stories.count - 1 }
        guard let i else { return }; stories[i].last = r.time
        if stories[i].village == 0, let v = p.map({ r.owner(at: $0) }), r.groups[v]?.kind == .village { stories[i].village = v }
        change(&stories[i])
    }

    func story(_ r: Realm) {
        for t in r.tidings { if let deed = t.deed { r.inYourName(deed) { hear(t, deed, r) }; blame(t, deed, r) }
            // Two you brought together have a child.
            if t.event == .born, let id = t.who, let s = r.souls[id], let m = s.mother, let f = s.father, let i = stories.firstIndex(where: { $0.kind == .love && $0.isTold && ($0.a == m && $0.b == f || $0.a == f && $0.b == m) }) {
                let x = stories.remove(at: i); r.inYourName(x.deed) { report("\(x.name) and \(x.other) have a child. You introduced them.", 0xE889B5, at: r.place(id), of: .being(id), r) }
            }
        }
        if r.steps % 150 < 30 { fade(r) }
        guard r.steps % 30 == 0, !stories.isEmpty else { return }
        var k = 0; while k < stories.count { var x = stories[k]; let isOpen = r.inYourName(x.deed) { ending(&x, r) }; if isOpen { stories[k] = x; k += 1 } else { stories.remove(at: k) } }
    }

    /// What your deeds brought about after your hand was gone.
    private func hear(_ t: Tiding, _ deed: Int, _ r: Realm) {
        func near(_ p: SIMD2<Float>, _ far: Float, _ amount: Double, _ word: String) {
            for x in r.around(p, far, most: 12) where r.witness(x.id, amount, word, about: nil, at: p) { react(x.id, amount, from: p, r) }
        }
        switch t.event {
        case .died: guard let id = t.who, let s = r.souls[id], let p = t.at ?? r.place(id) else { return }
            guard r.has(id, tag: .person) else {
                for k in kin(id, s, r) where s.owner != nil || s.keeper != nil { if r.witness(k.id, s.owner == nil ? -0.3 : -0.6, "The hand from the sky took \(k.calls)", about: id, at: p) { react(k.id, -0.6, from: p, isBereaved: true, r) } }
                guard r.has(id, tag: .monster) else { return }
                near(p, 8, 0.3, "The sky struck down \(Self.a(s.species))"); harmed(deed, at: p, r) { $0.slain += 1; if $0.slain == 1 { $0.name = Self.a(s.species) } }; return
            }
            let family = kin(id, s, r)
            for k in family where r.witness(k.id, -0.7, "The hand from the sky took \(k.calls)", about: id, at: p) { react(k.id, -0.7, from: p, isBereaved: true, r) }
            var saw = false
            for x in r.around(p, 6, most: 12) where x.id != id && !family.contains(where: { $0.id == x.id }) && r.has(x.id, tag: .person) { saw = true
                if r.regard(x.id, id) < -0.3 { r.witness(x.id, 0.2, "The sky took \(s.displayName). About time", about: id, at: p) }
                else if r.witness(x.id, -0.35, "I saw the sky kill somebody", about: nil, at: p) { react(x.id, -0.35, from: p, r) }
            }
            let mourner = family.first.map { "\(Self.whose(s)) \($0.role) knows it was you." } ?? (saw ? "" : "Nobody saw it.")
            harmed(deed, at: p, r) { $0.dead += 1; if $0.dead == 1 { ($0.name, $0.mourner) = (s.displayName, mourner) } }
        case .ruined: guard case .structure? = t.subject, let p = t.at else { return }
            near(p, 8, -0.4, "The sky broke our houses"); harmed(deed, at: p, r) { $0.houses += 1 }
        case .blast: guard let p = t.at else { return }; near(p, max(6, min(14, t.radius * 2)), -0.5, "The sky blew up over my head")
        // The ruin part tells how its own disasters end; what became of the place is told here.
        case .disaster: guard let p = t.at else { return }; near(p, 14, -0.4, "The sky turned on us"); harmed(deed, at: p, r) { $0.isTold = true }
        case .gave: guard let id = t.who, acts.last(where: { $0.deed == deed })?.power == "ruin.sleigh" else { return }
            if r.witness(id, 0.5, "A present fell out of the sky, for me", about: nil, at: t.at) { react(id, 0.5, from: t.at ?? .zero, r) }
        default: break
        }
    }

    /// True while there is more to come.
    private func ending(_ x: inout Story, _ r: Realm) -> Bool {
        func say(_ text: String, _ colour: UInt32 = 0xF4E8D0, at p: SIMD2<Float>? = nil, of s: Subject? = nil) { report(text, colour, at: p ?? x.at, of: s, r) }
        switch x.kind {
        case .love: guard !x.isTold else { return r.time - x.time < 10 * Realm.year && r.souls[x.a!]?.lover == x.b }
            guard let a = x.a, let b = x.b, let s = r.souls[a], r.isAlive(a), r.isAlive(b) else { return false }
            if s.lover == b { x.isTold = true; say("You put in a word, and \(x.name) and \(x.other) fell in love.", 0xE889B5, at: r.place(a), of: .being(a)); return true }
            if r.time - x.time > Realm.year { say("You tried to bring \(x.name) and \(x.other) together. Nothing came of it.", at: r.place(a), of: .being(a)); return false }
            return true
        case .friendship: guard let a = x.a, let b = x.b, r.isAlive(a), r.isAlive(b) else { return false }
            if r.souls[a]?.friend == b || r.regard(a, b) > 0.25 { say("\(x.name) and \(x.other) are friends now. You lent them the ladder.", 0x6FBF73, at: r.place(a), of: .being(a)); return false }
            if r.time - x.time > Realm.year { say("You tried to make friends of \(x.name) and \(x.other). Nothing came of it.", at: r.place(a), of: .being(a)); return false }
            return true
        case .fight: guard let a = x.a, let b = x.b else { return false }; let one = r.isAlive(a), two = r.isAlive(b)
            if one != two { let (w, l, loser) = one ? (x.name, x.other, b) : (x.other, x.name, a); guard r.lastBlow[loser]?.by == (one ? a : b) else { return false }
                say("You set \(x.name) on \(x.other). \(w) is alive, and \(l) is not.", 0xD1493F, at: r.place(one ? a : b), of: .being(one ? a : b)); return false }
            guard one, r.time - x.time > 5, tasks[a]?.kind != .attack || r.time - x.time > 90 else { return one }
            say("You set \(x.name) on \(x.other). Both walked away from it.", at: r.place(a), of: .being(a)); return false
        case .thing: guard let i = r.items[x.item] else { return false }
            if case let .being(id) = i.holder { if let s = r.souls[id] { say("\(s.displayName) found \(i.name). You had left it lying there.", 0xF3CF55, at: r.place(id), of: .item(x.item)) }; return false }
            if r.time - x.time > 10 * Realm.year { say("Nobody ever picked up \(i.name). It still lies where you left it.", of: .item(x.item)); return false }
            return true
        case .harm: return harm(&x, r)
        }
    }
    private func harm(_ x: inout Story, _ r: Realm) -> Bool {
        func standing() -> [Structure] { r.structures.values.filter { $0.group == x.village && $0.health > 0 && $0.done >= 1 } }
        let place = x.village == 0 ? nil : r.groups[x.village]?.name, what = Self.called(x.power)
        if !x.isTold {
            let isHand = x.power == "hand.kill" || x.power == "hand.be.kill"
            // Wait until the dust has settled, but not for a nest that never stops.
            guard r.time - x.last > (isHand ? 3 : 20) || r.time - x.time > Realm.year else { return true }
            guard x.dead + x.slain + x.houses > 0 else { return false }
            x.isTold = true; x.stood = standing().count
            let folk = x.dead == 1 ? x.name : "\(Self.few(x.dead)) people", at = place.map { " in \($0)" } ?? ""; var text: String
            if x.dead + x.houses == 0 { text = x.slain == 1 ? "You struck down \(x.name)." : "You struck down \(Self.few(x.slain)) monsters." }
            else if isHand, x.dead > 0 { text = "You switched off \(folk)\(x.dead == 1 ? "" : at)." + (x.dead == 1 && !x.mourner.isEmpty ? " " + x.mourner : "") }
            else {
                text = what.map { "Your \($0) hit \(place ?? "the wild")." } ?? "Your hand came down on \(place ?? "the wild")."
                let houses = x.houses == 1 ? "a house fell" : "\(Self.few(x.houses)) houses fell"; var facts: [String] = []
                if x.dead > 0 { facts.append("\(folk) died") }; if x.houses > 0 { facts.append(houses) }
                text += " " + facts.joined(separator: " and ").capitalizedFirst + "." + (x.dead == 1 && !x.mourner.isEmpty ? " " + x.mourner : "")
            }
            report(text, x.dead > 0 ? 0xD1493F : 0xE88A3A, at: x.at, of: nil, r)
            return x.village != 0 && x.dead + x.houses > 0
        }
        if x.stood < 0 { guard r.time - x.last > 20 else { return true }; x.stood = standing().count }
        // Two years on: what is left of it.
        guard r.time - x.time > 2 * Realm.year else { return true }
        guard x.village != 0, x.dead + x.houses > 0, let v = r.groups[x.village] else { return false }
        let deed = what.map { "your \($0)" } ?? "what your hand did"; var text: String
        if v.ended != nil { text = "Nobody lives in \(v.name) any more. It never got over \(deed)." }
        else {
            let now = standing(), stone = now.contains { s in s.kind == "house" && s.tier >= Blueprint.all["house"]!.stoneFrom }
            if x.houses > 0 { text = now.count > x.stood ? "\(v.name) has built again after \(deed)\(stone ? ", and in stone" : "")." : "\(v.name) still has gaps where houses stood before \(deed)." }
            else { text = "\(v.name) has buried its dead after \(deed)." }
            let folk = (r.members[x.village] ?? []).filter { r.isAlive($0) && r.has($0, tag: .person) }, awe = folk.reduce(0) { $0 + (r.souls[$1]?.awe ?? 0) } / Double(max(1, folk.count))
            text += awe < -0.3 ? " People look up before they leave the house." : awe > 0.3 ? " They still think the world of you." : " They talk about other things now."
        }
        report(text, 0xF4E8D0, at: v.middle, of: .group(v.id), r); return false
    }

    /// You took it back: whoever was on its knees about it gets up, and there is nothing left to tell.
    func forget(deed: Int, _ r: Realm) {
        acts.removeAll { $0.deed == deed }; stories.removeAll { $0.deed == deed }; unanswer(deed)
        for id in tasks.keys.sorted() where tasks[id]?.deed == deed { tasks[id] = nil; r.cure(id, "ordered"); r.people.order(id, nil); r.renew(id) }
    }

    func remap(_ old: BodyID, _ new: BodyID) { for i in stories.indices { if stories[i].a == old { stories[i].a = new }; if stories[i].b == old { stories[i].b = new } }
        for i in prayers.indices { if prayers[i].asker == old { prayers[i].asker = new }; if prayers[i].about == old { prayers[i].about = new }; for k in prayers[i].with.indices where prayers[i].with[k] == old { prayers[i].with[k] = new } } }

    // MARK: Off and out

    /// Dead for good, unless something keeps them from it.
    func switchOff(_ ids: [BodyID], _ r: Realm) -> String? {
        guard !ids.isEmpty else { return nil }
        for id in ids { r.harm(id, r.stats(id)[.health] * 2, .hand) }
        let n = ids.reduce(0) { $0 + (r.isAlive($1) ? 0 : 1) }
        return n == 0 ? ids.count == 1 ? "Nothing happens. Something protects \(name(ids[0], r))." : "Nothing happens. Something protects them." : n == 1 && ids.count == 1 ? "Switched off." : n < ids.count ? "\(n) switched off. Something protects the rest." : "\(n) switched off."
    }
    /// Gone as if they had never been. Nobody can say who is missing, but something is.
    func rubOut(_ ids: [BodyID], _ r: Realm) {
        var left: [BodyID] = [], first = "", n = 0
        for id in ids { guard let s = r.souls[id] else { continue }
            let family = r.isAlive(id) ? kin(id, s, r).map(\.id) : []
            if r.isAlive(id), r.has(id, tag: .person) { n += 1; if n == 1 { first = s.displayName } }
            r.erase(id)
            for k in family { r.heed(.being(k)); if r.souls[k]?.lover == id { r.souls[k]!.lover = nil }; if r.souls[k]?.friend == id { r.souls[k]!.friend = nil }; if !left.contains(k) { left.append(k) } }
        }
        for k in left where r.souls[k] != nil {
            r.cheer(k, -0.3, "There is a place at the table, and I cannot say for whom."); r.afflict(k, "mourning", for: 30)
            r.witness(k, -0.35, "Somebody was here, and then was not", about: nil, at: r.place(k))
        }
        guard n > 0 else { return }
        r.record("You rubbed out \(first)\(n == 1 ? "" : " and \(Self.few(n - 1)) \(n == 2 ? "other" : "others")")." + (left.contains { r.souls[$0] != nil } ? " At home they lay one plate too many, and nobody knows why." : ""), 0xD1493F, in: .god)
    }

    // MARK: Words
    /// What somebody makes of the hand in the sky.
    static func thinks(_ x: Double) -> String {
        switch x { case ..<(-0.6): "Runs when the sky moves"; case ..<(-0.15): "Does not trust the sky"; case ..<0.15: "Is not sure what it saw up there"; case ..<0.6: "Thinks somebody up there means well"; default: "Prays to you, and means it" }
    }
    static func few(_ n: Int) -> String { let a = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]; return a.indices.contains(n) ? a[n] : "\(n)" }
    static func a(_ species: String) -> String { let n = Words.species(species).lowercased(); return ("aeiou".contains(n.first ?? "x") ? "an " : "a ") + n }
    /// What a place was hit by; nil if it was your bare hand.
    private static func called(_ power: String) -> String? {
        guard power.hasPrefix("ruin.") else { return power == "sky.lightning" || power == "sky.great" ? "lightning" : nil }
        switch power { case "ruin.button", "ruin.bigbutton", "ruin.thumper", "ruin.popper", "ruin.hermit", "ruin.eraser", "ruin.parcel", "ruin.clock", "ruin.bath": return "bomb"; case "ruin.squeaker": return "mine"; case "ruin.shower": return "solder rain"; case "ruin.rockets": return "fireworks"
        case "ruin.fate": return "disaster"; case "ruin.dragon": return "dragon"; case "ruin.wake": return "walking trees"; case "ruin.sleigh": return "sleigh"; default: return Realm.powers.first { $0.id == power }?.name.lowercased().replacingOccurrences(of: "the ", with: "") }
    }
}
