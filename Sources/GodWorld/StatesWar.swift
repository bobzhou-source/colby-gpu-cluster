import Foundation
import simd
import VoxelEngine
import WorldSim

// Why villages stay, why kingdoms quarrel, and what happens when they do.
extension StatesDomain {
    // MARK: Loyalty
    /// Everything that keeps a village with its king or drives it off. Below zero it looks for the door.
    public func loyalty(_ v: Ref, _ r: Realm) -> [Reason] { guard let x = r.groups[v], lives(x.parent, r), let k = r.groups[x.parent] else { return [] }; var out: [Reason] = []; func add(_ t: String, _ w: Float) { if abs(w) >= 0.5 { out.append((t, w.rounded())) } }
        func fades(_ key: String, _ g: Ref, _ from: Float, _ years: Double) -> Float { guard let t = r.groups[g]?.numbers[key] else { return 0 }; return from * Float(max(0, 1 - (r.years - t) / years)) }
        let king = ruler(k.id, r), minder = regent(of: k.id, r), lead = ruler(v, r), vs = villages(of: k.id, r), ks = (minder ?? king).map { r.stats($0) }, s = king.flatMap { r.souls[$0] }, l = lead.flatMap { r.souls[$0] }
        add("It is the capital", k.seat == v ? 100 : 0)
        if k.seat != v { add(r.age.title, r.age == .overclock ? -7 : r.age == .blackout ? -5 : r.age == .morning ? 4 : 0) }
        if let ks { add(minder == nil ? "The king is good at this" : "The regent is good at this", min(20, (ks[.diplomacy] + ks[.stewardship]) * 1.2)) } else { add("There is no king", -10) }
        if let lead, k.seat != v { let t = r.stats(lead); add("Our leader could do it better", max(-25, -(t[.diplomacy] + t[.stewardship] + t[.warfare]) * 1.1)) }
        add("The paint is still wet here", max(0, 25 - Float(r.years - x.founded) * 1.7)); add("The kingdom is young", max(0, 14 - Float(r.years - k.founded) * 1.7)); add("We remember being taken", -38 * soreness(v, r)); add("We only just joined", fades("joined", v, 20, 10))
        if let own = king.map({ r.regard($0, lead ?? $0) }), lead != nil { add(own > 0 ? "The king likes our leader" : "The king cannot stand our leader", own * 8) }; if let lead, let king { let f = r.regard(lead, king); add(f > 0 ? "Our leader likes the king" : "Our leader cannot stand the king", f * 10) }
        if k.seat != v { let d = simd_distance(x.middle, r.groups[k.seat]?.middle ?? x.middle); add("The capital is far away", -min(26, max(0, d - 18) * 0.35)); if isNear(v, k.seat, r) { add("The capital is next door", 10) }; let isJoined = joined(v, r); add(isJoined ? "We can walk to the capital on our own land" : "Strangers live between us and the capital", isJoined ? 6 : -14); if coast(v, r) != coast(k.seat, r) { add("There is a sea in between", -9) }
            add("More people than in the capital", max(-10, min(10, Float((r.members[k.seat]?.count ?? 0) - (r.members[v]?.count ?? 0)) * 0.2))); add("More land than the capital", max(-5, min(5, Float((area[k.seat] ?? 0) - (area[v] ?? 0)) * 0.03)))
            for (o, good, bad, same, other) in [(GroupKind.culture, Float(9), Float(-10), "We fold it the same way as the king", "The king folds it wrong"), (.language, 5, -6, "We understand the king", "Nobody understands the king"), (.religion, 9, -14, "The king hears the same hum", "The king hears a different hum")] { let a = official(o, of: v, r), b = official(o, of: k.id, r); if a != 0 || b != 0 { add(a == b ? same : other, a == b ? good : bad) } }
            if let s, let l { if s.species != l.species { add("The king is \(lore("species." + s.species)?.name.lowercased() ?? s.species)", -12 + Float(way(.foreign, v, r))) } else if s[.make] != 0, l[.make] != 0 { add(s[.make] == l[.make] ? "The king is our sort" : "The king is not quite our sort", s[.make] == l[.make] ? 4 : -4) }; if s[.clan] != 0, s[.clan] == l[.clan] { add("The king is family", 9) } else { add("The king is no relation", -9) } }
            let over = vs.count - villageLimit(k.id, r); add("The king has more villages than he can count", over > 0 ? -13 * Float(over) : 0)
            // The brake on empires: with nobody left outside, the quarrels are about each other.
            let every = all(.village).count; if every >= 4, vs.count * 10 >= every * 7 { add("Nobody left to be afraid of", -min(80, 6 + Float(r.years - (k.numbers["alone"] ?? r.years)) * 2.5)) }
            add("The village next door got away with it", fades("shaken", k.id, -10, 6)) }
        if let s { add(minder == nil ? "The king is a child" : "The king is a child, with somebody to hold his hand", s.isGrown ? 0 : minder == nil ? -18 : -8); let w = Customs.ways; for t in ways(v, r).sorted() { guard let e = w["culture." + t] else { continue }; if let q = e[.queen], s.sex == .female { add("The king is a woman", Float(q)) }; if let q = e[.king], s.sex == .male { add("The king is a man", Float(q)) } }
            let reign = Float(r.years - num(k.id, "crowned", r)); add("We are used to this king", min(12, max(0, reign - 4) * 0.7)); if reign < 2 { add("Who is this new king?", -7) } }
        let table = standings(r), rank = table.rank.firstIndex(of: k.id); add("Our kingdom is the strongest", rank == 0 && all(.kingdom).count > 1 ? 15 : 0); add("Our kingdom is almost the strongest", rank == 1 && all(.kingdom).count > 2 ? 8 : 0)
        let mine = table.strength[k.id] ?? 0; if all(.kingdom).contains(where: { (table.strength[$0] ?? 0) > mine && table.villages[$0]?.contains(where: { isNear(v, $0, r) }) == true }) { add("The neighbours are bigger", 13) }
        let war = wars(of: k.id, r).map { r.years - r.groups[$0]!.founded }.max() ?? 0; add("This war has gone on long enough", -min(20, Float(max(0, war - 3)) * 2)); add("Taxes", Float(0.5 - tax(k.id, r)) * 24); add("Tribute", Float(0.5 - tribute(k.id, r)) * 16)
        // What the crown did for us, and what it did not.
        if k.seat != v { let isStarving = x.numbers["famine"] != nil; add("We starve and he still collects", isStarving && tax(k.id, r) > 0.4 ? -16 : 0); add("The king sent help when we needed it", fades("helped", v, 18, 12)); add("We asked for help and nobody came", fades("unheard", v, -18, 10)) }
        if let crowned = k.numbers["crowned"] { if let t = k.numbers["lostface"], t >= crowned { add("The king lost the war", fades("lostface", k.id, -16, 8)) }; if let t = k.numbers["won"], t >= crowned { add("The king won the war", fades("won", k.id, 10, 8)) }; if let t = k.numbers["horror"], t >= crowned { add("The king called the sky down on people in their beds", fades("horror", k.id, -18, 8)) }; if let t = k.numbers["tainted"], t >= crowned { add("Everybody knows who cooked that soup", fades("tainted", k.id, -24, 15)) } }
        if owes(k.id, r) { add("We are still paying for the war", -6) }
        if let reason = civicLoyalty(v, r) { add(reason.text, reason.weight) }
        let mood = (r.members[v] ?? []).prefix(40).compactMap { r.souls[$0]?.mood }; if !mood.isEmpty { let m = mood.reduce(0, +) / Float(mood.count); add(m > 0 ? "People here are content" : "People here are miserable", m * 12) }
        for t in k.traits.sorted() { if let w = Customs.ways["kingdom." + t]?[.loyalty] { add(lore("kingdom." + t)?.name ?? t, Float(w)) } }; for t in ways(v, r).sorted() { if let w = Customs.ways["culture." + t]?[.loyalty] { add(lore("culture." + t)?.name ?? t, Float(w)) } }; if let l, let c = r.groups[l[.clan]] { for t in c.traits.sorted() { if let w = Customs.ways["clan." + t]?[.loyalty] { add("\(c.name): \(lore("clan." + t)?.name ?? t)", Float(w)) } } }
        if let ks, abs(ks[.loyalty]) > 0 { add("The king's manner", ks[.loyalty]) }; if let lead { add("Our leader's manner", r.stats(lead)[.loyalty]) }; if num(v, "letters", r) > r.years { add("Letters from a friend", -40) }
        return out.sorted { abs($0.weight) > abs($1.weight) } }
    /// Over the kingdom's own land from village to village, to the capital.
    private func joined(_ v: Ref, _ r: Realm) -> Bool { let k = r.groups[v]!.parent, seat = r.groups[k]?.seat ?? 0; var open = Set(villages(of: k, r)), at = [v]; open.remove(v); while let x = at.popLast() { if x == seat { return true }; for y in open.sorted() where isNear(x, y, r) { open.remove(y); at.append(y) } }; return false }


    // MARK: Opinions
    /// What `of` thinks of `about`. Not the same the other way round.
    public func opinion(of a: Ref, about b: Ref, _ r: Realm) -> [Reason] { opinion(of: a, about: b, r, standings(r)) }
    func opinion(of a: Ref, about b: Ref, _ r: Realm, _ table: Standings) -> [Reason] { guard a != b, let x = r.groups[a], let y = r.groups[b] else { return [] }; var out: [Reason] = []; func add(_ t: String, _ w: Float) { if abs(w) >= 0.5 { out.append((t, w.rounded())) } }
        add(r.age.title, r.age == .overclock ? -9 : r.age == .morning ? 5 : 0)
        let king = ruler(b, r), own = ruler(a, r), s = king.flatMap { r.souls[$0] }, me = own.flatMap { r.souls[$0] }, mine = table.villages[a] ?? [], theirs = table.villages[b] ?? []
        let near = mine.contains { v in theirs.contains { isNear(v, $0, r) } }, p = Float(table.strength[a] ?? 0), q = Float(table.strength[b] ?? 0)
        if let king { let t = r.stats(king); add("Their king has a way with words", min(20, t[.diplomacy] * 1.2)); add(t[.charm] < 0 ? "Their king's manner" : "Their king is charming", max(-20, min(20, t[.charm] * 2))); add("Their king is a child", s!.isGrown ? 0 : -14); if let own { let f = r.regard(own, king); add(f > 0 ? "Our king likes theirs" : "Our king cannot stand theirs", f * 12) } }
        if r.isAtWar(a, b) { add("We are at war", -200) } else { let now = Set(wars(of: a, r).flatMap { enemies(of: a, in: $0, r) }), foes = wars(of: b, r).flatMap { enemies(of: b, in: $0, r) }.filter { now.contains($0) }.count; add("We have an enemy in common", Float(min(3, foes)) * 22); add("Peace has lasted a while", min(12, Float(r.years - max(num(a, "calm.\(b)", r), x.founded, y.founded)) * 0.6)) }
        add("Trade between our villages", Float(num(a, "trade.\(b)", r)))
        if let t = truces[pair(a, b)], t > r.years { add("The ink on the peace is still wet", Float(min(60, (t - r.years) * 9))) }; if x.parent != 0, x.parent == y.parent { add("We sit at the same table", 25) }
        if table.rank.count > 2, table.rank.first == b { add("They are the strongest of all", -18) }; add(near ? "They live right behind the fence" : "They live far away", near ? -14 : 9); if !near, let v = r.groups[a]?.seat, let u = r.groups[b]?.seat, coast(v, r) != coast(u, r) { add("There is a sea between us", 14) }
        if near { let l = mine.reduce(0) { $0 + (area[$1] ?? 0) }, m = theirs.reduce(0) { $0 + (area[$1] ?? 0) }; add("They have more land than we do", -min(12, Float(max(0, m - l)) * 0.04)); add("They are stronger than we are", -min(14, max(0, q - p) * 0.15)); if num(x.seat, "homeless", r) > 0 { add("We are running out of room", -12) }
            // An empty bowl looks over the fence.
            if mine.contains(where: { r.groups[$0]?.numbers["famine"] != nil }) { let towns = r.part(TownsDomain.self); if theirs.reduce(0, { $0 + towns.food($1, r) }) >= 3 * max(1, theirs.reduce(0) { $0 + (r.members[$1]?.count ?? 0) }) { add(Self.envy, -18) } } }
        if let t = x.numbers["aid.\(b)"] { add("They sent help when we needed it", 20 * Float(max(0, 1 - (r.years - t) / 15))) }
        if x.numbers["owes.\(b)"] ?? 0 > r.years { add("We pay them every year, and they count it", -9) }; if y.numbers["owes.\(a)"] ?? 0 > r.years { add("They pay us on time", 6) }
        for (k, good, bad, same, other) in [(GroupKind.culture, Float(12), Float(-8), "They do things as we do", "They do things oddly"), (.language, 6, -5, "They speak our language", "They speak gravel"), (.religion, 14, -12, "They hear the same hum", "They hear the wrong hum")] { let c = official(k, of: a, r), d = official(k, of: b, r); if c != 0, d != 0 { add(c == d ? same : other, c == d ? good : bad) } }
        if let s, let me { add(s.species == me.species ? "They look like us" : "They look nothing like us", s.species == me.species ? 7 : -8 + Float(way(.strangers, a, r))); if s.species == me.species, s[.make] != 0, me[.make] != 0 { add(s[.make] == me[.make] ? "The same sort" : "Not quite the same sort", s[.make] == me[.make] ? 3 : -3) }; if s[.clan] != 0, s[.clan] == me[.clan] { add("The kings are cousins", 16) } }
        let c = official(.culture, of: a, r), d = official(.culture, of: b, r); if c != 0, c != d, let s, let me, s.species == me.species { add("Our Way of Folding", Float(way(.kin, a, r))) }
        for t in ways(b, r).sorted() { if let w = Customs.ways["culture." + t]?[.opinion] { add("Theirs: " + (lore("culture." + t)?.name ?? t), Float(w)) } }; if let s, let cl = r.groups[s[.clan]] { for t in cl.traits.sorted() { if let w = Customs.ways["clan." + t]?[.opinion] { add("\(cl.name): " + (lore("clan." + t)?.name ?? t), Float(w)) } } }
        let shared = Float(ways(a, r).intersection(ways(b, r)).count); add("Habits in common", min(9, shared * 1.5)); let age = Float(r.years - y.founded); add(age > 60 ? "They have always been there" : "Upstarts", age > 60 ? 4 : age < 4 ? -4 : 0)
        for (key, year) in x.numbers.filter({ $0.key.hasPrefix("grudge.") && $0.key.hasSuffix(".\(b)") }).sorted(by: { $0.key < $1.key }) { let what = String(key.dropFirst(7).dropLast("\(b)".count + 1)); add("They \(what)", sting(what) * Float(max(0, 1 - (r.years - year) / 20))) }
        if let u = y.numbers["shame"] { add("They were caught scheming", -18 * Float(max(0, 1 - (r.years - u) / 8))) }; if let t = king.flatMap({ r.souls[$0] }), t.statuses["dialtone"] != nil { add("Their king answers a voice nobody hears", -14) }; if num(a, "tea", r) > r.years { add("Tea, inexplicably", 40) }
        return out.sorted { abs($0.weight) > abs($1.weight) } }
    func feeling(_ a: Ref, _ b: Ref, _ r: Realm, _ table: Standings? = nil) -> Float {
        if let reasons = r.groups[a]?.regard[b] { return reasons.values.reduce(0, +) }
        let reasons = opinion(of: a, about: b, r, table ?? standings(r))
        if r.before == nil { if r.groups[a] != nil { r.groups[a]!.regard[b] = Dictionary(reasons.map { ($0.text, $0.weight) }, uniquingKeysWith: +) } }
        return reasons.reduce(0) { $0 + $1.weight }
    }

    // MARK: War
    func enemies(of k: Ref, in w: Ref, _ r: Realm) -> [Ref] { guard let s = r.groups[w]?.sides, let i = s.firstIndex(where: { $0.contains(k) }) else { return [] }; return s[1 - i] }
    func allEnemies(_ k: Ref, _ r: Realm) -> [Ref] { r.wars.isEmpty ? [] : all(.kingdom).filter { r.isAtWar(k, $0) } }
    /// One kingdom goes for another, and both call their friends. The war keeps the reasons as they were that day.
    @discardableResult func attack(_ a: Ref, on b: Ref, _ kind: String, _ r: Realm) -> Ref? { guard a != b, lives(a, r), lives(b, r), !r.isAtWar(a, b) else { return nil }; if r.groups[a]!.parent != 0, r.groups[a]!.parent == r.groups[b]!.parent { leave(a, r) }
        // Rebels already up against this king: the same quarrel.
        if kind == "rebellion", let w = all(.war).first(where: { r.groups[$0]!.text == "rebellion" && r.groups[$0]!.sides[1].contains(b) }) { r.groups[w]!.sides[0].append(a); refreshWars(r); r.record("\(title(a, r)) joins the rebels.", 0xE88A3A, at: middle(a, r), in: .wars, of: .group(w)); return w }
        func friends(_ k: Ref) -> [Ref] { let t = r.groups[k]!.parent; return [k] + (t == 0 ? [] : kingdoms(of: t, r).filter { $0 != k && $0 != a && $0 != b }) }; let x = kind == "spite" ? [a] : friends(a), y = kind == "spite" ? all(.kingdom).filter { $0 != a } : friends(b).filter { !x.contains($0) }, why = opinion(of: a, about: b, r)
        let w = r.found(.war, Wording.war(kind, title(a, r), title(b, r), &r.dice)) { $0.text = kind; $0.sides = [x, y]; $0.numbers = ["dead0": 0, "dead1": 0]; $0.regard = [b: Dictionary(why.map { ($0.text, $0.weight) }) { $0 + $1 }]; $0.founder = self.called(self.ruler(a, r), r); $0.middle = self.middle(b, r) }; isListed = false; list(r); refreshWars(r)
        r.tell(Tiding(.warBegan, ruler(b, r), by: ruler(a, r), at: middle(b, r), word: kind, subject: .group(w))); spread(.warBegan, to: x, by: true, r); spread(.warBegan, to: y, by: false, r)
        let because = (quarrel(a, b, why, r).text ?? why.first { $0.weight < 0 && $0.text != "We are at war" }?.text).map { ": \"\($0)\"" } ?? ""; r.record("\(title(a, r)) marches on \(title(b, r))\(kind == "rebellion" ? ", its own king" : because).", 0xD1493F, at: middle(b, r), in: .wars, of: .group(w)); return w }
    /// Who is at war with whom follows from the wars that are on.
    func refreshWars(_ r: Realm) { var on: Set<SIMD2<Ref>> = []; for w in all(.war) where lives(w, r) { let s = r.groups[w]!.sides; for a in s[0] where lives(a, r) { for b in s[1] where lives(b, r) { on.insert(pair(a, b)) } } }
        var leaving = Set<Ref>()
        for p in r.wars.symmetricDifference(on).sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) {
            if !on.contains(p) { leaving.insert(p.x); leaving.insert(p.y) }
            r.setWar(p.x, p.y, on.contains(p))
        }
        for k in leaving.sorted() where allEnemies(k, r).isEmpty {
            for a in armies(of: k, r) { for id in r.members[a] ?? [] where r.souls[id]?.levied == true { r.join(id, .army, 0); demob(id, r) } }
        }
    }
    func endWar(_ w: Ref, _ outcome: String, winner: Int?, _ r: Realm) { guard lives(w, r) else { return }; let s = r.groups[w]!.sides; r.groups[w]!.motto = outcome; r.groups[w]!.numbers["winner"] = winner.map { Double($0) }
        for a in s[0] { for b in s[1] { truces[pair(a, b)] = r.years + 7; set(a, "calm.\(b)", r.years, r); set(b, "calm.\(a)", r.years, r); stopCounting(a, b, r) } }; r.end(w); isListed = false; list(r); refreshWars(r)
        let deal = winner.flatMap { terms(w, winner: $0, r) }; if let deal { r.groups[w]!.motto = "\(outcome). \(deal)" }
        r.tell(Tiding(.warEnded, ruler(s[0].first ?? 0, r), by: ruler(s[1].first ?? 0, r), at: r.groups[w]!.middle, word: outcome, subject: .group(w))); spread(.warEnded, to: s[0] + s[1], by: false, r); r.record("\(title(w, r)) is over after \(Wording.years(r.years - r.groups[w]!.founded)). \(outcome).\(deal.map { " \($0)." } ?? "")", 0x9FD8CB, at: r.groups[w]!.middle, in: .wars, of: .group(w)) }
    func wage(_ w: Ref, _ r: Realm) { guard lives(w, r) else { return }; let s = r.groups[w]!.sides.map { $0.filter { lives($0, r) && !villages(of: $0, r).isEmpty } }; if !s[0].isEmpty && !s[1].isEmpty { r.groups[w]!.sides = s }
        if s[0].isEmpty { return endWar(w, s[1].isEmpty ? "Nobody is left to ask who won" : "The attackers have nothing left to attack with", winner: s[1].isEmpty ? nil : 1, r) }; if s[1].isEmpty { return endWar(w, "The attackers have won", winner: 0, r) }
        for u in all(.war) where u < w { let other = r.groups[u]!.sides, flip = other[0].contains(s[0][0]) ? 0 : 1
            guard Set(other[flip]) == Set(s[0]), Set(other[1 - flip]) == Set(s[1]) else { continue }
            for i in 0..<2 { r.groups[u]!.numbers["dead\(i ^ flip)", default: 0] += num(w, "dead\(i)", r); r.groups[u]!.numbers["won\(i ^ flip)", default: 0] += num(w, "won\(i)", r) }; r.groups[u]!.numbers["villages", default: 0] += num(w, "villages", r); set(u, "taken", max(num(w, "taken", r), num(u, "taken", r)), r); return endWar(w, "It has been filed together with \(title(u, r))", winner: nil, r) }
        refreshWars(r); let kind = r.groups[w]!.text, age = r.years - r.groups[w]!.founded
        // Wars the god whispered up go on until one side is gone or the god says so; others wear out.
        if kind != "spite", kind != "whisper", age > 10, r.years - num(w, "taken", r) > 6, r.dice.roll() < 0.05 { endWar(w, "Both armies have forgotten what it was about", winner: nil, r) } }
    /// Takes a kingdom out of a war; without a side left the war is over.
    func quit(_ w: Ref, _ k: Ref, _ r: Realm) { let foes = enemies(of: k, in: w, r); for i in 0..<2 { r.groups[w]!.sides[i].removeAll { $0 == k } }; for b in foes { truces[pair(k, b)] = r.years + 7; stopCounting(k, b, r) }; if r.groups[w]!.sides.contains(where: \.isEmpty) { r.groups[w]!.sides = r.groups[w]!.sides.map { $0.isEmpty ? [k] : $0 }; endWar(w, "They have shaken hands", winner: nil, r) } else { refreshWars(r) } }

    // MARK: Alliances
    func league(_ a: Ref, _ r: Realm) { let ks = kingdoms(of: a, r); if !ks.contains(r.groups[a]!.seat) { r.groups[a]!.seat = ks.first ?? 0 }; if ks.count < 2 { dissolveLeague(a, "There is only one chair left at", r); return }; if !r.groups[a]!.isFavourite, ks.contains(where: { k in ks.contains { $0 != k && feeling(k, $0, r) < -40 } }), r.dice.roll() < 0.1 { dissolveLeague(a, "Nobody is talking to anybody at", r) } }
    func leave(_ k: Ref, _ r: Realm) { let a = r.groups[k]!.parent; guard a != 0 else { return }; r.groups[k]!.parent = 0; if kingdoms(of: a, r).count < 2 { dissolveLeague(a, "There is only one chair left at", r) } }
    func dissolveLeague(_ a: Ref, _ why: String, _ r: Realm) { guard lives(a, r) else { return }; r.record("\(why) \(title(a, r)). The alliance dissolved.", 0xE8C79A, in: .wars, of: .group(a)); for k in kingdoms(of: a, r) { r.groups[k]!.parent = 0 }; r.end(a); isListed = false; list(r) }
    func befriend(_ a: Ref, _ b: Ref, _ r: Realm) { let x = r.groups[a]!.parent, y = r.groups[b]!.parent; if x != 0, x == y { return }; for w in wars(of: a, r) where enemies(of: a, in: w, r).contains(b) { quit(w, a, r) }; if x != 0, y != 0 { leave(b, r) }
        let t = r.groups[a]!.parent != 0 ? r.groups[a]!.parent : r.groups[b]!.parent; if t != 0 { let new = r.groups[a]!.parent == 0 ? a : b; r.groups[new]!.parent = t; r.record("\(title(new, r)) joined \(title(t, r)).", 0x8FC7FF, at: middle(new, r), in: .wars, of: .group(t)) } else { let n = r.found(.alliance, Wording.league(&r.dice), by: ruler(a, r)) { $0.seat = a }; isListed = false; list(r); complete(n, r); r.groups[a]!.parent = n; r.groups[b]!.parent = n; r.record("\(title(a, r)) and \(title(b, r)) formed an alliance: \(title(n, r)).", 0x8FC7FF, at: middle(a, r), in: .wars, of: .group(n)) } }

    // MARK: Armies
    /// Takes on a soldier or two a month, as many as the fields can spare, and sends some home when there are too many or the pot is empty.
    func hire(_ v: Ref, _ grown: [BodyID], _ r: Realm) { let ways = ways(v, r), k = r.groups[v]!.parent; var a = armyOf[v] ?? 0; if !lives(a, r) { a = 0 }; let have = r.members[a] ?? []; guard r.isLaw("states.armies") else { if a != 0 { r.end(a) }; return }
        let lead = ruler(v, r).map { r.stats($0)[.warfare] } ?? 0, king = boss(k, r).map { r.stats($0)[.armySize] } ?? 10, atWar = !allEnemies(k, r).isEmpty, want = grown.count < 8 ? 0 : Int(Float(grown.count) * min(0.6, (atWar ? 0.34 : 0.22) * (1 + lead / 25) * max(0.3, king / 10)) * Float(way(.armySize, v, r)))
        if want == 0, a != 0, !atWar { r.end(a); return }
        let spare = r.part(TownsDomain.self).canSpare(v, r), isTaken = num(v, "capture", r) > 0
        // Nobody stands guard over an empty pot; only an enemy at the door keeps them.
        if spare < 0, !isTaken, !have.isEmpty { let home = have.sorted { (r.souls[$0]?.office == "captain" ? 1 : 0, $0) < (r.souls[$1]?.office == "captain" ? 1 : 0, $1) }.prefix(-spare); for id in home { r.join(id, .army, 0); r.cheer(id, 0.05, "I put down my spear and picked up a hoe.") }
            if home.count >= 3, r.years - (r.groups[v]!.numbers["furlough"] ?? -9) > 2 { set(v, "furlough", r.years, r); r.record("\(title(v, r)) sent \(home.count) soldiers home to dig. You cannot eat a spear.", 0xE8C79A, at: middle(v, r), in: .places, of: .group(v), as: .first("furlough")) }; return }
        if have.count > want + want / 2 + 1, !atWar, let id = have.first(where: { r.souls[$0]?.office != "captain" }) { r.join(id, .army, 0) }
        let fit = have.count < want && !isTaken && spare > 0 ? grown.filter { let s = r.souls[$0]!; return s.isCivicFree && s.office.isEmpty && s.urge != "towns.settle" && s.urge != "towns.board" && s.job != "soldier" && s[.army] == 0 && s[.plot] == 0 && !(ways.contains("womenarms") && s.sex == .male) && !(ways.contains("menarms") && s.sex == .female) } : []
        guard !fit.isEmpty else { if atWar, a != 0 { levy(v, a, r) }; return }
        if a == 0 { a = r.found(.army, "The \(["Kettles", "Hedgehogs", "Umbrellas", "Early Shift", "Third Spoons", "Copper Boots", "Polite Few", "Loose Screws", "Night Lamps", "Sunday Watch"][r.dice.below(10)]) of \(title(v, r))") { $0.parent = k; $0.seat = v; $0.middle = r.groups[v]!.middle; $0.banner = r.groups[k]!.banner }; isListed = false; list(r) }
        let rush = 1 + (yards[v] != nil ? 1 : 0) + max(0, Int(lead / 8)) + (atWar ? 1 : 0)
        for id in fit.sorted(by: { (r.souls[$0]!.job.isEmpty ? 0 : 1, $0) < (r.souls[$1]!.job.isEmpty ? 0 : 1, $1) }).prefix(min(want - have.count, spare, rush)) { r.join(id, .army, a); r.souls[id]!.job = "soldier"; r.renew(id) } }
    func demob(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id] else { return }
        if s.levied == true {
            r.souls[id]!.levied = nil; foes[id] = nil
            if ["states.fight", "states.march", "states.guard", "states.drill"].contains(s.urge) {
                r.souls[id]!.urge = ""; r.souls[id]!.task = ""
                if !r.driven.contains(id), !r.held.contains(id) { r.people.order(id, nil) }
            }
            if r.isAlive(id) { r.civicMemory(id, "My name came off the army roll. I was a child when they put it there.", about: nil, mood: 0.12) }
        }
        if s.job == "soldier" { r.souls[id]!.job = "" }; if s.office == "captain" { r.souls[id]!.office = "" }; r.cure(id, "marching"); r.cure(id, "mustered"); r.renew(id) }
    /// Every second for each army: who leads, where to, who marches and who fights.
    func muster(_ a: Ref, _ r: Realm) { let v = r.groups[a]!.seat; guard lives(v, r) else { r.end(a); return }; let k = r.groups[v]!.parent; r.groups[a]!.parent = k
        let foes = allEnemies(k, r)
        let men = (r.members[a] ?? []).filter { id in
            guard r.isAlive(id), let s = r.souls[id] else { return false }
            if s.levied == true, foes.isEmpty || !r.isLaw("states.armies") || s[.village] != v || s[.kingdom] != k || !s.isCivicFree || !levyAge(id, s, r) {
                r.join(id, .army, 0); demob(id, r); return false
            }
            return true
        }
        func mayLead(_ id: BodyID) -> Bool { isAdult(id, r) && r.souls[id]?[.army] == a && r.souls[id]?.isCivicFree == true }
        if r.groups[a]!.leader.map(mayLead) != true {
            if let old = r.groups[a]!.leader, r.souls[old]?[.army] == a, r.souls[old]?.office == "captain" { office(old, "", r) }
            let from = r.groups[a]!.middle
            guard let id = men.lazy.filter(mayLead).min(by: { (simd_distance(r.place($0) ?? .zero, from), $0) < (simd_distance(r.place($1) ?? .zero, from), $1) }) else { r.end(a); return }
            r.groups[a]!.leader = id; office(id, "captain", r)
        }
        let captain = r.groups[a]!.leader!, at = r.place(captain) ?? middle(v, r); r.groups[a]!.middle = at; guard !foes.isEmpty else { waiting.remove(a); waitingForShip.remove(a); if clearNest(a, men, at, r) { return }; if r.groups[a]!.target != nil { r.groups[a]!.target = nil; r.groups[a]!.text = "Keeping the peace, mostly by leaning on things" }
            // Whoever the peace finds on the wrong shore stays there.
            for id in men { if let p = r.place(id), coast(p, r) != 0, coast(p, r) != coast(v, r), r.dice.roll() < 0.02, let u = all(.village).filter({ coast($0, r) == coast(p, r) }).min(by: { (simd_distance(middle($0, r), p), $0) < (simd_distance(middle($1, r), p), $1) }) { r.join(id, .army, 0); r.join(id, .village, u); r.cheer(id, -0.1, "The boat had gone, and the soup here is fine.") } }; return }
        var goal: Ref? = { if case let .group(g)? = r.groups[a]!.target { return g }; return nil }()
        // Own walls first.
        let own = villages(of: k, r) + (r.groups[k]!.parent == 0 ? [] : kingdoms(of: r.groups[k]!.parent, r).filter { $0 != k }.flatMap { villages(of: $0, r) }), alarm = own.filter { num($0, "capture", r) > 0 && canReach(v, $0, r) }.min { (simd_distance(middle($0, r), at), $0) < (simd_distance(middle($1, r), at), $1) }
        if let g = goal, alarm == nil, !lives(g, r) || !r.isAtWar(k, r.groups[g]!.parent) { goal = nil }
        if let alarm { goal = alarm } else if goal == nil || r.dice.roll() < 0.02 { let isAttacker = wars(of: k, r).contains { r.groups[$0]!.sides[0].contains(k) }, want = max(3, Double(adults(v, r).count) * 0.15); goal = nil
            let marks = foes.flatMap { villages(of: $0, r) }.filter { canReach(v, $0, r) }; if Double(men.count) >= want, isAttacker || foes.contains(where: { soldiers($0, r) < soldiers(k, r) }) || r.dice.roll() < 0.05 { goal = marks.min { (simd_distance(middle($0, r), at), $0) < (simd_distance(middle($1, r), at), $1) } } }
        r.groups[a]!.target = goal.map { .group($0) }; r.groups[a]!.text = goal.map { alarm != nil ? "Hurrying home to \(title($0, r))" : "Marching on \(title($0, r))" } ?? "Waiting for the other half"
        let spot = goal.map { middle($0, r) }, far = men.filter { simd_distance(r.place($0) ?? at, at) > 7 }.count; if far * 2 > men.count, spot.map({ simd_distance($0, at) > 9 }) ?? false { waiting.insert(a) } else { waiting.remove(a) }
        waitingForShip.remove(a)
        if let goal, coast(v, r) != coast(goal, r), let spot, embark(a, men, from: v, to: spot, r) { r.groups[a]!.text = "At sea, mostly green in the face" }
        let danger = near(at, 9, r).contains { isFoe($0, of: k, r, all: true) } || spot.map { simd_distance($0, at) < 8 } ?? false; for id in men { if let spot, simd_distance(r.place(id) ?? at, spot) > 3, r.souls[id]?.urge != "towns.board" { r.afflict(id, "marching", for: 4 * lap) }; if danger { r.afflict(id, "mustered", for: 4 * lap) } } }
    func canReach(_ v: Ref, _ u: Ref, _ r: Realm) -> Bool { coast(v, r) == coast(u, r) || harbours.contains(v) && r.part(TownsDomain.self).hasPassage(from: v, to: middle(u, r), r) }
    func near(_ p: SIMD2<Float>, _ radius: Float, _ r: Realm) -> [BodyID] { var out: [BodyID] = []; r.people.near(p, radius) { if r.isAlive($0.id) { out.append($0.id) }; return true }; return out }
    /// Somebody an armed citizen of k goes for. Bystanders of the same species are left alone, unless the law or the custom says otherwise.
    func isFoe(_ id: BodyID, of k: Ref, _ r: Realm, all isAll: Bool = false, by me: BodyID? = nil) -> Bool { guard let s = r.souls[id], s[.kingdom] != 0, s[.kingdom] != k, r.isAtWar(k, s[.kingdom]) else { return false }; if isAll || s.job == "soldier" || ["king", "leader", "captain"].contains(s.office) || r.isLaw("states.angry") || r.has(status: "mustered", id) { return true }; guard let me, let o = r.souls[me], s.isGrown else { return false }; return o.species != s.species && !has(me, .culture, "joinus", r) || has(me, .culture, "closedhouse", r) }

    // MARK: Capture
    /// Every second for each village: whoever stands in its middle with more boots takes it, given time.
    func watch(_ v: Ref, _ r: Realm) { guard let x = r.groups[v], x.parent != 0 else { return }; let k = x.parent, foes = allEnemies(k, r); guard !foes.isEmpty else { if x.numbers["capture"] != nil { set(v, "capture", nil, r); set(v, "captor", nil, r) }; return }
        var ours: Float = 0, theirs: [Ref: Float] = [:]; let here = near(x.middle, 7, r); for id in here { guard let s = r.souls[id], s[.kingdom] != 0 else { continue }; let w: Float = s.job == "soldier" || s.office == "captain" ? 1 : ["king", "leader"].contains(s.office) ? 1 : r.has(status: "mustered", id) ? 0.3 : 0; if w == 0 { continue }; if s[.kingdom] == k || !r.isAtWar(k, s[.kingdom]) && r.groups[s[.kingdom]]?.parent != 0 && r.groups[s[.kingdom]]?.parent == r.groups[k]?.parent { ours += w } else if r.isAtWar(k, s[.kingdom]) { theirs[s[.kingdom], default: 0] += w } }
        for s in r.structures.values where s.group == v && s.kind == "tower" && s.done >= 1 && s.health > 0 && s.fire == 0 { ours += 2 }; let sum = theirs.keys.sorted().reduce(Float.zero) { $0 + theirs[$1]! }, was = num(v, "capture", r)
        if sum > ours, let top = theirs.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key { let speed = min(0.06, 0.012 * Double(sum - ours) + 0.008), now = was + speed * lap; set(v, "capture", now, r); set(v, "captor", Double(top), r)
            if was == 0 { set(k, "blow.\(top)", r.years, r); r.record("Troops from \(title(top, r)) moved in to capture \(title(v, r)).", 0xE88A3A, at: x.middle, in: .wars, of: .group(v)) }
            let isHome = num(v, "loyalty", r) >= 0
            for id in adults(v, r) where r.souls[id]?.isCivicFree == true && simd_distance(r.place(id) ?? .zero, x.middle) < 14 { need(r, id, .safety, -0.2); if isHome && stands(id, r) || r.isLaw("states.angry") || ways(top, r).contains("closedhouse") || r.souls[id]!.species != r.souls[r.groups[top]?.leader ?? id]?.species { r.afflict(id, "mustered", for: 4 * lap) } }
            if now >= 1 { take(v, by: top, r) } } else if was > 0 { let now = was - 0.03 * lap; set(v, "capture", now > 0 ? now : nil, r); if now <= 0 { set(v, "captor", nil, r); r.record("\(title(v, r)) fought off the invaders.", 0x9FD8CB, at: x.middle, in: .wars, of: .group(v)) } } }
    func take(_ v: Ref, by captor: Ref, _ r: Realm) { let old = r.groups[v]!.parent, isOpen = num(v, "loyalty", r) < 0 && r.groups[old]?.seat != v, war = all(.war).first { enemies(of: captor, in: $0, r).contains(old) }
        // It goes to whoever took it, or to the friend it was all about if the taker lives too far off.
        var to = captor; if let war, let s = r.groups[war]?.sides.first(where: { $0.contains(captor) }), let first = s.first, first != captor, !areNeighbours(captor, old, r), areNeighbours(first, old, r) { to = first }
        let losers = r.members[v] ?? []; if let a = armyOf[v], lives(a, r) { r.end(a) }; let loot = r.groups[v]!.money / 2; r.groups[v]!.money -= loot; let seat = r.groups[to]!.seat; r.groups[seat]?.money += loot; if let lead = ruler(v, r), r.souls[lead]?[.clan] == Ref(num(old, "clan", r)) { office(lead, "", r); r.groups[v]!.leader = nil }
        let isFreed = occupy(v, to: to, r); if let war { set(war, "taken", r.years, r); r.groups[war]!.numbers["villages", default: 0] += 1; if let i = r.groups[war]!.sides.firstIndex(where: { $0.contains(captor) }) { r.groups[war]!.numbers["won\(i)", default: 0] += 1 } }
        r.tell(Tiding(.captured, nil, at: middle(v, r), word: title(v, r), subject: .group(v))); for id in losers { news.append(Tiding(.captured, id, word: "news")) }; spread(.captured, to: [to], by: true, r)
        r.record("\(title(to, r)) has taken \(title(v, r)) from \(title(old, r)).\(isFreed ? " It was theirs to begin with, and the bells are ringing." : isOpen ? " Nobody had bothered to shut the gate." : "")", 0xD1493F, at: middle(v, r), in: .wars, of: .group(war ?? v)); if villages(of: old, r).isEmpty { r.groups[old]!.middle = middle(v, r); set(old, "exiled", r.years, r); if ruler(old, r) == nil { fall(old, r) }; if let war { wage(war, r) }; for w in wars(of: old, r) { wage(w, r) } } }

    // MARK: Doing it
    func march(_ id: BodyID, _ r: Realm) -> Pursuit { guard let a = r.souls[id]?[.army], a != 0, let g = r.groups[a], case let .group(v)? = g.target, let c = g.leader, let p = r.place(id) else { return .done }; guard lives(v, r), let target = r.groups[v], r.isAtWar(g.parent, target.parent) || num(v, "capture", r) > 0 else { return .done }; let to = middle(v, r); if simd_distance(p, to) < 2.5 { return .done }
        if waitingForShip.contains(a), r.part(TownsDomain.self).awaitingPassage(id) { return .done }
        if c == id { if waiting.contains(a) { r.people.order(id, .stay); return .going }; go(id, to, run: false, r); return .going }
        guard let q = r.place(c) else { return .done }; if simd_distance(q, to) < 7 { go(id, to, run: true, r); return .going }; let n = Float((id.index &* 7) & 15), at = q + SIMD2(cos(n * 2.4), sin(n * 2.4)) * (0.8 + n * 0.12); if simd_distance(p, at) < 1 { r.people.order(id, .stay) } else { go(id, at, run: simd_distance(p, q) > 5, r) }; return .going }
    func go(_ id: BodyID, _ p: SIMD2<Float>, run: Bool, _ r: Realm) { if let to = r.people.footing(near: p) { r.people.order(id, .go(to, run: run)) } }
    func fight(_ id: BodyID, _ r: Realm) -> Pursuit { guard let k = r.souls[id]?[.kingdom], k != 0, let p = r.place(id) else { return .done }
        if let (f, until) = foes[id], until > r.time, r.isAlive(f), isFoe(f, of: k, r, by: id), let q = r.place(f), simd_distance(p, q) < 10 { r.people.order(id, .attack(f)); if simd_distance(p, q) < 1.3 { r.harm(f, max(0.3, r.stats(id)[.damage] * 0.12), .claw, by: id) }; return .going }
        var top: (BodyID, Float)?; for o in near(p, 8, r) where o != id && isFoe(o, of: k, r, by: id) { let d = simd_distance(r.place(o) ?? p, p); if d < top?.1 ?? .infinity { top = (o, d) } }; if let top { foes[id] = (top.0, r.time + 3 * lap); r.people.order(id, .attack(top.0)); r.tell(Tiding(.battle, id, by: top.0, at: p)); return .going }
        foes[id] = nil; return .done }
}
