import Foundation
import simd
import VoxelEngine
import WorldSim

// Ideas behind closed doors: who may have which, how they grow, how they are found out, and what comes of them.
extension StatesDomain {
    static let summoned = ["edges": ("edgeling", 6), "demons": ("emberling", 6), "bones": ("skeleton", 9)], words = ["quake": "quake", "embers": "embers", "meteor": "meteor", "storm": "stormfront", "thunder": "thunderstorm"]
    /// Out of offices, years and deeds: what somebody has to be to be believed.
    func standing(_ id: BodyID, _ r: Realm) -> Double { guard let s = r.souls[id] else { return 0 }; let t = r.stats(id), since = s.office == "king" ? num(s[.kingdom], "crowned", r) : s.office == "leader" ? num(s[.village], "led", r) : r.years; return Double(s.level) / 2 + (r.years - since) / 5 + Double(t[.warfare] + t[.stewardship] + t[.diplomacy]) / 8 }
    public func temper(_ id: BodyID, _ r: Realm) -> String { let t = r.stats(id), a = t[.diplomacy], b = t[.warfare], c = t[.stewardship], m = max(a, b, c); return m < 1 || [a, b, c].filter({ $0 == m }).count > 1 ? "Balanced" : m == a ? "Diplomat" : m == b ? "Militarist" : "Administrator" }
    /// Whom it would be about, or why not. The god's own ideas skip money, standing and mood, never sense.
    func fits(_ p: Plan, _ id: BodyID, forced: Bool = false, _ r: Realm) -> (why: String?, target: Subject?) { func no(_ s: String) -> (String?, Subject?) { (s, nil) }; func yes(_ s: Subject? = nil) -> (String?, Subject?) { (nil, s) }
        guard let s = r.souls[id], r.isAlive(id) else { return no("Is dead") }; let k = s[.kingdom], v = s[.village]
        if s[.plot] != 0 { return no("Is plotting already") }; if !thinks(id, r) { return no("Has never had an idea") }; if !lives(k, r) { return no("Belongs to no kingdom") }
        let isRegent = s.office != "king" && regent(of: k, r) == id; if !forced, !(p.by.contains(s.office) || isRegent && (p.by.contains("king") || p.by.contains("heir")) || p.by.contains("clan") && s[.clan] != 0) { return no("Is no \(p.by.sorted().filter { $0 != "clan" }.joined(separator: " or "))") }
        if !forced { if let l = p.law, !r.isLaw(l) { return no("The world laws forbid it") }; if means(id, r) < p.cost { return no("Cannot pay for it: \(p.cost) coins") }; if standing(id, r) < p.standing { return no("Nobody would listen yet") } }
        if p.isRite, !forced { let f = r.groups[s[.religion]]?.traits ?? []; if !f.contains("rite." + p.id) { return no("Their faith does not know this rite") } }
        let foes = allEnemies(k, r), others = all(.kingdom).filter { $0 != k }; if p.needsWar { let t = foes.flatMap { villages(of: $0, r) }.sorted { (simd_distance(middle($0, r), middle(v, r)), $0) < (simd_distance(middle($1, r), middle(v, r)), $1) }; guard let u = t.first else { return no("Has no enemy to try it on") }; if p.id == "lies" { guard let u = t.first(where: { r.groups[r.groups[$0]!.parent]?.seat != $0 }) else { return no("The enemy has nobody left to write to") }; return yes(.group(u)) }; return yes(.group(u)) }
        let trust: (Ref, Ref) -> Bool = { a, b in self.feeling(a, b, r) > (forced ? -30 : 8) && self.feeling(b, a, r) > (forced ? -30 : 8) }, league = r.groups[k]!.parent
        switch p.id {
        case "league": if league != 0 { return no("Sits at a table already") }; if !forced, r.years - r.groups[k]!.founded < 8 { return no("The kingdom is too young") }; guard let o = others.first(where: { r.groups[$0]!.parent == 0 && !r.isAtWar(k, $0) && trust(k, $0) }) else { return no("Nobody here to be friends with") }; return yes(.group(o))
        case "joinleague": if league != 0 { return no("Sits at a table already") }; guard let a = all(.alliance).first(where: { a in let m = kingdoms(of: a, r); return !m.isEmpty && m.allSatisfy { !r.isAtWar(k, $0) && trust(k, $0) } }) else { return no("No table would have them") }; return yes(.group(a))
        case "endleague": if league == 0 { return no("There is no table to kick over") }; if !forced { if let u = r.groups[k]!.numbers["endured"], r.years - u < 10 { return no("Only just sat down") }; guard kingdoms(of: league, r).contains(where: { $0 != k && feeling(k, $0, r) < 0 }) else { return no("Likes them too much") } }; return yes(.group(league))
        case "war": if !foes.isEmpty { return no("Has a war to be getting on with") }; if !forced { if soldiers(k, r) < 4 { return no("Has nobody to send") }; if way(.warlust, k, r) == 0 { return no("They do not hold with that") } }
            let mine = Float(soldiers(k, r)) + 1, table = standings(r), ours = table.villages[k] ?? []
            let marks = others.filter { o in (truces[pair(k, o)] ?? 0) <= r.years && (league == 0 || r.groups[o]!.parent != league) && (table.villages[o] ?? []).contains { u in ours.contains { canReach($0, u, r) } } }.map { ($0, feeling(k, $0, r, table)) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
            guard let o = marks.first(where: { forced || $0.1 < 0 && Float(soldiers($0.0, r)) <= mine * 1.3 }) else { return no(marks.contains { $0.1 < 0 } ? "Everybody it dislikes is stronger" : "Is angry with nobody") }; return yes(.group(o.0))
        case "rebellion": if v == r.groups[k]!.seat || v == 0 { return no("Lives in the capital") }; if !forced { let sum = num(v, "loyalty", r); if sum >= 0 { return no("The village is loyal") }; if r.years - r.groups[k]!.founded < 5 { return no("The kingdom is too young") }; let mine = armyOf[v].flatMap { r.members[$0]?.count } ?? 0, his = armyOf[r.groups[k]!.seat].flatMap { r.members[$0]?.count } ?? 0; if Double(mine) < Double(his) * (sum < -30 ? 0.2 : 0.5) { return no("The king's watch is too strong") } }; return yes(.group(k))
        case "peace": guard let w = wars(of: k, r).first(where: { let x = r.groups[$0]!, age = r.years - x.founded; return forced || x.text != "spite" && x.text != "whisper" && age > 2.5 && (age > 7 || num($0, "dead0", r) + num($0, "dead1", r) > 12 || soldiers(k, r) * 2 < enemies(of: k, in: $0, r).reduce(0) { $0 + self.soldiers($1, r) }) }) else { return no(foes.isEmpty ? "Is at peace" : "Is not tired of it yet") }; return yes(.group(w))
        case "usurp": guard let king = ruler(k, r), king != id else { return no("There is no king to put aside") }; if !forced, r.regard(id, king) > -0.2, !(s.office == "heir" && r.years - num(k, "crowned", r) > 25) { return no("Likes the king too much") }; return yes(.being(king))
        case "shield": if armyOf[v] == nil { return no("Has no watch to wrap") }; if !forced, foes.isEmpty { return no("Nobody is coming") }; return yes(.group(v))
        case "brew", "book": if v == 0 { return no("Has no home to do it in") }; if p.id == "book" { if s[.language] == 0 || s[.culture] == 0 { return no("Has no words for it") }; if !hasShelf(v, r) { return no("There is nowhere to put a book") } }; return yes(.group(v))
        case "culture", "language": return s[p.id == "culture" ? .culture : .language] != 0 ? no("Has one already") : yes()
        case "religion": if s[.religion] != 0 { return no("Hears a hum already") }; if s[.culture] == 0 || s[.language] == 0 { return no("Has no words for it") }; if !forced, r.members[s[.culture]]?.count ?? 0 < 12 { return no("Too few would listen") }; if !forced, num(s[.culture], "faiths", r) > 0, all(.religion).contains(where: { r.groups[$0]?.numbers["from"] == Double(s[.culture]) }) { return no("Their people have a faith already") }; return yes()
        case "culturesplit", "languagesplit", "schism": let g = p.id == "schism" ? GroupKind.religion : p.id == "culturesplit" ? .culture : .language, x = s[g]; if x == 0 { return no("Has nothing to disagree with") }; if v == r.groups[k]!.seat { return no("Lives in the capital") }; if forced { return yes(.group(x)) }; if r.members[x]!.count < 40 { return no("There are too few of them to disagree") }; if r.years - max(r.groups[x]!.founded, num(x, "split", r)) < 30 { return no("It is all too new") }; if r.groups[x]!.traits.contains("deeproots") || way(.hold, .culture, of: v, r) == 0 { return no("They hold on to it") }; return yes(.group(x))
        case "ascend": if s[.clan] == 0 { return no("Has no family to bring") }; if r.groups[s[.clan]]!.traits.contains("ascended") { return no("Is the next version already") }; if !forced, all(.kingdom).count < 2 || ranking(r).first != k { return no("Only the first of kings may try") }; return yes(.group(s[.clan]))
        default: return yes() } }
    /// Everything this one could plot, and why not the rest.
    public func schemes(for id: BodyID, _ r: Realm) -> [(id: String, name: String, line: String, why: String?)] { Schemes.plans.map { p in let e = lore("plot." + p.id)!; return (p.id, e.name, e.line, fits(p, id, forced: true, r).why) } }

    /// A ruler has an idea, by temper.
    func scheme(by id: BodyID, _ r: Realm) { guard let s = r.souls[id], s[.plot] == 0, s.isGrown else { return }; let t = temper(id, r), k = s[.kingdom]; var all: [(Plan, Subject?, Float)] = []; for p in Schemes.plans { let f = fits(p, id, r); if f.why == nil { var w = p.weight
            switch t { case "Diplomat": if ["league", "joinleague", "peace"].contains(p.id) { w *= 2 }; if p.id == "war" { w *= 0.5 }; case "Militarist": if ["war", "rebellion", "endleague"].contains(p.id) { w *= 1.6 }; if p.id == "peace" { w *= 0.6 }; case "Administrator": if ["book", "culture", "language", "religion", "brew"].contains(p.id) { w *= 1.6 }; default: break }
            if p.id == "war" { w *= Float(way(.warlust, k, r)) }; if p.id == "religion" { w *= 1 + 2 * Float(abs(s.awe ?? 0)) }; if p.id == "schism", let mine = s.awe, abs(mine - num(s[.religion], "awe", r)) > 0.6 { w *= 3 }; if r.age == .overclock, p.id == "war" || p.id == "rebellion" { w *= 1.5 }; all.append((p, f.target, w)) } }
        let sum = all.reduce(0) { $0 + $1.2 }; guard sum > 0 else { return }; var x = r.dice.roll() * max(sum, 6); for (p, target, w) in all { x -= w; if x <= 0 { plot(id, p, target, r); return } } }
    @discardableResult func plot(_ id: BodyID, _ p: Plan, _ target: Subject?, isGodmade: Bool = false, _ r: Realm) -> Ref { let e = lore("plot." + p.id)!; if !isGodmade { pay(id, p.cost, r) }; let g = r.found(.plot, e.name, by: id) { $0.text = p.id; $0.parent = r.souls[id]![.kingdom]; $0.target = target; $0.isTouched = isGodmade; $0.middle = r.place(id) ?? .zero }; r.join(id, .plot, g); r.afflict(id, "scheming", for: 0); r.tell(Tiding(.plotted, id, at: r.place(id), word: p.id, subject: .group(g))); return g }
    /// Goes to the quiet end of the village and works on it.
    func ponder(_ id: BodyID, _ r: Realm) -> Pursuit { guard let g = r.souls[id]?[.plot], g != 0, let p = Schemes.plan[r.groups[g]!.text], let at = r.place(id) else { return .done }; let v = r.souls[id]![.village], turn = Float(id.index % 7) + Float(Int(r.time / 6)), spot = middle(v, r) + SIMD2(cos(turn), sin(turn)) * 2.2; if v != 0, simd_distance(at, middle(v, r)) > 6 { go(id, spot, run: false, r) } else if simd_distance(at, spot) > 1 { go(id, spot, run: false, r) } else { r.people.order(id, .stay) }
        r.groups[g]!.numbers["progress", default: 0] += 1 / (p.months * 40); if spent("states.scheme", id, r) > 14 { busy[id] = nil; return .done }; return .going }
    /// A month of plotting: helpers come, somebody may overhear.
    func brew(_ g: Ref, _ r: Realm) { let x = r.groups[g]!; guard let id = x.leader, r.isAlive(id), r.souls[id]?[.plot] == g, let p = Schemes.plan[x.text] else { drop(g, "Whoever had the idea is gone", r); return }
        if !x.isTouched, let law = p.law, !r.isLaw(law) { drop(g, "The law changed", r); return }
        if !isValid(p, x, id, r) { drop(g, "It no longer made sense", r); return }; if r.souls[id]![.food] < 0.2 || r.has(status: "mustered", id) { return }
        let crew = folk(g, r), t = r.stats(id), clan = r.souls[id]![.clan], k = x.parent; var speed = 1 + Double(t[p.help]) / 20 + Double(t[.wits]) / 40 + 0.15 * Double(crew.count - 1); if p.isRite, let at = r.place(id), let i = r.land.index(at) { if let temple = r.part(TownsDomain.self).towns[r.souls[id]![.village]], r.part(TownsDomain.self).find("temple", temple, near: at, r).flatMap({ r.structures[$0] }).map({ simd_distance($0.middle, at) <= 7 }) == true { speed += 0.5 }; speed += Double(r.land[i].blood) / 255 + Double(r.land[i].magic) / 255 }
        if clan != 0, crew.count < 6, r.dice.roll() < 0.3, let h = r.dice.pick((r.members[clan] ?? []).filter { isAdult($0, r) && r.souls[$0]![.plot] == 0 && r.souls[$0]![.kingdom] == k && $0 != r.groups[k]?.leader && $0 != id }), r.regard(h, id) > -0.1 { r.join(h, .plot, g); r.afflict(h, "scheming", for: 0) }
        // The more are in it and the more live around, the likelier it comes out.
        if p.isSecret, let king = ruler(k, r), king != id { let ears = near(r.place(id) ?? .zero, 6, r).filter { $0 != id && !crew.contains($0) && r.souls[$0]?[.kingdom] == k }, wits = ears.prefix(20).map { r.stats($0)[.wits] }.max() ?? 0; var risk = 0.02 + 0.01 * Float(crew.count) + 0.002 * Float(min(20, ears.count)) + wits * 0.002 - t[.stealth] * 0.01; if let v = r.souls[id]?[.village], ways(v, r).contains("gossips") { risk *= 2 }; if !ears.isEmpty, r.dice.roll() < max(0.005, risk) { caught(g, by: ears[0], r); return } }
        r.groups[g]!.numbers["progress", default: 0] += speed / p.months; if num(g, "progress", r) >= 1 { finish(g, p, id, r) } }
    func isValid(_ p: Plan, _ x: Group, _ id: BodyID, _ r: Realm) -> Bool { let k = r.souls[id]![.kingdom]; if k != x.parent || !lives(k, r) { return false }; switch x.target { case let .group(t)?: guard lives(t, r) else { return false }; let y = r.groups[t]!; if p.needsWar { return r.isAtWar(k, y.parent) }; switch p.id { case "war": return k != t && !r.isAtWar(k, t); case "peace": return y.sides.contains { $0.contains(k) }; case "ascend": return r.souls[id]?[.clan] == t && !y.traits.contains("ascended"); case "league": return k != t && y.parent == 0 && r.groups[k]!.parent == 0 && !r.isAtWar(k, t); case "joinleague": return r.groups[k]!.parent == 0; case "endleague": return r.groups[k]!.parent == t; case "rebellion": return r.groups[r.souls[id]![.village]]?.parent == t && r.groups[t]!.seat != r.souls[id]![.village]; case "shield", "brew", "book": return r.souls[id]![.village] == t; default: return true }
        case let .being(o)?: return r.isAlive(o) && ruler(k, r) == o
        default: return p.id != "usurp" } }
    func drop(_ g: Ref, _ why: String, _ r: Realm) { guard lives(g, r) else { return }; for id in r.members[g] ?? [] { r.cure(id, "scheming") }; r.groups[g]!.motto = why; r.end(g); isListed = false }
    /// Somebody heard it through the wall.
    func caught(_ g: Ref, by who: BodyID?, _ r: Realm) { guard let id = r.groups[g]?.leader, let p = Schemes.plan[r.groups[g]!.text] else { return }; let k = r.groups[g]!.parent, king = ruler(k, r), v = r.souls[id]?[.village] ?? 0, name = r.groups[g]!.name, crew = folk(g, r).filter { $0 != id }; drop(g, "Found out by \(called(who, r))", r); if let who { r.tell(Tiding(.discovered, id, by: who, at: r.place(id), word: p.id, subject: .group(k))); r.cheer(who, 0.2, "I heard it through the wall."); r.souls[who]!.renown += 5; if let king { r.feel(king, for: who, 0.3) } }
        r.tell(Tiding(.foiled, id, by: who, at: r.place(id), word: p.id, subject: .group(k))); r.record("\(called(id, r))’s plot “\(name)” was exposed\(who.map { ": \(called($0, r)) heard it through the wall" } ?? "").", 0xB58CFF, at: r.place(id), in: .rulers, of: .group(k))
        guard p.isSecret else { return }; if let king { r.feel(king, for: id, -0.8); r.feel(id, for: king, -0.3) }; if p.id == "lies" { set(k, "shame", r.years, r); r.souls[id]!.renown = max(0, r.souls[id]!.renown - 10); for o in allEnemies(k, r) { grudge(o, against: k, "wrote those letters", r) }; return }
        for h in crew { r.souls[h]!.renown = max(0, r.souls[h]!.renown - 15); r.cheer(h, -0.3, "I only held the ladle."); if let king { r.feel(king, for: h, -0.4) } }
        // Treason: the leader loses his chair, the heir his hopes, and both of them their country.
        guard id != king, ["usurp", "rebellion"].contains(p.id) else { return }; if r.souls[id]?.office == "leader" { r.groups[v]?.leader = nil }
        banish(id, from: k, "They have thrown my trunk after me.", r) }
    /// The idea comes true: first what its entry says, then what it means for kingdoms.
    func finish(_ g: Ref, _ p: Plan, _ id: BodyID, _ r: Realm) { let x = r.groups[g]!, k = x.parent, v = r.souls[id]![.village], e = lore("plot." + p.id)!, at = r.place(id) ?? middle(v, r); let t: Ref = { if case let .group(t)? = x.target { return t }; return 0 }(), there = t != 0 && r.groups[t]?.kind == .village ? middle(t, r) : at
        let onto: [BodyID] = switch p.onto { case .nobody: []; case .theirs: folk(t, r); case .theirSoldiers: allEnemies(k, r).flatMap { armies(of: $0, r) }.flatMap { folk($0, r) }; case .ours: folk(v, r); case .ourSoldiers: armies(of: k, r).flatMap { folk($0, r) } }
        if p.onto == .nobody { for th in e.ending { r.act(th, Moment(me: id, other: nil, at: there, key: e.key)) } } else { for o in onto { for th in e.ending { r.act(th, Moment(me: o, other: id, at: r.place(o) ?? there, key: e.key)) } } }
        r.souls[id]!.experience += 6; r.groups[g]!.numbers["progress"] = 1; drop(g, "It worked", r); r.counts["plots", default: 0] += 1; if p.isRite { rite(p, id, t, at: there, r) }
        switch p.id {
        case "league": befriend(k, t, r); case "joinleague": if let o = kingdoms(of: t, r).first { befriend(k, o, r) }; set(k, "endured", r.years, r); case "endleague": leave(k, r)
        case "war": attack(k, on: t, quarrel(k, t, opinion(of: k, about: t, r), r).kind, r)
        // Whoever is behind asks first, and it costs him something.
        case "rebellion": rebel(v, by: id, r); case "peace": endWar(t, "\(called(id, r)) put an end to it over tea", winner: ahead(t, r), r)
        case "usurp": overthrow(k, by: id, r); case "lies": set(t, "letters", r.years + 8, r); if let l = ruler(t, r), let king = ruler(r.groups[t]!.parent, r) { r.feel(l, for: king, -0.8) }; rebel(t, by: ruler(t, r), r)
        case "culture", "religion", "language": think(up: p.id == "culture" ? .culture : p.id == "religion" ? .religion : .language, by: id, r); if r.souls[id]!.office == "king" { adoptWays(k, of: id, r) }; adoptWays(v, of: id, r)
        case "culturesplit", "languagesplit", "schism": think(up: p.id == "schism" ? .religion : p.id == "culturesplit" ? .culture : .language, by: id, from: t, r); adoptWays(v, of: id, r)
        case "ascend": ascend(t, r); case "book": write(id, v, r); default: break } }
    private func rebel(_ v: Ref, by id: BodyID?, _ r: Realm) { let k = r.groups[v]!.parent; guard lives(k, r), r.groups[k]!.seat != v else { return }; let own = armyOf[v].flatMap { r.members[$0]?.count } ?? 0
        // Others who have had enough come along.
        let more = villages(of: k, r).filter { $0 != v && $0 != r.groups[k]!.seat && num($0, "loyalty", r) < 0 && (armyOf[$0].flatMap { r.members[$0]?.count } ?? 0) <= own + 2 && (isNear(v, $0, r) || r.dice.roll() < 0.4) }; let n = breakAway([v] + more, from: k, by: id, r); guard n != 0 else { return }; partBadly(n, from: k, r); set(k, "shaken", r.years, r); r.tell(Tiding(.rebelled, ruler(n, r), by: ruler(k, r), at: middle(v, r), subject: .group(n))); spread(.rebelled, to: [k], by: false, r); spread(.rebelled, to: [n], by: true, r)
        r.record("\(title(v, r)) rebelled against \(title(k, r))\(more.isEmpty ? "" : ", and \(Wording.list(more.map { title($0, r) })) went along").", 0xE88A3A, at: middle(v, r), in: .wars, of: .group(n)); attack(n, on: k, "rebellion", r) }
    /// Nobody sees who stirred. If the throne goes to somebody else, or if it slips out years later, the family wants a word.
    private func overthrow(_ k: Ref, by id: BodyID, _ r: Realm) { guard let king = ruler(k, r), let s = r.souls[king] else { return }; nameHeir(k, r); let h = r.groups[k]!.heir
        r.record("King \(called(king, r)) of \(title(k, r)) did not get up from his soup.", 0xD1493F, at: r.place(king), in: .rulers, of: .group(k)); r.harm(king, 99_999, .sickness)
        for (n, x) in [("soup", r.years), ("soup.i", Double(id.index)), ("soup.g", Double(id.generation)), ("soup.clan", Double(s[.clan])), ("soup.family", Double(s[.family]))] { set(k, n, x, r) }
        if h == id || r.dice.roll() < 0.6 { r.groups[k]!.leader = nil; crown(id, k, r, "steps over the soup and is crowned") } else { unmask(k, r) } }

    // MARK: Rites
    /// Doors open, clouds gather. Disasters are carried out by whoever owns them, on hearing the word.
    func rite(_ p: Plan, _ id: BodyID, _ t: Ref, at: SIMD2<Float>, _ r: Realm) { let k = r.souls[id]![.kingdom], v = r.souls[id]![.village], home = middle(v, r), f = r.souls[id]![.religion]; r.tell(Tiding(.rite, id, at: at, amount: 1, radius: 8, word: Self.words[p.id] ?? p.id, subject: .group(t))); r.counts["rites", default: 0] += 1; if f != 0 { r.groups[f]!.numbers["rites", default: 0] += 1 }
        if let (kind, n) = Self.summoned[p.id] { for i in 0..<n { let a = Float(i) / Float(n) * 2 * .pi, spot = home + SIMD2(cos(a), sin(a)) * 3; guard r.people.footing(near: spot) != nil, let b = r.create(kind, at: spot) else { continue }; r.join(b, .kingdom, k); if let a = armyOf[v], lives(a, r) { r.join(b, .army, a) } } }
        if p.id == "harvest" { var left = min(24, 90 - r.souls.values.filter { $0.species == "walkingTree" }.count); for i in r.land.owner.indices where left > 0 && r.land.owner[i] == t && [.tree, .bush, .wheat, .fruit].contains(r.land[i].growth) { if let b = r.create("walkingTree", at: r.land.middle(i)) { r.land.edit(i) { $0.growth = .none }; r.join(b, .kingdom, k); left -= 1 } } }
        if r.isLaw("states.terra"), f != 0, let b = r.groups[f]!.traits.sorted().compactMap({ Customs.terra[$0] }).first, let i = r.land.index(at) { var left = 30; for j in r.land.owner.indices where left > 0 && simd_distance(r.land.middle(j), r.land.middle(i)) < 4 && !r.land[j].soil.isSea { r.land.edit(j) { $0.biome = b }; left -= 1 } }
        let effect: String = switch p.id {
        case "mad": "spread madness in \(title(t, r))"
        case "slow": "slowed the enemy soldiers"
        case "lies": "sowed distrust in \(title(t, r))"
        case "quake": "called down an earthquake on \(title(t, r))"
        case "embers": "called down a shower of embers on \(title(t, r))"
        case "meteor": "called down a meteor on \(title(t, r))"
        case "storm", "thunder": "summoned a storm over \(title(t, r))"
        case "edges": "called for edgelings to defend \(title(v, r))"
        case "demons": "called for emberlings to defend \(title(v, r))"
        case "bones": "called for skeletons to defend \(title(v, r))"
        case "harvest": "called the trees of \(title(t, r)) to arms"
        case "shield": "cast a shield over the soldiers of \(title(k, r))"
        case "brew": "gave the people of \(title(v, r)) a potion of speed"
        case "ascend": "blessed House \(title(t, r))"
        default: "performed the rite of \(lore("plot." + p.id)!.name)"
        }
        r.record("\(called(id, r)) \(effect).", 0xB58CFF, at: at, in: .beliefs, of: f == 0 ? .being(id) : .group(f)) }
    private func ascend(_ c: Ref, _ r: Realm) { for t in Lore.all(.clan).filter({ $0.tags.contains(.cursed) }).map(\.id) { r.setTrait(c, t, false) }; r.setTrait(c, "ascended", true); for id in folk(c, r) { r.gain(id, "sparkgift"); r.renew(id); r.cheer(id, 0.8, "I have been improved.") }; r.record("The house of \(title(c, r)) shed its curses and gained the gift of magic.", 0xF3CF55, in: .houses, of: .group(c)) }
}
