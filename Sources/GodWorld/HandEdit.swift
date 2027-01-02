import Foundation
import simd
import VoxelEngine
import WorldSim

extension Group {
    var selectedGene: Int? {
        guard let genes = make?.genes else { return nil }
        if let value = numbers["cell"], let n = Int(exactly: value), genes.indices.contains(n) { return n }
        return genes.firstIndex { !$0.isEmpty && $0 != BodyGenes.bead } ?? genes.indices.first
    }
}

// Everything a page can change. The page names the power, `hit` is its subject and `value` what was entered; the answer is what the god reads.
// A page about somebody in the god's loop works on the whole loop.

extension BodyID { /// For lists to choose from.
    var key: String { "\(index).\(generation)" }
    init?(key: String) { let p = key.split(separator: ".").compactMap { UInt32($0) }; guard p.count == 2 else { return nil }; self.init(index: p[0], generation: p[1]) } }

extension HandDomain {
    // MARK: One being, or the loop it is in
    func change(_ what: String, _ s: Stroke, _ r: Realm) -> String? { let hit: BodyID? = if case let .being(b)? = s.hit { b } else { nil }; let p = what.split(separator: ".").map(String.init); guard let first = p.first else { return nil }; let arg = p.dropFirst().joined(separator: "."), v = s.value
        let ids = (hit.map { s.chosen.contains($0) ? s.chosen : [$0] } ?? s.chosen).filter { r.souls[$0] != nil }; guard let id = hit.flatMap({ r.souls[$0] == nil ? nil : $0 }) ?? ids.first else { return "Nobody is there any more." }; ids.forEach { r.heed(.being($0)) }
        /// The same to all of them, and the seal is broken.
        func all(_ say: String? = nil, _ f: (BodyID, inout Soul) -> Void) -> String? { for i in ids { var x = r.souls[i]!; f(i, &x); x.isTouched = true; r.souls[i] = x; r.renew(i); r.tell(Tiding(.touched, i, at: r.place(i), word: first)) }; return say }
        func whole(_ low: Int = 0, _ high: Int = 1_000_000) -> Int? { v?.number.map { max(low, min(high, Int($0.rounded()))) } }
        func somebody() -> BodyID?? { guard let k = v?.pick else { return nil }; if k.isEmpty { return .some(nil) }; guard let o = BodyID(key: k), r.souls[o] != nil else { return nil }; return .some(o) }
        switch first {
        case "name": guard let n = v?.text else { return nil }; let name = String(n.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30)); return all("The name is written in gold on the doorplate.") { _, x in x.name = name }
        case "species": guard let k = v?.pick, Lore.species[k] != nil else { return nil }; for i in ids { r.turn(i, into: k); r.souls[i]?.was = nil; r.souls[i]?.turnsBack = nil; touch(i, r) }; return "\(Words.species(k)) from now on."
        case "sex": guard let k = v?.pick else { return nil }; return all { _, x in x.sex = k == "female" ? .female : k == "male" ? .male : .none }
        case "age": guard let n = v?.number else { return nil }; return all { _, x in x.born = r.years - max(0, n); x.isGrown = n >= r.lifespan(x.species) * 0.18; x.isEgg = false }
        case "egg": let on = v?.isOn ?? !r.souls[id]!.isEgg; return all { _, x in x.isEgg = on; if on { x.isGrown = false; x.born = r.years } else { x.isGrown = r.years - x.born >= r.lifespan(x.species) * 0.18 } }
        case "immunityGene": guard let n = v?.number else { return nil }; return all { _, x in x.immunityGene = Float(max(0, min(1, n / 100))) }
        case "level": guard let n = whole(1, 200) else { return nil }; return all { _, x in x.level = n; x.experience = 0 }
        case "money": guard let n = whole() else { return nil }; return all { _, x in x.money = n }
        case "loot": guard let n = whole() else { return nil }; return all { _, x in x.loot = n }
        case "renown": guard let n = whole() else { return nil }; return all { _, x in x.renown = n }
        case "kills": guard let n = whole() else { return nil }; return all { _, x in x.kills = n }
        case "generation": guard let n = whole(0, 9999) else { return nil }; return all { _, x in x.generation = n }
        case "health": guard let n = v?.number.map({ Float(max(0, min(100, $0)) / 100) }) else { return nil }; for i in ids { guard let b = r.people.being(i) else { continue }; let full = r.stats(i)[.health]; if n > b.health { r.mend(i, (n - b.health) * full) } else if n < b.health { r.harm(i, (b.health - n) * full, .hand) }; touch(i, r) }; return nil
        case "mood": guard let n = v?.number else { return nil }; return all { _, x in x.mood = Float(max(-1, min(1, n / 100))); x.thoughts.append(Thought(text: n >= 0 ? "I feel well, and I have no idea why." : "Something is wrong, and I have no idea what.", change: x.mood, year: r.years)); if x.thoughts.count > 12 { x.thoughts.removeFirst() } }
        case "puff": guard let n = v?.number else { return nil }; return all { _, x in x.puff = Float(max(0, min(1, n / 100))) }
        case "spark": guard let n = v?.number else { return nil }; return all { _, x in x.spark = Float(max(0, min(1, n / 100))) }
        case "need": guard let n = v?.number, let k = Need.allCases.first(where: { "\($0)" == arg }) else { return nil }; return all { _, x in x[k] = Float(n / 100) }
        case "trait": guard let t = v?.pick, let e = Lore.find(.trait, t) else { return nil }; let on = !r.has(id, t); for i in ids { if on { r.gain(i, t) } else { r.lose(i, t) }; touch(i, r); r.tell(Tiding(.touched, i, at: r.place(i), word: "trait")) }; return on ? "\(e.name): plugged in." : "\(e.name): pulled out."
        case "status": guard let t = v?.pick, let e = Lore.find(.status, t) else { return nil }; let on = !r.has(status: t, id); for i in ids { if on { impose(t, on: i, for: Realm.year / 2, r) } else { r.cure(i, t) }; touch(i, r) }; return on ? "\(e.name)." : "\(e.name) is over."
        case "statusleft": guard let n = v?.number, r.souls[id]!.statuses[arg] != nil else { return nil }; return all { _, x in if x.statuses[arg] != nil { x.statuses[arg] = n <= 0 ? .greatestFiniteMagnitude : r.time + n * Realm.month } }
        case "cleanse": for i in ids { for t in r.souls[i]!.statuses.keys.sorted() { r.cure(i, t) } }; return "Nothing hangs on it any more."
        case "spell": guard let t = v?.pick, let e = Lore.find(.spell, t) else { return nil }; let on = !r.souls[id]!.spells.contains(t); return all("\(e.name): \(on ? "learned" : "forgotten").") { _, x in if on { x.spells.insert(t) } else { x.spells.remove(t) } }
        case "casts": chosenSpell = v?.pick ?? ""; return nil
        case "urge": guard let t = v?.pick, let u = Lore.urge[t] else { return nil }; let on = r.souls[id]!.hushed.contains(t); for i in ids { r.hush(i, t, !on); touch(i, r) }; return on ? "\(u.name): plugged in again." : "\(u.name): unplugged."
        case "mind": let on = v?.isOn ?? false; return all(on ? "It blinks, and has opinions again." : "It stands politely on standby.") { i, x in x.hushed = on ? [] : Set(Lore.urges.map(\.id)); if !on { x.urge = ""; x.task = ""; r.people.order(i, .stay) } }
        case "food": guard let k = v?.pick else { return nil }; return all { _, x in x.favouriteFood = Good(rawValue: k) }
        case "job": guard let k = v?.pick else { return nil }; return all { _, x in if k.isEmpty || !x.isConfined && (k != "soldier" || x.isCivicFree) { x.job = k } }
        case "office": guard let k = v?.pick else { return nil }; if !k.isEmpty { return enthrone(id, k, r) }; return abdicate(id, r)
        case "home": guard let k = v?.pick else { return nil }; let to = Ref(k) ?? 0; for i in ids { let was = r.souls[i]!.home; if was != 0 { r.heed(.structure(was)); r.structures[was]?.residents.removeAll { $0 == i } }; if to != 0, r.structures[to] != nil { r.heed(.structure(to)); r.structures[to]!.residents.append(i) } }; return all { _, x in x.home = to }
        case "lover": guard let o = somebody() else { return nil }; if let o, !r.souls[id]!.isGrown || !r.souls[o]!.isGrown { return "They are children. Let them build a tree house." }; if let w = r.souls[id]!.lover, r.souls[w]?.lover == id { r.heed(.being(w)); r.souls[w]!.lover = nil }; if let o { r.heed(.being(o)); if let w = r.souls[o]!.lover, w != id { r.heed(.being(w)); r.souls[w]?.lover = nil }; r.fallInLove(id, o); r.souls[id]!.lover = o; r.souls[o]!.lover = id } else { r.souls[id]!.lover = nil }; touch(id, r); return o.map { "\(name(id, r)) and \(name($0, r)): it was in the stars, or in the menu." } ?? "It is over. They keep the kettle."
        case "friend": guard let o = somebody() else { return nil }; if let o { r.heed(.being(o)); r.befriend(id, o); r.souls[id]!.friend = o } else { r.souls[id]!.friend = nil }; touch(id, r); return nil
        case "mother": guard let o = somebody(), o != id else { return nil }; r.souls[id]!.mother = o; touch(id, r); return nil
        case "father": guard let o = somebody(), o != id else { return nil }; r.souls[id]!.father = o; touch(id, r); return nil
        case "feel": guard let n = v?.number, let o = BodyID(key: arg), r.souls[o] != nil else { return nil }; return all { i, x in if i != o { x.feelings[o] = Float(max(-100, min(100, n)) / 100); x.bruises?[o] = nil } }
        case "group": guard let k = GroupKind.allCases.first(where: { "\($0)" == arg }), let g = v?.pick else { return nil }; if g == "new" { return establish(k, ids, r) }; let to = Ref(g) ?? 0; guard to == 0 || r.groups[to]?.kind == k else { return nil }; var said: String?; for i in ids { said = settle(i, k, to, r) ?? said; touch(i, r) }; return said
        case "look": guard let n = whole(0, 255) else { return nil }; for i in ids { if let b = r.people.being(i) { r.people.turn(i, into: b.kind, look: (b.look & 0xff00) | UInt16(n)) }; touch(i, r) }; return nil
        case "favourite": var t = s; t.chosen = ids; return favour(t, r)
        case "forget": return all("It remembers nothing. It is quite cheerful about it.") { _, x in x.memories = []; x.thoughts = []; x.feelings = [:]; x.bruises = nil; x.awe = nil }
        case "heal": for i in ids { heal(i, r) }; return "Good as new."
        case "kill": let n = ids.filter(r.isAlive); return n.isEmpty ? "It is dead already." : switchOff(n, r)
        case "erase": rubOut(ids, r); return "Rubbed out."
        case "clone": var n = 0; for i in ids where r.isAlive(i) { if let at = r.place(i), double(i, at: at + [0.8, 0.3], r) != nil { n += 1 } }; return n == 0 ? "There is no room for another." : "One more of the same."
        case "become": return possess(ids, r)
        case "goHome": return ids.reduce(false) { goHome($1, r) || $0 } ? "On the way home." : "It has no home."
        case "birth": for i in ids where r.isAlive(i) { r.giveBirth(i) }; return "Congratulations."
        case "poke": return poke(id, r)
        case "keep": guard let m = mould(of: id, r) else { return nil }; keep(m, r); return "Kept as a set-up."
        case "scheme": guard let k = v?.pick else { return nil }; return r.part(StatesDomain.self).scheme(id, k, at: nil, r)
        default: return nil } }
    /// It answers for its kind, and minds a little.
    func poke(_ id: BodyID, _ r: Realm) -> String { let x = r.souls[id]!, n = Int(Dice.hash(UInt64(id.index), r.steps) % 4), who = name(id, r); guard r.isAlive(id) else { return "\(who) does not answer. It has a good excuse." }; r.cheer(id, -0.02, "Something poked me."); r.people.launch(id, SIMD3(0, 0, 1.2))
        if x.isEgg { return "The egg rolls over and sulks." }; if r.has(status: "asleep", id) { return "\(who) mumbles something about a spare fuse." }
        let lines = x.mood < -0.3 ? ["Not today.", "I have had quite a week, thank you.", "Is this about the ladder?", "I shall write to somebody."] : ["Oh! Hello up there.", "Was that you, or the wind?", "Careful, this is my good side.", "I was just about to do something important."]
        return Lore.species[x.species]?.isSapient == true ? "\(who): \u{201C}\(lines[n])\u{201D}" : "\(who) \(["sniffs at your finger", "looks at you as if you owed it dinner", "pretends that nothing happened", "takes one step to the left"][n])." }

    // MARK: Belonging
    /// Out of one group and into another with all that hangs on it.
    @discardableResult func settle(_ id: BodyID, _ k: GroupKind, _ to: Ref, _ r: Realm) -> String? { switch k { case .make, .plot, .war, .alliance, .book: r.join(id, k, to); return nil; default: return r.part(StatesDomain.self).move(id, k, to: to, r) } }
    @discardableResult func enthrone(_ id: BodyID, _ office: String, _ r: Realm) -> String? { guard let x = r.souls[id] else { return nil }; guard x.isCivicFree else { return "Not free to take office" }; let st = r.part(StatesDomain.self); switch office {
        case "king": guard x[.kingdom] != 0 else { return "A king needs a kingdom first." }; return st.crown(x[.kingdom], id, r)
        case "heir": guard x[.kingdom] != 0 else { return "An heir needs a kingdom first." }; return st.setHeir(x[.kingdom], id, r)
        case "leader": guard x[.village] != 0 else { return "A village leader needs a village first." }; return st.appoint(id, leaderOf: x[.village], r)
        case "captain", "chief", "priest": let k: GroupKind = office == "captain" ? .army : office == "chief" ? .clan : .religion, g = x[k]; guard g != 0 else { return "There is no \(k) for it to lead." }; r.heed(.group(g)); if let old = r.groups[g]!.leader, old != id { r.heed(.being(old)); r.souls[old]?.office = ""; r.renew(old) }; r.groups[g]!.leader = id; r.souls[id]!.office = office; touch(id, r); r.renew(id); return "\(name(id, r)) leads \(r.groups[g]!.name) now."
        default: return nil } }
    func abdicate(_ id: BodyID, _ r: Realm) -> String? { for k in GroupKind.belonging { let g = r.souls[id]![k]; if g != 0 { if r.groups[g]?.leader == id { r.heed(.group(g)); r.groups[g]!.leader = nil }; if r.groups[g]?.heir == id { r.heed(.group(g)); r.groups[g]!.heir = nil } } }; let was = r.souls[id]!.office; r.souls[id]!.office = ""; touch(id, r); r.renew(id); if was == "king" { r.tell(Tiding(.dethroned, id, at: r.place(id))) }; return "It hangs up the hat." }
    /// Something new for these people: a clan, a faith, a village where they stand.
    func establish(_ k: GroupKind, _ ids: [BodyID], _ r: Realm) -> String? { guard let a = ids.first(where: r.isAlive), let p = r.place(a) else { return "Somebody alive has to begin it." }; var g: Ref = 0
        switch k { case .village: g = settleHere(ids, at: p, "", r)
        case .make: let x = r.souls[a]!; var m = r.groups[x[.make]]?.make ?? Make(species: x.species, diet: Lore.species[x.species]!.diet); m.species = x.species; m.line = x[.make]; g = r.found(.make, "\(Words.species(x.species)) of \(r.christen(.make, by: a))", by: a) { $0.make = m; $0.banner = r.groups[x[.make]]?.banner ?? Banner() }
        case .army: let v = r.souls[a]![.village]; guard v != 0 else { return "An army needs a village to come home to." }; guard r.souls[a]!.office.isEmpty || r.souls[a]!.office == "captain" else { return "\(name(a, r)) has an office already. Begin with somebody else." }
            r.heed(.being(a)); g = r.found(k, "\(name(a, r))'s company", by: a) { $0.parent = r.groups[v]!.parent; $0.seat = v }; r.groups[g]!.leader = a; r.souls[a]!.office = "captain"; r.renew(a)
        case .plot, .war, .alliance, .book: g = r.found(k, "\(name(a, r))'s \(k)", by: a) { $0.parent = r.souls[a]![.kingdom] }
        default: _ = r.part(StatesDomain.self).found(k, by: a, r); g = r.souls[a]![k] }
        guard g != 0 else { return "It cannot be founded here." }; for i in ids where r.souls[i]![k] != g { settle(i, k, g, r) }; for i in ids { touch(i, r) }; return "\(r.groups[g]!.name) begins." }

    // MARK: Groups
    func changeGroup(_ what: String, _ s: Stroke, _ r: Realm) -> String? { guard case let .group(g)? = s.hit, let was = r.groups[g] else { return "It is gone." }; let p = what.split(separator: ".").map(String.init); guard let first = p.first else { return nil }; let arg = p.dropFirst().joined(separator: "."), v = s.value, st = r.part(StatesDomain.self); r.heed(.group(g))
        func seal(_ say: String? = nil) -> String? { r.groups[g]?.isTouched = true; r.tell(Tiding(.touched, at: r.groups[g]?.middle, word: first, subject: .group(g))); return say }
        func other() -> Ref? { v?.pick.flatMap { Ref($0) }.flatMap { r.groups[$0]?.ended == nil && r.groups[$0] != nil && $0 != g ? $0 : nil } }
        func who() -> BodyID? { v?.pick.flatMap { BodyID(key: $0) }.flatMap { r.souls[$0] == nil ? nil : $0 } }
        switch first {
        case "name": guard let n = v?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else { return "It needs a name." }; return seal(st.rename(g, String(n.prefix(30)), r))
        case "motto": return seal(st.setMotto(g, String((v?.text ?? "").prefix(80)), r))
        case "text": guard let t = v?.text else { return nil }; r.groups[g]!.text = String(t.prefix(600)); return seal("The ink is still wet.")
        case "pattern", "badge", "colour", "second": var b = was.banner; switch v { case let .colour(c)?: if first == "second" { b.second = c } else { b.colour = c }; case let v?: guard let n = v.pick.flatMap({ Int($0) }) ?? v.number.map({ Int($0) }) else { return nil }; if first == "pattern" { b.pattern = n } else { b.badge = n }; default: return nil }; return seal(st.setBanner(g, b, r))
        case "trait": guard let t = v?.pick, let k = was.kind.traits, Lore.find(k, t) != nil else { return nil }; let on = !was.traits.contains(t); if was.kind == .make { r.setTrait(g, t, on); return seal() }; return seal(st.dress(g, trait: t, on: on, r))
        case "favourite": return favour(s, r)
        case "leader": guard let id = who() else { return nil }; switch was.kind { case .kingdom: return seal(st.crown(g, id, r)); case .village: return seal(st.appoint(id, leaderOf: g, r))
            default: r.heed(.being(id)); if r.souls[id]![was.kind] != g, GroupKind.belonging.contains(was.kind) { settle(id, was.kind, g, r) }; let office = [GroupKind.army: "captain", .clan: "chief", .religion: "priest"][was.kind]; if let old = r.groups[g]!.leader, old != id, office != nil { r.heed(.being(old)); r.souls[old]?.office = ""; r.renew(old) }; r.groups[g]!.leader = id; if let office { r.souls[id]!.office = office; r.renew(id) }; return seal("\(name(id, r)) leads it now.") }
        case "heir": if was.kind == .kingdom { return seal(st.setHeir(g, who(), r)) }; guard let id = who() else { return nil }; r.groups[g]!.heir = id; return seal()
        case "parent": return seal(st.move(village: g, to: other() ?? 0, r))
        case "capital": guard let o = other() else { return nil }; return seal(st.setCapital(g, o, r))
        case "tax": guard let n = v?.number else { return nil }; return seal(st.setTax(g, n / 100, r))
        case "tribute": guard let n = v?.number else { return nil }; return seal(st.setTribute(g, n / 100, r))
        case "official": guard let k = GroupKind.allCases.first(where: { "\($0)" == arg }) else { return nil }; return seal(st.setOfficial(k, of: g, to: other() ?? 0, r))
        case "war": guard let o = other() else { return nil }; return seal(st.declare(g, on: o, r))
        case "peace": if was.kind == .war { return seal(st.peace(g, r)) }; guard let o = other() else { return nil }; for w in st.wars(of: g, r) where r.groups[w]?.sides.contains(where: { $0.contains(o) }) == true { r.heed(.group(w)); _ = st.peace(w, r) }; return seal("They shake hands. Yours is behind their backs.")
        case "ally": guard let o = other() else { return nil }; return seal(st.ally(g, o, r))
        case "take": let ids = s.chosen.filter { r.souls[$0] != nil }; guard !ids.isEmpty else { return "Put a loop around somebody first." }; for id in ids { settle(id, was.kind, g, r); touch(id, r) }; return seal("\(ids.count) more.")
        case "expel": guard let id = who(), r.souls[id]![was.kind] == g else { return nil }; settle(id, was.kind, 0, r); return seal("\(name(id, r)) may go.")
        case "merge": guard let o = other() else { return nil }; if was.kind == .make { r.heed(.group(o)); for id in r.members[g] ?? [] { r.join(id, was.kind, o) }; r.end(g) } else if let why = st.merge(g, into: o, r) { return why }; return "It is all \(r.groups[o]!.name) now."
        case "split": let ids = r.members[g] ?? []; if [.make, .army, .family].contains(was.kind) { let half = Array(ids.sorted().suffix(ids.count / 2)).filter { $0 != was.leader }; guard half.count > 0 else { return "There is nothing to split." }; r.groups[g]!.isTouched = true; return establish(was.kind, half, r) }
            guard let id = s.chosen.first(where: ids.contains) ?? ids.last(where: { $0 != was.leader && r.isAlive($0) }) else { return "There is nobody to lead the other half." }; return seal(st.split(g, by: id, r))
        case "end": if was.kind == .plot { return st.foil(g, r) }; if was.kind == .war { return st.peace(g, r) }; if [.make, .army, .family, .book].contains(was.kind) { r.end(g); return "\(was.name) is over." }; if was.kind == .village { dissolve(village: g, r); return "\(was.name) is a place with a past." }; return st.dissolve(g, r)
        case "raze": let houses = r.structures.compactMap { $0.value.group == g ? $0.key : nil }.sorted(); dissolve(village: g, r); for id in houses { r.heed(.structure(id)); raze(id, r) }; return "\(was.name) never was."
        case "money": guard let n = v?.number else { return nil }; r.groups[g]!.money = max(0, Int(n)); return seal()
        case "good": guard let n = v?.number, let k = Good(rawValue: arg) else { return nil }; r.groups[g]!.goods[k] = max(0, min(100_000, Int(n))); return seal()
        case "naming": guard let k = GroupKind.allCases.first(where: { "\($0)" == arg }), let t = v?.text else { return nil }; return seal(st.setNaming(g, k, t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, r))
        case "compare": r.groups[g]!.numbers["compared"] = Double(other() ?? 0); return nil
        // A line of descent.
        case "newborn": guard let t = v?.pick, Lore.find(.trait, t) != nil, let m = was.make else { return nil }; r.setNewborn(g, t, !m.newborn.contains(t)); return seal("Only whoever is born from now on will notice.")
        case "gene": guard case let .cell(n, _)? = v, was.make?.genes.indices.contains(n) == true else { return nil }; r.groups[g]!.numbers["cell"] = Double(n); return nil
        case "thread": guard let k = v?.pick, let n = was.selectedGene else { return nil }; let why = r.setGene(g, n, k); return why ?? seal("Woven in.")
        case "diet": guard let l = v?.picks, was.make != nil else { return nil }; r.groups[g]!.make!.diet = Diet.words.reduce(into: Diet()) { if l.contains($1.1) { $0.insert($1.0) } }; return seal()
        case "limit": guard let n = v?.number, was.make != nil else { return nil }; r.groups[g]!.make!.limit = max(0, Int(n)); return seal()
        case "look": guard let n = v?.number, was.make != nil else { return nil }; let look = UInt16(max(0, min(255, n.rounded()))); r.groups[g]!.make!.look = (was.make!.look & 0xff00) | look; for id in r.members[g] ?? [] { if let b = r.people.being(id) { r.heed(.being(id)); r.people.turn(id, into: b.kind, look: (b.look & 0xff00) | look) } }; return seal("They all look at each other.")
        default: return nil } }
    /// People go free, the land lies open, the houses stand empty.
    func dissolve(village g: Ref, _ r: Realm) { r.heed(.group(g)); let k = r.groups[g]!.parent; if k != 0 { r.heed(.group(k)) }; for id in r.structures.keys.sorted() where r.structures[id]!.group == g { r.heed(.structure(id)); r.structures[id]!.group = 0; r.structures[id]!.residents = [] }
        for id in r.members[g] ?? [] { r.heed(.being(id)); r.souls[id]!.home = 0; r.souls[id]!.job = ""; if r.souls[id]!.office == "leader" { r.souls[id]!.office = "" } }
        _ = r.part(StatesDomain.self).dissolve(g, r); if r.groups[g]?.ended == nil { r.end(g) }; for i in r.land.owner.indices where r.land.owner[i] == g { r.land.owner[i] = 0 } }
    func raze(_ id: Ref, _ r: Realm) { guard let x = r.structures[id] else { return }; _ = r.ask(Stroke("towns.raze", at: x.middle, hit: .structure(id))); if let y = r.structures[id], y.health > 0 { r.batter(id, 9) } }

    // MARK: Buildings, clouds
    func changeThing(_ what: String, _ s: Stroke, _ r: Realm) -> String? { guard case let .structure(b)? = s.hit, let was = r.structures[b] else { return "It is gone." }; let p = what.split(separator: ".").map(String.init), v = s.value; r.heed(.structure(b)); switch p.first ?? "" {
        case "name": guard let n = v?.text else { return nil }; r.structures[b]!.name = String(n.prefix(30)); return "A new plate by the door."
        case "health": guard let n = v?.number else { return nil }; let x = Float(max(0, min(100, n)) / 100); if x < was.health { r.batter(b, was.health - x) } else { r.structures[b]!.health = x; r.tell(Tiding(.built, at: was.middle, word: was.kind, subject: .structure(b))) }; return nil
        case "done": guard let n = v?.number else { return nil }; r.structures[b]!.done = Float(max(0, min(100, n)) / 100); return nil
        case "fire": guard let n = v?.number else { return nil }; r.structures[b]!.fire = Float(max(0, min(100, n)) / 100); if n > 0 { for i in tiles(was, r) { r.land.edit(i) { $0.fire = UInt8(max(Double($0.fire), n * 2.55)); $0.isTouched = true } } }; return n > 0 ? "It is warm in there now." : "Only the smell is left."
        case "awake": r.structures[b]!.isAwake = v?.isOn ?? !was.isAwake; return r.structures[b]!.isAwake ? "It stirs." : "It dozes off."
        case "group": let to = v?.pick.flatMap { Ref($0) } ?? 0; guard to == 0 || r.groups[to] != nil else { return nil }; r.structures[b]!.group = to; return nil
        case "good": guard let n = v?.number, p.count > 1, let k = Good(rawValue: p[1]) else { return nil }; r.structures[b]!.goods[k] = max(0, Int(n)); return nil
        case "evict": for id in was.residents where r.souls[id] != nil { r.heed(.being(id)); r.souls[id]!.home = 0; r.cheer(id, -0.2, "We had to leave our house.") }; r.structures[b]!.residents = []; return "The house is empty."
        case "improve": return r.ask(Stroke("towns.improve", at: was.middle, hit: s.hit)) ?? "One floor up."
        case "alive": guard let k = Lore.species["walkingHouse"] else { return "Houses here do not walk." }; for id in was.residents { r.heed(.being(id)); r.souls[id]?.home = 0 }; raze(b, r); r.structures[b]?.health = 0; return bring(k.id, at: was.middle, nil, r) == nil ? "It tries, and sits down again." : "It gets up, shakes off its garden, and leaves."
        case "favourite": return favour(s, r)
        case "raze": for id in was.residents where r.souls[id] != nil { r.heed(.being(id)); r.souls[id]!.home = 0 }; raze(b, r); return "Nothing stands there."
        default: return nil } }
    func tiles(_ x: Structure, _ r: Realm) -> [Int] { var a: [Int] = []; var y = x.low.y + 0.5; while y < max(x.high.y, x.low.y + 1) { var q = x.low.x + 0.5; while q < max(x.high.x, x.low.x + 1) { if let i = r.land.index([q, y]) { a.append(i) }; q += 1 }; y += 1 }; return a }
    func changeCloud(_ what: String, _ s: Stroke, _ r: Realm) -> String? { guard case let .cloud(c)? = s.hit, r.clouds[c] != nil else { return "It has blown over." }; let v = s.value; r.heed(.cloud(c)); switch what {
        case "kind": guard let k = v?.pick else { return nil }; r.clouds[c]!.kind = k; case "size": guard let n = v?.number else { return nil }; r.clouds[c]!.size = Float(max(0.5, n)); case "left": guard let n = v?.number else { return nil }; r.clouds[c]!.left = Float(max(0, Realm.duration(n)))
        case "east": guard let n = v?.number else { return nil }; r.clouds[c]!.drift.x = Float(n); case "north": guard let n = v?.number else { return nil }; r.clouds[c]!.drift.y = Float(n); case "erase": r.clouds[c] = nil; return "Blue sky."; default: return nil }; return nil }

    // MARK: Ground
    func changeTile(_ what: String, _ s: Stroke, _ r: Realm) -> String? { guard case let .tile(i)? = s.hit, r.land.tiles.indices.contains(i) else { return nil }; let v = s.value, p = what.split(separator: ".").map(String.init); func put(_ f: (inout Tile) -> Void) -> String? { r.land.edit(i) { f(&$0); $0.isTouched = true }; return nil }
        let isBuilt = r.land[i].isBuilt; switch p.first ?? "" {
        case "soil": guard let k = v?.pick, let x = Soil.allCases.first(where: { "\($0)" == k }) else { return nil }; return put { $0.soil = x; if x.isSea { $0.growth = .none; $0.cover = .none; $0.depth = 0 } }
        case "cover": guard let k = v?.pick, let x = Cover.allCases.first(where: { "\($0)" == k }) else { return nil }; guard !isBuilt || !x.isWall else { return "The city stands here." }; return put { let d = $0.depthShown; $0.cover = x; if $0.isLight { $0.light(x, byHand: true) } else { $0.depth = x == .none ? 0 : max(d, 3) } }
        case "depth": guard let n = v?.number else { return nil }; return put { $0.depthShown = UInt8(max(0, min(255, n))) }
        case "stage": guard let n = v?.number else { return nil }; return put { $0.stage = UInt8(max(0, min(255, n))) }
        case "field": guard let n = v?.number, p.count > 1, let f = Field(rawKey: p[1]) else { return nil }; return put { $0[f] = Float(n / 100) }
        case "owner": let to = v?.pick.flatMap { Ref($0) } ?? 0; guard to == 0 || r.groups[to]?.kind == .village else { return nil }; r.land.owner[i] = to; return nil
        default: return nil } }

    // MARK: The world
    func changeWorld(_ what: String, _ s: Stroke, _ r: Realm) -> String? { let v = s.value, p = what.split(separator: ".").map(String.init); r.heed(.world); switch p.first ?? "" {
        case "name": guard let n = v?.text, !n.isEmpty else { return "It needs a name." }; r.plan.name = String(n.prefix(40)); return "The world answers to \(r.plan.name)."
        case "law": let k = p.dropFirst().joined(separator: "."); r.setLaw(k, v?.isOn ?? !r.isLaw(k)); return nil
        case "age": guard let a = v?.pick.flatMap({ Age(rawValue: $0) }) else { return nil }; r.setAge(a); if let n = r.ages.slots.firstIndex(of: a) { r.ages.now = n }; r.ages.left = max(r.ages.left, 10); return "\(a.title) begins."
        case "ageLeft": guard let n = v?.number else { return nil }; r.ages.left = max(0.1, n); return nil
        case "slot": guard p.count > 1, let n = Int(p[1]), r.ages.slots.indices.contains(n), let a = v?.pick.flatMap({ Age(rawValue: $0) }) else { return nil }; r.ages.slots[n] = a; return nil
        case "month": guard let n = v?.pick.flatMap({ Int($0) }) else { return nil }; let now = Int(r.time / Realm.month) % 12; r.skip(Double((n - now + 12) % 12) * Realm.month); return nil
        case "kept": let was = keptIndex; guard let n = v?.pick.flatMap({ Int($0) }), kept.indices.contains(n) else { return nil }; keptIndex = n; r.onUndo { [weak self] _ in self?.keptIndex = was }; return "\(kept[n].name) is in your hand."
        case "keptName": guard p.count > 1, let n = Int(p[1]), kept.indices.contains(n), let t = v?.text, !t.isEmpty else { return nil }; let was = kept[n].name; kept[n].name = String(t.prefix(40)); r.onUndo { [weak self] _ in if self?.kept.indices.contains(n) == true { self?.kept[n].name = was } }; return nil
        case "keptDrop": guard p.count > 1, let n = Int(p[1]), kept.indices.contains(n) else { return nil }; let was = kept.remove(at: n), at = keptIndex; keptIndex = min(keptIndex, max(0, kept.count - 1)); r.onUndo { [weak self] _ in self?.kept.insert(was, at: n); self?.keptIndex = at }; return "Thrown away."
        default: return nil } }
}
extension Diet { static let words: [(Diet, String)] = [(.grass, "grass"), (.leaves, "leaves"), (.fruit, "fruit"), (.flowers, "flowers"), (.grain, "grain"), (.mushrooms, "mushrooms"), (.meat, "meat"), (.carrion, "carrion"), (.blood, "blood"), (.fish, "fish"), (.insects, "insects"), (.algae, "algae"), (.wood, "wood"), (.minerals, "minerals"), (.current, "current"), (.dreams, "dreams"), (.sunlight, "sunlight"), (.solder, "solder"), (.ownKind, "its own kind"), (.souls, "souls")]
    var words: [String] { Diet.words.filter { contains($0.0) }.map(\.1) } }
extension Field { init?(rawKey k: String) { guard let f = Field.allCases.first(where: { "\($0)" == k }) else { return nil }; self = f } }
