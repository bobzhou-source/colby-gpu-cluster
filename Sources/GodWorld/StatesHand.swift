import Foundation
import simd
import VoxelEngine
import WorldSim

// The god's hand in politics: powers, every edit a page may ask for, and what maps, lists and pages show.
extension StatesDomain {
    func need(_ r: Realm, _ id: BodyID, _ n: Need, _ x: Float) { r.heed(.being(id)); r.souls[id]?[n] += x }
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { switch urge { case "states.fight": fight(id, r); case "states.march": march(id, r); case "states.scheme": ponder(id, r); case "states.pray": pray(id, r); case "states.preach": preach(id, r); case "states.read": study(id, r); case "states.guard": patrol(id, r); case "states.drill": drill(id, r); case "states.shadow": shadow(id, r); default: .failed } }
    /// Round the village, a corner at a time.
    private func patrol(_ id: BodyID, _ r: Realm) -> Pursuit { guard let v = r.souls[id]?[.village], v != 0, let p = r.place(id) else { return .done }; let a = Float(id.index % 11) + Float(Int(r.time / 9)) * 0.9, to = middle(v, r) + SIMD2(cos(a), sin(a)) * min(9, 3 + Float(area[v] ?? 0).squareRoot() / 3); if simd_distance(p, to) < 1.5 { need(r, id, .safety, 0.05); return .done }; if spent("states.guard", id, r) > 20 { busy[id] = nil; return .done }; go(id, to, run: false, r); return .going }
    /// Hits the dummy; every so often something is learnt from it.
    private func drill(_ id: BodyID, _ r: Realm) -> Pursuit { guard let v = r.souls[id]?[.village], v != 0, let p = r.place(id) else { return .done }; let at = yards[v] ?? middle(v, r), to = at + SIMD2(Float(id.index % 4) * 0.9 - 1.3, 2.6 + Float(id.index % 3) * 0.8); if simd_distance(p, to) > 1.5 { if spent("states.drill", id, r) > 25 { busy[id] = nil; return .done }; go(id, to, run: false, r); return .going }
        r.people.order(id, .stay); if r.dice.roll() < 0.06 { r.souls[id]!.experience += 2; busy[id] = nil; return .done }; return .going }

    // MARK: Powers
    private func reach(_ s: Stroke) -> Float { Float(s.brush.radius) }
    /// A stroke may change what this part keeps for itself.
    private func keep(_ r: Realm) { let (a, b, c, d) = (tongues, recipes, rulers, truces); r.onUndo { [weak self] r in guard let self else { return }; (self.tongues, self.recipes, self.rulers, self.truces) = (a, b, c, d); self.isListed = false; self.chores = []; self.news = [] } }
    /// The village, kingdom or whatever else is meant by a click on this.
    func meant(_ s: Subject?, _ k: GroupKind, at p: SIMD2<Float>, _ r: Realm) -> Ref { var g: Ref = 0; switch s { case let .being(id)?: return r.souls[id]?[k] ?? 0; case let .group(x)?: g = x; case let .structure(x)?: g = r.structures[x]?.group ?? 0; case let .tile(i)?: g = r.land.owner.indices.contains(i) ? r.land.owner[i] : 0; default: g = r.owner(at: p) }
        guard let x = r.groups[g] else { return 0 }; if x.kind == k { return g }; if k == .kingdom, x.kind == .village || x.kind == .army { return x.parent }; if k == .kingdom, x.kind == .alliance { return kingdoms(of: g, r).first ?? 0 }; if k == .village { return x.kind == .kingdom ? x.seat : x.kind == .army ? x.seat : 0 }; return 0 }
    public func wield(_ s: Stroke, _ r: Realm) -> String? { if !isListed { list(r) }; keep(r); let k = meant(s.hit, .kingdom, at: s.at, r); switch s.power {
        case "states.war", "states.ally": let a = meant(s.from, .kingdom, at: s.at, r); guard lives(a, r), lives(k, r) else { return "There is no kingdom there" }; return s.power == "states.war" ? declare(a, on: k, r) ?? "\(title(a, r)) has remembered something about \(title(k, r))" : ally(a, k, r) ?? "\(title(a, r)) and \(title(k, r)) are friends now"
        case "states.spite": guard lives(k, r) else { return "There is no kingdom there" }; let foes = all(.kingdom).filter { $0 != k && !r.isAtWar(k, $0) }; guard let first = foes.first else { return "There is nobody left to be spiteful to" }; for o in all(.kingdom) { r.heed(.group(o)) }; if r.groups[k]!.parent != 0 { leave(k, r) }; for w in wars(of: k, r) { endWar(w, "Swallowed by a bigger quarrel", winner: nil, r) }; attack(k, on: first, "spite", r); return "\(title(k, r)) against everybody"
        case "states.peace": guard lives(k, r) else { return "There is no kingdom there" }; let on = wars(of: k, r); for o in on.flatMap({ enemies(of: k, in: $0, r) }) + [k] { r.heed(.group(o)) }; for w in on { for o in enemies(of: k, in: w, r) { set(o, "tea.\(k)", nil, r); set(o, "tea", r.years + 5, r) }; _ = peace(w, r) }; set(k, "tea", r.years + 5, r); return on.isEmpty ? "They were at peace already, and now have tea" : "\(on.count == 1 ? "A war ends" : "\(on.count) wars end") over tea"
        case "states.discord": guard lives(k, r), r.groups[k]!.parent != 0 else { return "They sit at no table" }; let a = r.groups[k]!.parent, n = title(a, r); for o in kingdoms(of: a, r) + [a] { r.heed(.group(o)) }; dissolveLeague(a, "Somebody has flipped the table at", r); return "\(n) is over"
        case "states.breakaway": let v = meant(s.hit, .village, at: s.at, r); guard lives(v, r) else { return "There is no village there" }; let from = r.groups[v]!.parent; if from == 0 { touch(v, r); newKingdom(v, r); let n = r.groups[v]!.parent; r.groups[n]?.isTouched = true; return n == 0 ? "Nobody is at home" : "\(title(v, r)) is a kingdom now: \(title(n, r))" }; guard villages(of: from, r).count > 1 else { return "That is all the kingdom there is" }; touch(v, r); touch(from, r); let n = breakAway([v], from: from, by: nil, r); r.groups[n]?.isTouched = true; r.groups[n]?.numbers["taken"] = r.years; return n == 0 ? "Nobody is at home" : "\(title(v, r)) is a kingdom now: \(title(n, r))"
        case "states.crown": guard let id = s.beings.first, let x = r.souls[id] else { return "Nobody to put it on" }; let own = x[.kingdom] != 0 ? x[.kingdom] : r.groups[r.owner(at: s.at)]?.parent ?? 0; return crown(own, id, r) ?? "\(called(id, r)) is king of \(title(own, r))"
        case "states.scheme": guard let id = s.beings.first else { return "Nobody to have the idea" }; let want = s.value?.text ?? s.value?.list?.first; if let want { return scheme(id, want, at: s.from == s.hit ? nil : s.from, r) ?? "\(called(id, r)) has an idea" }; for p in Schemes.plans where fits(p, id, forced: true, r).why == nil { return scheme(id, p.id, at: nil, r) ?? "\(called(id, r)) has an idea: \(lore("plot." + p.id)!.name)" }; return fits(Schemes.plan["book"]!, id, forced: true, r).why
        case "states.hush": var n = 0; for id in s.beings.isEmpty ? near(s.at, reach(s), r) : s.beings { if let g = r.souls[id]?[.plot], g != 0 { r.heed(.group(g)); for x in r.members[g] ?? [] { r.heed(.being(x)) }; drop(g, "It slipped the mind", r); n += 1 } }; return s.isFirst || n > 0 ? n == 0 ? "Nobody here is plotting anything" : "What was it again?" : nil
        case "states.paint": if s.isFirst { painter = meant(s.hit, .village, at: s.at, r) }; guard lives(painter, r) else { return s.isFirst ? "Start on a village's own ground" : nil }; paint(s, painter, r); return s.isFirst ? "For \(title(painter, r))" : nil
        case "states.scissors": paint(s, 0, r); return nil
        default: guard s.power.hasPrefix("states.dust.") else { return nil }; let what: [GroupKind] = switch s.power.dropFirst(12) { case "all": [.village, .kingdom, .clan, .family, .culture, .language, .religion]; case "words": [.language]; case "kin": [.family, .clan]; case "crown": [.village, .kingdom]; case "ways": [.culture]; default: [.religion] }
            for id in s.beings.isEmpty ? near(s.at, reach(s), r) : s.beings { forget(id, what, r) }; return nil } }
    /// Shown beside the pointer before anything is done.
    public func foretell(_ s: Stroke, _ r: Realm) -> String? { guard s.power.hasPrefix("states."), isListed else { return nil }; let k = meant(s.hit, .kingdom, at: s.at, r), name = lives(k, r) ? title(k, r) : nil; switch s.power {
        case "states.war", "states.ally": guard let name else { return nil }; let a = s.from == nil ? 0 : meant(s.from, .kingdom, at: s.at, r); guard a != k, lives(a, r) else { return "\(name): \(soldiers(k, r)) soldiers" }; let why = opinion(of: a, about: k, r), sum = why.reduce(0) { $0 + $1.weight }, most = why.max { abs($0.weight) < abs($1.weight) }?.text; return r.isAtWar(a, k) ? "At war already" : "\(title(a, r)) thinks \(Wording.signed(sum)) of \(name)" + (most.map { ", mostly: \($0)" } ?? "")
        case "states.peace": let n = wars(of: k, r).count; return name.map { n == 0 ? "\($0) is at peace" : "\($0): \(n == 1 ? "a war" : "\(n) wars") to end" }
        case "states.spite": return name.map { "\($0) against \(max(0, all(.kingdom).count - 1)) others" }
        case "states.discord": return name.map { n in let t = r.groups[k]!.parent; return t == 0 ? "\(n) sits at no table" : "Ends \(title(t, r))" }
        case "states.breakaway": let v = meant(s.hit, .village, at: s.at, r); return lives(v, r) ? "\(title(v, r)), loyalty \(Wording.signed(loyalty(v, r).reduce(0) { $0 + $1.weight }))" : nil
        case "states.hush": let n = near(s.at, reach(s), r).filter { (r.souls[$0]?[.plot] ?? 0) != 0 }.count; return n == 0 ? nil : n == 1 ? "One plotter" : "\(n) plotters"
        default: return nil } }
    private func paint(_ s: Stroke, _ v: Ref, _ r: Realm) { for i in r.land.under(s.at, s.brush) where !r.land[i].soil.isSea { r.land.owner[i] = v } }
    private func forget(_ id: BodyID, _ what: [GroupKind], _ r: Realm) { guard let s = r.souls[id] else { return }; r.heed(.being(id)); if what.contains(.kingdom) { if s.office == "king", s[.kingdom] != 0 { r.heed(.group(s[.kingdom])); abdicate(s[.kingdom], "forgot that he was king", r) }; office(id, "", r); r.join(id, .army, 0) }; for k in what { r.join(id, k, 0) }; r.souls[id]?.isTouched = true; r.cheer(id, 0.05, "What was I just…?"); r.tell(Tiding(.touched, id, at: r.place(id), word: "dust")) }
    private func touch(_ g: Ref, _ r: Realm) { r.heed(.group(g)); r.groups[g]?.isTouched = true }

    // MARK: Edits. Each answers why not, or nothing.
    /// Every group that may be written to by moving or ending `g`.
    private func brace(_ g: Ref, _ r: Realm) { touch(g, r); if let p = r.groups[g]?.parent { r.heed(.group(p)); if let q = r.groups[p]?.seat { r.heed(.group(q)) } }; for v in villages(of: g, r) + kingdoms(of: g, r) + armies(of: g, r) + wars(of: g, r) { r.heed(.group(v)) }; if let a = armyOf[g] { r.heed(.group(a)) }; for id in [r.groups[g]?.leader, r.groups[g]?.heir].compactMap({ $0 }) { r.heed(.being(id)) } }
    private func edit(_ g: Ref?, _ r: Realm, _ f: () -> String?) -> String? { if !isListed { list(r) }; if let g, !lives(g, r) { return "That is long over" }; keep(r); if let g { brace(g, r) }; return f() }
    public func rename(_ g: Ref, _ t: String, _ r: Realm) -> String? { edit(g, r) { let n = String(t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30)); if n.isEmpty { return "It needs some name" }; r.groups[g]!.name = n; return nil } }
    public func setMotto(_ g: Ref, _ t: String, _ r: Realm) -> String? { edit(g, r) { r.groups[g]!.motto = String(t.prefix(80)); return nil } }
    public func setBanner(_ g: Ref, _ b: Banner, _ r: Realm) -> String? { edit(g, r) { r.groups[g]!.banner = b; for a in armies(of: g, r) { r.groups[a]!.banner = b }; return nil } }
    public func dress(_ g: Ref, trait: String, on: Bool, _ r: Realm) -> String? { edit(g, r) { guard let k = r.groups[g]!.kind.traits, Lore.find(k, trait) != nil else { return "There is no such custom" }; r.setTrait(g, trait, on); if trait != "touched", Lore.find(k, "touched") != nil { r.setTrait(g, "touched", true) }; r.groups[g]!.numbers["touched"] = 1; if r.groups[g]!.kind == .culture { tell(ways: g, r) }; if r.groups[g]!.kind == .clan { gather(g, r) }; return nil } }
    public func crown(_ k: Ref, _ id: BodyID, _ r: Realm) -> String? { edit(k, r) { guard r.groups[k]?.kind == .kingdom else { return "Belongs to no kingdom" }; if !r.isAlive(id) { return "Is dead" }; if !isHere(id, r) { return "Not free to take office" }; if r.groups[k]!.leader == id { return "Is king already" }; let was = r.souls[id]![.kingdom]; if was != k, lives(was, r) { brace(was, r) }; crown(id, k, r, "was pushed onto the throne by a large hand"); return nil } }
    public func appoint(_ id: BodyID, leaderOf v: Ref, _ r: Realm) -> String? { edit(v, r) { if !isHere(id, r) || r.groups[v]?.kind != .village { return "Cannot lead this" }; if r.souls[id]!.office == "king" { return "Is a king, which is worse" }; if r.groups[v]!.parent == 0 { return "The village has no kingdom yet" }; let was = r.souls[id]![.village]; if was != 0, r.groups[was]?.leader == id { r.heed(.group(was)); r.groups[was]!.leader = nil }; appoint(id, v, r); return nil } }
    public func setHeir(_ k: Ref, _ id: BodyID?, _ r: Realm) -> String? { edit(k, r) { installHeir(id, in: k, r) } }
    public func setCapital(_ k: Ref, _ v: Ref, _ r: Realm) -> String? { edit(k, r) { guard lives(v, r), r.groups[v]?.kind == .village, r.groups[k]?.kind == .kingdom, r.groups[v]?.parent == k else { return "That village is not theirs" }; r.heed(.group(v)); r.groups[k]!.seat = v; if let id = ruler(k, r) { if r.groups[v]!.leader == id { r.groups[v]!.leader = nil }; r.join(id, .village, v) }; return nil } }
    public func setTax(_ k: Ref, _ x: Double, _ r: Realm) -> String? { edit(k, r) { set(k, "taxed", min(1, max(0, x)) - way(.tax, k, r), r); return nil } }
    public func setTribute(_ k: Ref, _ x: Double, _ r: Realm) -> String? { edit(k, r) { set(k, "tributed", min(1, max(0, x)) - way(.tribute, k, r), r); return nil } }
    /// The ways, words or faith of a village or kingdom; its ruler takes them up, and the rest catch on.
    public func setOfficial(_ k: GroupKind, of g: Ref, to x: Ref, _ r: Realm) -> String? { edit(g, r) { guard Self.beliefs.contains(k), x == 0 || lives(x, r) && r.groups[x]!.kind == k else { return "That will not do" }; set(g, "\(k)", Double(x), r); if let id = ruler(g, r) { r.join(id, k, x) }; if r.groups[g]!.kind == .kingdom { let seat = r.groups[g]!.seat; r.heed(.group(seat)); set(seat, "\(k)", Double(x), r) }; return nil } }
    public func move(village v: Ref, to k: Ref, _ r: Realm) -> String? { edit(v, r) { guard r.groups[v]?.kind == .village else { return "That is no village" }; if k == 0 { let from = r.groups[v]!.parent; if from == 0 { return "It belongs to nobody already" }; if villages(of: from, r).count < 2 { return "It is a kingdom of its own already" }; brace(from, r); breakAway([v], from: from, by: nil, r); return nil }; guard lives(k, r), r.groups[k]!.kind == .kingdom else { return "That is no kingdom" }; if r.groups[v]!.parent == k { return "It is theirs already" }; brace(k, r); brace(r.groups[v]!.parent, r); let old = r.groups[v]!.parent; move(v, to: k, r); if lives(old, r), villages(of: old, r).isEmpty { fall(old, r) }; return nil } }
    /// Somebody into or out of a group of any kind. 0: out.
    public func move(_ id: BodyID, _ k: GroupKind, to g: Ref, _ r: Realm) -> String? { edit(g == 0 ? nil : g, r) { guard r.isAlive(id) else { return "Is dead" }; if g != 0, r.groups[g]!.kind != k { return "That is something else" }; let s = r.souls[id]!; if s[k] == g { return nil }; if k == .army, g != 0, !s.isCivicFree { return "Not free to serve" }; if s.office == "king", k == .army || k == .village && r.groups[g]?.parent != s[.kingdom] { return "Move the crown first" }; if [.village, .kingdom].contains(k), !s.office.isEmpty, s.office != "priest", s.office != "chief" { if s.office == "king", k == .kingdom, s[.kingdom] != 0 { r.heed(.group(s[.kingdom])); abdicate(s[.kingdom], "was carried off by a large hand", r) } else if s.office != "king" { office(id, "", r) } }; r.join(id, k, g)
        if k == .kingdom, r.groups[r.souls[id]![.village]]?.parent != g { r.join(id, .village, g == 0 ? 0 : r.groups[g]!.seat) }; if k == .village { if g == 0 { r.join(id, .kingdom, 0); r.join(id, .army, 0) } else { sync(id, r) } }; if k == .army, g != 0 { r.join(id, .village, r.groups[g]!.seat); sync(id, r); r.souls[id]!.job = "soldier"; r.renew(id) }; return nil } }
    /// A new group made by the god around somebody.
    public func found(_ k: GroupKind, by id: BodyID, _ r: Realm) -> String? { edit(nil, r) { guard r.isAlive(id) else { return "Is dead" }; r.heed(.being(id)); let s = r.souls[id]!; switch k {
        case .culture, .religion, .language: let g = think(up: k, by: id, r); r.groups[g]!.isTouched = true; if s.office == "king" { r.heed(.group(s[.kingdom])); adoptWays(s[.kingdom], of: id, r) }; if s[.village] != 0 { r.heed(.group(s[.village])); adoptWays(s[.village], of: id, r) }
        case .clan: newClan(id, r); r.groups[r.souls[id]![.clan]]!.isTouched = true; if s.office == "king" { set(s[.kingdom], "clan", Double(r.souls[id]![.clan]), r) }
        case .family: let g = r.found(.family, "", by: id); isListed = false; list(r); complete(g, r); r.join(id, .family, g)
        case .kingdom: guard s.isCivicFree else { return "Not free to take office" }; let v = s[.village]; guard v != 0 else { return "Has no village to call a kingdom" }; let from = r.groups[v]!.parent
            // A camp has nobody to leave: it only needs a hat.
            if from == 0 { brace(v, r); newKingdom(v, r); let n = r.groups[v]!.parent; guard n != 0 else { return "Nobody is at home" }; r.groups[n]!.isTouched = true; crown(id, n, r, "was pushed onto the throne by a large hand"); return nil }
            if villages(of: from, r).count < 2 { return "It is a kingdom of its own already" }; brace(v, r); brace(from, r); breakAway([v], from: from, by: id, r)
        case .alliance: guard s.office == "king" else { return "Is no king" }; let o = s[.kingdom]; guard let t = ranking(r).first(where: { $0 != o }) else { return "There is nobody to ally with" }; r.heed(.group(o)); r.heed(.group(t)); befriend(o, t, r)
        case .book: guard s[.village] != 0 else { return "Has no shelf" }; write(id, s[.village], r)
        default: return "That is not founded like this" }; return nil } }
    /// All of `a` becomes part of `b`.
    public func merge(_ a: Ref, into b: Ref, _ r: Realm) -> String? { edit(a, r) { guard a != b, lives(b, r), r.groups[a]!.kind == r.groups[b]!.kind else { return "Those two do not mix" }; brace(b, r); let k = r.groups[a]!.kind; switch k { case .kingdom: if r.isAtWar(a, b) { for w in wars(of: a, r) where enemies(of: a, in: w, r).contains(b) { quit(w, a, r) } }; for v in villages(of: a, r) { move(v, to: b, r) }; for id in r.members[a] ?? [] where r.souls[id]?.office != "king" { r.join(id, .kingdom, b) }; let old = r.groups[a]!.leader; fall(a, r); if let old, r.isAlive(old) { r.join(old, .kingdom, b) }
        case .alliance: for x in kingdoms(of: a, r) { r.groups[x]!.parent = b }; r.end(a)
        case .culture, .religion, .language, .clan: for id in r.members[a] ?? [] { r.join(id, k, b) }; for x in all(.village) + all(.kingdom) + all(.book) where Ref(num(x, "\(k)", r)) == a { r.heed(.group(x)); set(x, "\(k)", Double(b), r) }; r.end(a)
        case .village: absorbVillage(a, into: b, r)
        case .family, .army:
            for id in r.members[a] ?? [] {
                r.join(id, k, b)
                if k == .army { r.join(id, .village, r.groups[b]!.seat); sync(id, r) }
            }
            r.end(a)
        default: return "Those two do not mix" }; r.record("\(title(a, r)) is part of \(title(b, r)) now.", 0xF4F1E6, in: .god, of: .group(b)); isListed = false; return nil } }
    /// Half of it goes its own way behind somebody.
    public func split(_ g: Ref, by id: BodyID?, _ r: Realm) -> String? { edit(g, r) { let k = r.groups[g]!.kind, m = folk(g, r), lead = id ?? m.first { $0 != r.groups[g]!.leader }; switch k { case .kingdom: let vs = villages(of: g, r).filter { $0 != r.groups[g]!.seat }.sorted { (num($0, "loyalty", r), $0) < (num($1, "loyalty", r), $1) }; if vs.isEmpty { return "There is only the capital" }; breakAway(Array(vs.prefix((vs.count + 1) / 2)), from: g, by: nil, r)
        case .village:
            let towns = r.part(TownsDomain.self)
            guard let town = towns.towns[g] else { return "The village has no ground." }
            return towns.sendSettlers(town, m, forced: true, r)
        case .culture, .religion, .language: guard let lead, m.count > 1, m.contains(lead) else { return "Choose a member to lead the split" }; let n = think(up: k, by: lead, from: g, r); r.groups[n]!.isTouched = true
        case .clan, .family: guard let lead, m.count > 1, m.contains(lead) else { return "Choose a member to lead the split" }; let n = r.found(k, "", by: lead) { $0.traits = r.groups[g]!.traits; $0.parent = r.groups[g]!.parent }; isListed = false; list(r); complete(n, r); for x in [lead] + m.filter({ $0 != lead && $0 != r.groups[g]!.leader }).prefix(m.count / 2 - 1) { r.join(x, k, n) }; r.groups[n]!.leader = lead
        default: return "That does not split" }; return nil } }
    public func dissolve(_ g: Ref, _ r: Realm) -> String? { edit(g, r) { switch r.groups[g]!.kind { case .kingdom: fall(g, r); case .alliance: dissolveLeague(g, "A large hand has cleared the table at", r); case .war: endWar(g, "A large hand has put it away", winner: nil, r); case .plot: drop(g, "It slipped the mind", r); case .book: lose(g, "has been put into a very large pocket", r); case .village: r.end(g); for i in r.land.owner.indices where r.land.owner[i] == g { r.land.owner[i] = 0 }; default: r.end(g) }; isListed = false; return nil } }
    public func declare(_ a: Ref, on b: Ref, _ r: Realm) -> String? { edit(a, r) { if a == b { return "They are the same kingdom" }; guard lives(b, r) else { return "That is long over" }; if r.isAtWar(a, b) { return "They are at war already" }; brace(b, r); for x in [a, b] { let t = r.groups[x]!.parent; if t != 0 { brace(t, r) } }; attack(a, on: b, "whisper", r); return nil } }
    public func peace(_ w: Ref, _ r: Realm) -> String? { edit(w, r) { guard r.groups[w]!.kind == .war else { return "That is no war" }; for k in r.groups[w]!.sides.joined() { r.heed(.group(k)) }; endWar(w, "Everybody suddenly felt like tea", winner: nil, r); return nil } }
    public func ally(_ a: Ref, _ b: Ref, _ r: Realm) -> String? { edit(a, r) { if a == b { return "They are the same kingdom" }; guard lives(b, r) else { return "That is long over" }; if r.groups[a]!.parent != 0, r.groups[a]!.parent == r.groups[b]!.parent { return "They sit at the same table already" }; brace(b, r); for t in [r.groups[a]!.parent, r.groups[b]!.parent] where t != 0 { brace(t, r) }; befriend(a, b, r); return nil } }
    /// Puts a plot into somebody's head: no price, no standing asked, but it must make sense.
    public func scheme(_ id: BodyID, _ plan: String, at target: Subject?, _ r: Realm) -> String? { edit(nil, r) { guard let p = Schemes.plan[plan] else { return "Nobody has ever thought of that" }; r.heed(.being(id)); let f = fits(p, id, forced: true, r); if let w = f.why { return w }; var aim = f.target; if case let .group(g)? = target, case let .group(old)? = aim, r.groups[g]?.kind == r.groups[old]?.kind, lives(g, r) { aim = .group(g) }; let g = plot(id, p, aim, isGodmade: true, r); guard isValid(p, r.groups[g]!, id, r) else { drop(g, "It made no sense", r); return "That would make no sense" }; r.afflict(id, "dialtone", for: 60); return nil } }
    public func foil(_ g: Ref, _ r: Realm) -> String? { edit(g, r) { guard r.groups[g]!.kind == .plot else { return "That is no plot" }; for x in r.members[g] ?? [] { r.heed(.being(x)) }; caught(g, by: nil, r); return nil } }
    public func setNaming(_ culture: Ref, _ k: GroupKind, _ recipe: [String], _ r: Realm) -> String? { edit(culture, r) { guard r.groups[culture]!.kind == .culture else { return "Only cultures name things" }; if recipe.isEmpty { return "It needs at least one piece" }; if recipes[culture] == nil { complete(culture, r) }; recipes[culture, default: [:]][k.rawValue] = Array(recipe.prefix(12)); return nil } }
    /// What such names sound like, without using up any luck.
    public func samples(_ culture: Ref, _ k: GroupKind, _ r: Realm) -> [String] { guard let recipe = recipes[culture]?[k.rawValue] ?? recipes[culture]?[GroupKind.make.rawValue] else { return [] }; var d = Dice(seed: UInt64(culture) &* 977 &+ UInt64(k.rawValue)); let l = (r.members[culture] ?? []).prefix(50).compactMap { r.souls[$0]?[.language] }.first(where: { $0 != 0 }) ?? 0, sounds = tongues[l] ?? Sounds.sets[Int(num(culture, "people", r)) % Sounds.sets.count]; return (0..<6).map { i in Naming.make(recipe, sounds, sex: i % 2 == 0 ? .female : .male, &d) } }

    // MARK: Shown
    /// One colour per tile for the borders of a layer.
    /// Old worlds and hand-painted flags may give neighbours the same colour. Only shade
    /// the newer neighbour, and only on the map; the flag itself belongs to the player.
    private func kingdoms(_ r: Realm) -> [UInt32] {
        let owners = r.land.owner
        var realm: [Ref: Ref] = [:], flags: [Ref: UInt32] = [:]
        for v in all(.village) {
            guard let k = r.groups[v]?.parent, let group = r.groups[k], group.ended == nil else { continue }
            let base = max(1, group.banner.colour)
            realm[v] = k
            if let saved = shades[k], saved.banner == base { flags[k] = saved.map }
            else { flags[k] = base; shades[k] = nil }
        }
        var neighbours: [Ref: Set<Ref>] = [:]
        for pair in touching {
            guard let a = realm[pair.x], let b = realm[pair.y], a != b else { continue }
            neighbours[max(a, b), default: []].insert(min(a, b))
        }
        for k in neighbours.keys.sorted() where shades[k] == nil {
            let original = flags[k]!, near = neighbours[k]!.compactMap { flags[$0] }
            if !near.contains(where: { Heraldry.apart(original, $0) < 0.09 }) { continue }
            func shade(_ amount: Int) -> UInt32 {
                func channel(_ shift: Int) -> UInt32 { UInt32(clamping: min(255, Int((original >> shift) & 255) + amount)) << shift }
                return channel(16) | channel(8) | channel(0)
            }
            let options = [48, -48, 88, -88, 132, -132].map(shade).filter { $0 != 0 }
            func contrast(_ c: UInt32) -> Float { near.map { Heraldry.apart($0, c) }.min() ?? 1 }
            if let tint = options.first(where: { contrast($0) >= 0.12 }) ?? options.max(by: { contrast($0) < contrast($1) }) {
                flags[k] = tint; shades[k] = (original, tint)
            }
        }
        let byVillage = realm.compactMapValues { flags[$0] }
        return tint(owners, byVillage)
    }
    private func tint(_ owners: [Ref], _ byVillage: [Ref: UInt32]) -> [UInt32] {
        var last: Ref = 0, colour: UInt32 = 0
        return owners.map { id in
            if id != last { last = id; colour = byVillage[id] ?? 0 }
            return colour
        }
    }
    public func zones(_ l: Layer, _ r: Realm) -> [UInt32]? {
        if l == .kingdoms { return kingdoms(r) }
        let k: GroupKind? = switch l { case .villages: .village; case .alliances: .alliance; case .cultures: .culture; case .religions: .religion; case .languages: .language; case .clans: .clan; default: nil }; guard let k else { return nil }; var of: [Ref: UInt32] = [:]
        for v in all(.village) {
            let p = r.groups[v]!.parent
            let g: Ref = switch k {
            case .village: v
            case .alliance: r.groups[p]?.parent ?? 0
            case .clan: ruler(v, r).flatMap { r.souls[$0]?[.clan] } ?? Ref(num(p, "clan", r))
            default: official(k, of: v, r)
            }
            if g != 0, let c = r.groups[g]?.banner.colour { of[v] = max(1, c) }
        }
        return tint(r.land.owner, of)
    }
    public func marks(_ r: Realm) -> [Mark] { var out: [Mark] = []; func over(_ id: BodyID) -> SIMD3<Float>? { r.people.being(id).flatMap { $0.isIndoors ? nil : $0.place + [0, 0, 2.2] } }; func spot(_ p: SIMD2<Float>) -> SIMD3<Float>? { r.people.footing(near: p).map { $0 + [0, 0, 3.5] } }
        for k in all(.kingdom) { if let id = ruler(k, r), let p = over(id) { out.append(Mark(.king, at: p, text: "\(called(id, r)), king of \(title(k, r))", colour: r.groups[k]!.banner.colour, village: r.groups[k]!.seat)) } }
        for v in all(.village) { let g = r.groups[v]!; if let id = ruler(v, r), let p = over(id) { out.append(Mark(.leader, at: p, text: "\(called(id, r)), leader of \(g.name)", colour: r.groups[g.parent]?.banner.colour ?? g.banner.colour)) }; guard let p = spot(g.middle) else { continue }; out.append(Mark(.name, at: p, text: g.name, colour: r.groups[g.parent]?.banner.colour ?? g.banner.colour, village: v)); if let c = g.numbers["capture"], c > 0 { out.append(Mark(.capture, at: p + [0, 0, 1], text: "\(Int(min(1, c) * 100))% \(title(Ref(num(v, "captor", r)), r))", colour: r.groups[Ref(num(v, "captor", r))]?.banner.colour ?? 0xD1493F)) } }
        for a in all(.army) { let g = r.groups[a]!; guard let id = g.leader, let p = over(id), g.target != nil else { continue }; var to: SIMD3<Float>?; if case let .group(t)? = g.target { to = spot(middle(t, r)) }; out.append(Mark(.army, at: p, text: "\(r.members[a]?.count ?? 0)", colour: r.groups[g.parent]?.banner.colour ?? 0xFFFFFF, to: to)) }
        for g in all(.plot) { if let id = r.groups[g]!.leader, let p = over(id) { out.append(Mark(.plot, at: p, text: "\(r.groups[g]!.name) \(Int(min(1, num(g, "progress", r)) * 100))%", colour: 0xB58CFF)) } }
        for w in all(.war) { if let p = spot(r.groups[w]!.middle) { out.append(Mark(.battle, at: p, text: title(w, r), colour: 0xD1493F)) } }; return out }
    /// What there is to say about a group beyond its name, members and dates.
    public func lines(_ g: Ref, _ r: Realm) -> [Page.Line] { guard let x = r.groups[g] else { return [] }; var out: [Page.Line] = []; func ref(_ label: String, _ y: Ref) { if y != 0, let z = r.groups[y] { out.append(.init(label, z.name, colour: z.banner.colour, link: .group(y))) } }; func say(_ label: String, _ v: String) { out.append(.init(label, v)) }; func who(_ label: String, _ id: BodyID?) { if let id, r.souls[id] != nil { out.append(.init(label, called(id, r), link: .being(id))) } }
        switch x.kind { case .kingdom: who("Regent", regent(of: g, r)); who("Heir", heir(of: g, r)); ref("Capital", x.seat); ref("Broke away from", Ref(num(g, "mother", r))); for o in all(.kingdom) where num(g, "owes.\(o)", r) > r.years { ref("Pays for the war", o) }; for o in all(.kingdom) where num(o, "owes.\(g)", r) > r.years { ref("Is paid by", o) }; ref("Alliance", x.parent); ref("Royal house", Ref(num(g, "clan", r))); say("Villages", "\(villages(of: g, r).count) of \(villageLimit(g, r)) the king can count"); say("Soldiers", "\(soldiers(g, r))"); say("Power", "\(Int(power(g, r)))"); say("Tax", "\(Int(tax(g, r) * 100))%"); say("Tribute", "\(Int(tribute(g, r) * 100))%"); for k in Self.beliefs { ref("\(k)".capitalized, official(k, of: g, r)) }; for (i, n) in (rulers[g] ?? []).enumerated().suffix(12) { say(i == 0 ? "First king" : "King \(i + 1)", n) }
        case .village: if lives(x.parent, r) { ref("Kingdom", x.parent); say("Loyalty", Wording.signed(loyalty(g, r).reduce(0) { $0 + $1.weight })) } else { say("Kingdom", "None. It is a camp with opinions") }; if soreness(g, r) > 0 { ref("Was taken from", Ref(num(g, "home", r))) }; for k in Self.beliefs { ref("\(k)".capitalized, official(k, of: g, r)) }; if let a = armyOf[g], lives(a, r) { ref("Watch", a) }; say("Books", "\(books(in: g, r).count)"); if let c = x.numbers["capture"] { out.append(.init("Being taken by", title(Ref(num(g, "captor", r)), r), bar: Float(min(1, c)), colour: 0xD1493F)) }
        case .war: say("Why", ["conquest": "Conquest", "rebellion": "A door was slammed", "spite": "Spite", "whisper": "A little voice", "hunger": "Empty bowls", "faith": "The wrong hum", "revenge": "An old score"][x.text] ?? x.text); if x.ended != nil, let i = x.numbers["winner"].map({ Int($0) }), x.sides.indices.contains(i) { ref("Won by", x.sides[i].first ?? 0) }; for (i, s) in x.sides.enumerated() { for k in s { ref(i == 0 ? "Attacker" : "Defender", k) }; say(i == 0 ? "Attackers dead" : "Defenders dead", "\(Int(num(g, "dead\(i)", r)))") }; say("Villages taken", "\(Int(num(g, "villages", r)))"); for (_, why) in x.regard { for (t, w) in why.sorted(by: { abs($0.value) > abs($1.value) || abs($0.value) == abs($1.value) && $0.key < $1.key }).prefix(10) { out.append(.init(t, Wording.signed(w), colour: w < 0 ? 0xD1493F : 0x7ED957)) } }; if x.ended != nil { say("How it ended", x.motto) }
        case .army: who("Captain", x.leader); ref("Kingdom", x.parent); ref("Home", x.seat); if case let .group(t)? = x.target { ref("Heading for", t) } else if case let .structure(s)? = x.target, let b = r.structures[s] { out.append(.init("Heading for", lore("building." + b.kind)?.name ?? b.kind, link: .structure(s))) }; if !x.text.isEmpty { say("Now", x.text) }
        case .plot: who("Whose idea", x.leader); if let p = Schemes.plan[x.text] { say("What", lore("plot." + p.id)!.line); if p.isSecret { say("Secret", "If it is overheard, there will be trouble") } }; out.append(.init("How far", "\(Int(min(1, num(g, "progress", r)) * 100))%", bar: Float(min(1, num(g, "progress", r))), colour: 0xB58CFF)); switch x.target { case let .group(t)?: ref("About", t); case let .being(t)?: who("About", t); default: break }; if x.ended != nil { say("What came of it", x.motto) }
        case .alliance: for k in kingdoms(of: g, r) { ref("At the table", k) }; say("Soldiers", "\(kingdoms(of: g, r).reduce(0) { $0 + soldiers($1, r) })")
        case .book: if let key = x.traits.first, let genre = lore(key) { say("Kind", genre.name); say("About", genre.line) }; if let shelf = r.structures[x.seat] { out.append(.init("Shelf", Lore.find(.building, shelf.kind)?.name ?? shelf.kind, link: .structure(shelf.id))) }; say("By", x.founder); ref("Kept in", x.parent); for k in Self.beliefs { ref("\(k)".capitalized, Ref(num(g, "\(k)", r))) }; say("Read", "\(Int(num(g, "readers", r))) times")
        case .culture, .religion, .language: ref("Came from", Ref(num(g, "from", r))); say("Won over", "\(Int(num(g, "won", r)))"); say("Lost", "\(Int(num(g, "lost", r)))"); say("Villages", "\(all(.village).filter { official(x.kind, of: $0, r) == g }.count)"); say("Books", "\(all(.book).filter { Ref(num($0, "\(x.kind)", r)) == g }.count)"); if x.kind == .religion { say("Rites", "\(Int(num(g, "rites", r)))"); if let a = x.numbers["awe"] { say("About you", a < -0.5 ? "They whisper, with the door locked" : a < -0.15 ? "They would rather you looked elsewhere" : a < 0.15 ? "They have seen something and disagree about it" : a < 0.5 ? "They speak of you kindly" : "They set a place for you at supper") } }; if x.kind == .culture { for k in [GroupKind.make, .village, .kingdom, .clan] { say(k == .make ? "People are called" : "A \(k) is called", samples(g, k, r).prefix(3).joined(separator: ", ")) } }
        case .clan: ref("Culture", x.parent); for k in all(.kingdom) where Ref(num(k, "clan", r)) == g { ref("Rules", k) }; let n = Int(Customs.way(.limit, .clan, x.traits)); say("Chairs", "\(r.members[g]?.count ?? 0) of \(n == 0 ? 40 : n)")
        case .family: ref("Lives in", x.seat)
        default: break }; return out }
}
