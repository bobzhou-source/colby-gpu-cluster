import Foundation
import simd
import VoxelEngine
import WorldSim

extension StatesDomain {
    // Related peoples share founding traditions, not a technology lock. Branches inherit their parent's ways instead.
    private static let traditions: [(culture: [String], clan: String, language: String, faith: String)] = [
        (["roads"], "goodpress", "openwords", "onetable"),
        (["packedhomes", "loadtest"], "fightsense", "singsong", "loudfaith"),
        (["gardens", "deeproots"], "greenblood", "singsong", "spell.seedlings"),
        (["strictgrid", "lookouts", "armourers"], "ironwill", "neatgrammar", "ashblessed"),
        (["scattered", "deeproots"], "mendingflesh", "finehand", "spell.grass"),
        (["oneporteach"], "seablood", "openwords", "deepfaith"),
        (["honeycomb"], "stonefists", "strictspelling", "orderly"),
        (["moonsteps"], "sparkblood", "hymnletters", "openeyes"),
        (["bookworms"], "silverwords", "pageturners", "openeyes"),
        (["openhouse"], "borngood", "elegantwords", "onetable"),
        (["earlyboot"], "secondwind", "singsong", "loudfaith"),
        (["maze"], "goodpress", "finehand", "spell.cure"),
        (["lookouts"], "weatherproof", "oldrunes", "ashblessed"),
        (["diamond"], "ironwill", "neatgrammar", "orderly"),
        (["gossips"], "silverwords", "brightwords", "onetable"),
        (["broadclaims"], "bigbones", "openwords", "rite.harvest")
    ]
    func foundingTraits(_ species: String, _ kind: GroupKind) -> Set<String> {
        if let defaults = Lore.species[species]?.customs[kind] { return Set(defaults) }
        let seed = Self.traditions[Naming.people(species).sounds]
        switch kind {
        case .culture: return Set(seed.culture)
        case .clan: return [seed.clan]
        case .language: return [seed.language]
        case .religion: return [seed.faith]
        default: return []
        }
    }

    // Leave events can follow a second move in the same step. Respect the new appointment.
    func departed(_ id: BodyID, _ g: Ref, _ r: Realm) {
        guard r.isAlive(id), let s = r.souls[id], let kind = r.groups[g]?.kind, s[kind] != g else { return }
        switch kind {
        case .army:
            foes[id] = nil
            if s[.army] == 0 { demob(id, r) }
            else if s.office == "captain", r.groups[s[.army]]?.leader != id { office(id, "", r) }
        case .village:
            if s.trialCase != nil { justiceDeparted(id, g, r) }
            if let h = r.structures[s.home], h.group == g {
                r.structures[h.id]?.residents.removeAll { $0 == id }; r.souls[id]?.home = 0
            }
            if s[.army] != 0, r.groups[s[.army]]?.seat == g { r.join(id, .army, 0); demob(id, r) }
            if s.office == "leader", r.groups[s[.village]]?.leader != id { office(id, "", r) }
            if s[.village] == 0, s.office != "king" {
                if s.office == "priest" { office(id, "", r) }
                if s[.kingdom] == r.groups[g]?.parent { r.join(id, .kingdom, 0) }
                if !s.job.isEmpty { r.souls[id]?.job = ""; r.renew(id) }
            }
        case .kingdom:
            if r.groups[g]?.heir == id { r.groups[g]?.heir = nil; set(g, "heirByGod", nil, r) }
            if s.office == "heir", r.groups[s[.kingdom]]?.heir != id { office(id, "", r) }
            if s.office == "king", r.groups[s[.kingdom]]?.leader != id { office(id, "", r) }
        case .clan:
            if s.office == "chief", r.groups[s[.clan]]?.leader != id { office(id, "", r) }
            if s[.clan] == 0, r.has(id, "sparkgift") { r.lose(id, "sparkgift") }
        case .religion: if s.office == "priest", s[.religion] == 0 { office(id, "", r) }
        case .plot: if s[.plot] == 0 { r.cure(id, "scheming") }
        default: break
        }
    }

    // Written once: copies still remember the old ruler and the village as it was then.
    func excerpt(_ kind: String, _ s: Soul, _ v: Ref, _ r: Realm) -> String {
        let town = title(v, r), king = called(ruler(s[.kingdom], r), r)
        let n = r.members[v]?.count ?? 0, meals = r.part(TownsDomain.self).food(v, r)
        switch kind {
        case "family": return "There were \(r.members[s[.family]]?.count ?? 1) of us at the table in \(town). We still left a chair for the cat."
        case "romance": return "Every evening in \(town) I took the long way home. One evening there were two of us."
        case "friendship": return "I arrived in \(town) with one cup. By nightfall I needed two."
        case "secrets": return "I have seen the inside of the crown of \(king). There is a small label saying Front."
        case "fable": return "A kettle came to \(town) and asked to be king. It was the only candidate who could whistle."
        case "warbook": return "We had \(soldiers(s[.kingdom], r)) soldiers when I wrote this. Count again before crossing the bridge."
        case "economics": return "The store in \(town) held \(meals) meals. The smell alone was worth a copper."
        case "governance": return "When \(king) asked for a list of urgent business, \(town) sent a leaking bucket."
        case "diplomacy": return "At the court of \(king) I learnt to say perhaps. It bought us a whole winter."
        case "sums": return "Divide \(meals) meals among \(n) neighbours. Now do it again with a hungry visitor."
        case "beasts": return "Not one of the snails of \(town) would sit still for a portrait. I had expected better."
        default: return "In year \(Int(r.years)), \(town) had \(n) people. Ask any of them and you will get a different history."
        }
    }

    func absorbVillage(_ a: Ref, into b: Ref, _ r: Realm) {
        let old = r.groups[a]!.parent, new = r.groups[b]!.parent
        if old != new, lives(new, r) { move(a, to: new, r) }
        if let army = armyOf[a], lives(army, r) { r.end(army) }
        for id in r.members[a] ?? [] { r.join(id, .village, b); sync(id, r) }
        for i in r.land.owner.indices where r.land.owner[i] == a { r.land.owner[i] = b }
        for (id, x) in r.structures where x.group == a { r.heed(.structure(id)); r.structures[id]?.group = b }
        for book in books(in: a, r) { r.heed(.group(book)); r.groups[book]?.parent = b }
        let stock = r.groups[a]!.goods, coins = r.groups[a]!.money
        for (good, count) in stock { r.groups[b]?.goods[good, default: 0] += count }
        r.groups[b]?.money += coins; if r.groups[a] != nil { r.groups[a]!.goods = [:] }; r.groups[a]?.money = 0
        r.end(a); list(r)
        if lives(old, r) {
            if villages(of: old, r).isEmpty { fall(old, r) }
            else if r.groups[old]?.seat == a { r.groups[old]?.seat = b }
        }
        r.part(TownsDomain.self).rezone(r)
    }

    func installHeir(_ id: BodyID?, in k: Ref, _ r: Realm) -> String? {
        guard r.groups[k]?.kind == .kingdom else { return "Only kingdoms have heirs" }
        if let id {
            guard r.isAlive(id) else { return "Is dead" }
            guard r.souls[id]?.isCivicFree == true else { return "Not free to take office" }
            guard r.souls[id]?.office != "king" else { return "Is king already" }
            let seat = r.groups[k]!.seat
            if r.souls[id]?[.kingdom] != k {
                guard lives(seat, r) else { return "There is no capital to move to" }
                r.join(id, .village, seat); sync(id, r)
            }
        }
        if let h = r.groups[k]?.heir, r.souls[h]?.office == "heir" { office(h, "", r) }
        set(k, "heirByGod", id == nil ? nil : 1, r)
        r.groups[k]?.heir = id
        if let id {
            r.heed(.being(id))
            if r.souls[id]?.office == "" { office(id, "heir", r) }
        } else {
            let next = heir(of: k, r); r.groups[k]?.heir = next
        }
        return nil
    }

    func embark(_ army: Ref, _ men: [BodyID], from v: Ref, to spot: SIMD2<Float>, _ r: Realm) -> Bool {
        let towns = r.part(TownsDomain.self)
        let home = coast(v, r)
        let shoreParty = men.filter { id in
            guard let p = r.place(id), let i = r.land.index(p), i < shore.count else { return false }
            return shore[i] == home && !towns.awaitingPassage(id)
        }
        if !shoreParty.isEmpty { _ = towns.ferry(shoreParty, from: v, to: spot, r) }
        guard towns.journeys.contains(where: { !$0.isSettling && $0.from == v && !$0.hasLanded }) else { return false }
        waitingForShip.insert(army); waiting.remove(army); return true
    }
}

extension TownsDomain {
    func awaitingPassage(_ id: BodyID) -> Bool { journeys.contains { !$0.hasLanded && $0.people.contains(id) } }

    func hasPassage(from v: Ref, to p: SIMD2<Float>, _ r: Realm) -> Bool {
        guard let t = towns[v] else { return false }
        for b in t.boats {
            guard let x = r.structures[b], x.kind == "ferryBoat", x.health > 0, let i = r.land.index(x.middle) else { continue }
            let map = charted(r)
            if landing(p, map: map, sea: map.sea[i], r) != nil { return true }
        }
        return false
    }

    func welcomes(_ s: Soul, to v: Ref, among residents: [BodyID], _ r: Realm, id: BodyID? = nil) -> Bool {
        reception(s, to: v, among: residents, r, id: id).welcome
    }

    /// Looking for a home does not itself leave a memory or change village practice.
    func reception(_ s: Soul, to v: Ref, among residents: [BodyID], _ r: Realm, id: BodyID?) -> (welcome: Bool, sponsor: BodyID?) {
        if let id, let k = r.groups[v]?.parent, r.part(StatesDomain.self).isDisgraced(id, in: k, r) { return (false, nil) }
        guard let first = residents.first, let local = r.souls[first] else { return (true, nil) }
        let ways = r.part(StatesDomain.self).ways(v, r)
        let same = s.species == local.species && (!ways.contains("closedhouse") || s[.culture] == local[.culture])
        let door: Float = ways.contains("openhouse") ? 0.5 : same ? 0.4 : ways.contains("closedhouse") ? -0.45 : s.traits.contains("generous") ? 0.25 : -0.3
        let host = r.groups[v]?.leader.flatMap { canSpeak($0, in: v, r) ? $0 : nil } ?? residents.first { canSpeak($0, in: v, r) }
        let welcome = host.map { r.civicResolve($0, toward: id) } ?? 0
        let custom = door + r.civicPressure(.hospitality, in: v)
        if custom + welcome > 0 { return (true, nil) }
        guard let guest = id else { return (false, nil) }
        // A former guest can speak for somebody the village would otherwise turn away.
        let states = r.part(StatesDomain.self)
        let sponsor = residents.first { id in
            guard let s = r.souls[id], let meal = states.onceAGuest(s), canSpeak(id, in: v, r) else { return false }
            return custom + r.civicResolve(id, toward: guest) + (meal.other == guest ? 0.8 : 0.5) > 0
        }
        return (sponsor != nil, sponsor)
    }

    private func canSpeak(_ id: BodyID, in v: Ref, _ r: Realm) -> Bool {
        guard r.souls[id]?[.village] == v, r.canAct(id), !r.has(status: "silenced", id),
              let p = r.place(id), let center = r.groups[v]?.middle else { return false }
        return simd_distance_squared(p, center) <= 14 * 14
    }

    func canTrade(_ v: Ref, _ o: Ref, _ r: Realm) -> Bool {
        guard r.isLaw("towns.trade"), let a = r.groups[v], let b = r.groups[o], a.ended == nil, b.ended == nil else { return false }
        return !r.isAtWar(a.parent, b.parent)
    }

    func protectedRoof(_ x: Structure, _ r: Realm) -> Bool {
        guard isMine(x), let f = r.groups[x.group]?.numbers["religion"], let faith = r.groups[Ref(f)], faith.ended == nil else { return false }
        return faith.traits.contains("ashblessed")
    }
}

// MARK: Who decides, and out of whose purse
extension StatesDomain {
    /// Seconds somebody has been at this without a break. Whoever did something else in between starts again.
    func spent(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Double {
        if let b = busy[id], b.urge == urge, r.time - b.seen <= max(3, lap * 3) {
            busy[id]!.seen = r.time
            return r.time - b.since
        }
        busy[id] = (urge, r.time, r.time)
        return 0
    }

    /// Whoever holds the pen while the king is too small to hold it.
    func regent(of k: Ref, _ r: Realm) -> BodyID? {
        guard let n = r.groups[k]?.numbers, let i = n["regent.i"], let g = n["regent.g"] else { return nil }
        guard let king = ruler(k, r), r.souls[king]?.isGrown == false, n["regent.for"] == Double(king.index) else { return nil }
        let id = BodyID(index: UInt32(i), generation: UInt32(g))
        return isAdult(id, r) && r.souls[id]?.isCivicFree == true && r.souls[id]?[.kingdom] == k ? id : nil
    }
    func boss(_ k: Ref, _ r: Realm) -> BodyID? { regent(of: k, r) ?? ruler(k, r) }

    /// A child on the throne gets a grown-up beside it: the other parent, the eldest of the house, or the best head in the capital.
    func mindRegent(_ k: Ref, _ r: Realm) {
        guard let king = ruler(k, r), let s = r.souls[king] else { return }
        if s.isGrown {
            guard let was = r.groups[k]!.numbers["regent.for"] else { return }
            for key in ["regent.i", "regent.g", "regent.for"] { set(k, key, nil, r) }
            if was == Double(king.index) {
                r.record("King \(s.name) of \(title(k, r)) can see over the table now, and has asked for the pen back.", 0xF3CF55, at: r.place(king), in: .rulers, of: .group(k))
            }
            return
        }
        guard regent(of: k, r) == nil else { return }
        func may(_ id: BodyID) -> Bool { isAdult(id, r) && r.souls[id]?.isCivicFree == true && thinks(id, r) && r.souls[id]?[.kingdom] == k && !isDisgraced(id, in: k, r) }
        let house = s[.clan] == 0 ? [] : (r.members[s[.clan]] ?? []).filter(may)
        let eldest = house.min { (r.souls[$0]!.born, $0) < (r.souls[$1]!.born, $1) }
        guard let id = [s.mother, s.father].compactMap({ $0 }).first(where: may) ?? eldest ?? merit(adults(r.groups[k]!.seat, r).filter(may), r) else { return }
        set(k, "regent.i", Double(id.index), r); set(k, "regent.g", Double(id.generation), r); set(k, "regent.for", Double(king.index), r)
        r.cheer(id, 0.1, "I hold the pen. He holds the biscuit.")
        // That a child is king is news once. Who holds the pen this year is for the book of the kingdom.
        let holder = called(id, r), isNews = r.groups[k]!.numbers["regency"] != Double(king.index); set(k, "regency", Double(king.index), r)
        r.record(holder == s.name ? "One \(holder) rules \(title(k, r)) until the other, King \(s.name), can see over the table." : "\(holder) rules \(title(k, r)) until King \(s.name) can see over the table.", 0xF3CF55, at: r.place(king), in: .rulers, of: .group(k), as: isNews ? .world : .own)
    }

    func isGreedy(_ id: BodyID, _ r: Realm) -> Bool { r.souls[id]?.traits.contains("greedy") == true || r.has(id, tag: .thief) }
    func isKind(_ id: BodyID, _ r: Realm) -> Bool { !isGreedy(id, r) && (r.souls[id]?.traits.contains("generous") == true || r.has(id, tag: .kind)) }

    /// The public purse somebody may reach into: the king's treasury, the leader's village chest.
    private func chest(of id: BodyID, _ r: Realm) -> Ref {
        guard let s = r.souls[id] else { return 0 }
        if s.office == "king" || regent(of: s[.kingdom], r) == id { return s[.kingdom] }
        return s.office == "leader" ? s[.village] : 0
    }
    func means(_ id: BodyID, _ r: Realm) -> Int { (r.souls[id]?.money ?? 0) + (r.groups[chest(of: id, r)]?.money ?? 0) }
    func pay(_ id: BodyID, _ n: Int, _ r: Realm) {
        let g = chest(of: id, r), shared = min(n, max(0, r.groups[g]?.money ?? 0))
        if shared > 0 { r.groups[g]!.money -= shared }
        r.souls[id]!.money -= n - shared
    }
    /// What is left of `n` coins once the hand that holds them has taken its own.
    func skim(_ n: Int, by id: BodyID, _ r: Realm) -> Int {
        guard n > 0, r.souls[id] != nil else { return n }
        let own = Int(Double(n) * (isGreedy(id, r) ? 0.5 : isKind(id, r) ? 0 : 0.15))
        r.souls[id]!.money += own
        return n - own
    }
    /// Once a year: two coins a head, from the village chest, then from the crown's.
    func payArmy(_ v: Ref, _ k: Ref, _ r: Realm) {
        guard let a = armyOf[v], lives(a, r) else { return }
        let king = ruler(k, r)
        for id in folk(a, r) {
            guard let g = [v, k].first(where: { r.groups[$0]!.money >= 2 }) else {
                r.cheer(id, -0.1, "Paid in soup again.")
                if let king { r.feel(id, for: king, -0.05) }
                continue
            }
            r.groups[g]!.money -= 2
            r.souls[id]!.money += 2
        }
    }
}

// MARK: Camps, and villages that changed hands
extension StatesDomain {
    /// A handful of people round a fire. They need somebody who decides where the fire goes, not a crown.
    func isCamp(_ v: Ref, _ r: Realm) -> Bool {
        var n = 0
        for id in r.members[v] ?? [] where isAdult(id, r) && thinks(id, r) { n += 1; if n >= 6 { return false } }
        return true
    }
    func camp(_ v: Ref, _ r: Realm) {
        let grown = adults(v, r).filter { r.souls[$0]!.isCivicFree && thinks($0, r) }
        // Whoever lit the first fire is in charge already, as long as he still sits at it.
        var founder = ruler(v, r)
        if let lead = founder, !grown.contains(lead) {
            if r.souls[lead]?.office == "leader", r.souls[lead]?[.village] == v { office(lead, "", r) }
            r.groups[v]!.leader = nil; founder = nil
        }
        if let lead = founder, ["leader", "king"].contains(r.souls[lead]!.office) { return }
        guard grown.count >= 3 else { return }
        let skill = { (id: BodyID) -> Float in let s = r.stats(id); return s[.stewardship] + s[.diplomacy] }
        guard let id = founder ?? grown.filter({ r.souls[$0]!.office.isEmpty }).max(by: { (skill($0), -r.souls[$0]!.born, $1) < (skill($1), -r.souls[$1]!.born, $0) }) else { return }
        let isFirst = r.groups[v]!.numbers["led"] == nil
        r.groups[v]!.leader = id; office(id, "leader", r); set(v, "led", r.years, r)
        if isFirst { r.record("\(called(id, r)) decides where the fire goes in \(title(v, r)). Nobody has said “king” yet.", 0xE8C79A, at: middle(v, r), in: .places, of: .group(v), as: .first("chief")) }
    }
    /// A new village: a daughter of its kingdom, the new seat of a king without one, a camp, or a kingdom at once.
    func arrive(_ v: Ref, byYou: Bool, _ r: Realm) {
        if r.groups[v]!.parent != 0 { settle(v, r); return }
        if let king = folk(v, r).first(where: { id in r.souls[id]!.office == "king" && lives(r.souls[id]![.kingdom], r) && villages(of: r.souls[id]![.kingdom], r).isEmpty }) {
            let k = r.souls[king]![.kingdom]
            r.groups[v]!.parent = k; r.groups[k]!.seat = v; set(k, "exiled", nil, r)
            if r.groups[v]!.leader == king { r.groups[v]!.leader = nil }
            settle(v, r)
            r.record("King \(called(king, r)) has a village again: \(title(v, r)). \(title(k, r)) is back on the map.", 0xF3CF55, at: middle(v, r), in: .rulers, of: .group(k))
            return
        }
        if byYou || !isCamp(v, r) { newKingdom(v, r) }
    }

    /// How much it still hurts to have been taken, 0 to 1.
    func soreness(_ v: Ref, _ r: Realm) -> Float {
        guard let n = r.groups[v]?.numbers else { return 0 }
        if let wound = n["wound"] { return Float(max(0, min(1, wound))) }
        guard let taken = n["taken"] else { return 0 }
        return Float(max(0, 1 - (r.years - taken) / 25))
    }
    /// Taken by force or handed over after a war. True if it only came home.
    @discardableResult func occupy(_ v: Ref, to: Ref, wound: Double = 1, _ r: Realm) -> Bool {
        let old = r.groups[v]!.parent, home = Ref(num(v, "home", r)), own = lives(home, r) ? home : old, isOld = Ref(num(old, "mother", r)) == to
        move(v, to: to, r)
        if own == to {
            set(to, "grudge.hold \(title(v, r)), which was ours.\(old)", nil, r)
            for id in adults(v, r) { r.cheer(id, 0.4, "We are home again.") }
            return true
        }
        set(v, "taken", r.years, r); set(v, "wound", isOld ? min(wound, 0.4) : wound, r); set(v, "home", Double(own), r); set(v, "joined", nil, r)
        if let king = ruler(to, r) {
            for id in adults(v, r) { r.feel(id, for: king, id == r.groups[v]!.leader ? -0.4 : -0.25) }
        }
        grudge(old, against: to, "hold \(title(v, r)), which was ours", r)
        return false
    }
    /// Once a month. Being taken is forgotten in a generation or two; peace, bread, low taxes and a shared hymn are quicker.
    func mend(_ v: Ref, _ k: Ref, _ r: Realm) {
        if let n = r.groups[v]!.numbers["ruins"] { if n >= 2 { set(v, "stricken", r.years, r) }; set(v, "ruins", nil, r) }
        guard r.groups[v]!.numbers["taken"] != nil || r.groups[v]!.numbers["wound"] != nil else { return }
        let sore = Double(soreness(v, r)), x = r.groups[v]!
        guard x.numbers["famine"] == nil else { set(v, "wound", sore, r); return }
        let faith = official(.religion, of: v, r)
        var care = 1.0
        if allEnemies(k, r).isEmpty { care += 1 }
        if faith != 0, faith == official(.religion, of: k, r) { care += 1 }
        if let t = x.numbers["helped"], r.years - t < 10 { care += 1 }
        if tax(k, r) < 0.4 { care += 1 }
        let left = sore - care / 480
        guard left <= 0 else { set(v, "wound", left, r); return }
        for key in ["taken", "wound", "home"] { set(v, key, nil, r) }
        r.record("\(title(v, r)) has stopped counting the years since it was taken. Somebody even waved at a tax collector.", 0x9FD8CB, at: middle(v, r), in: .places, of: .group(v))
    }
    /// A king without a village sits at a friend's table, and listens for a village that wants him back.
    func exile(_ k: Ref, _ r: Realm) {
        guard let king = ruler(k, r) else { return }
        if r.souls[king]![.village] == 0 {
            let table = standings(r), hosts = all(.kingdom).filter { $0 != k && lives(r.groups[$0]!.seat, r) && !r.isAtWar($0, k) && feeling($0, k, r, table) > -10 }
            if let host = hosts.max(by: { (feeling($0, k, r, table), $1) < (feeling($1, k, r, table), $0) }) {
                let seat = r.groups[host]!.seat; r.join(king, .village, seat)
                r.record("King \(called(king, r)) of \(title(k, r)) has moved in with \(title(host, r)). He brought the crown and no pyjamas.", 0xE8C79A, at: middle(seat, r), in: .rulers, of: .group(k))
            }
        }
        guard r.isLaw("states.rebellions") else { return }
        let loyal = all(.village).filter { v in let o = r.groups[v]!.parent; return o != k && lives(o, r) && r.groups[o]!.seat != v && Ref(num(v, "home", r)) == k && soreness(v, r) > 0.3 && num(v, "loyalty", r) < 0 }
        guard !loyal.isEmpty, r.dice.roll() < 0.08, let v = loyal.min(by: { (num($0, "loyalty", r), $0) < (num($1, "loyalty", r), $1) }) else { return }
        let holder = r.groups[v]!.parent
        move(v, to: k, r); r.groups[k]!.seat = v; set(k, "exiled", nil, r); r.join(king, .village, v)
        for id in adults(v, r) { r.cheer(id, 0.3, "We are home again.") }
        r.record("\(title(v, r)) opened the back door to its old king. \(called(king, r)) of \(title(k, r)) has a throne again, or at least a chair.", 0xE88A3A, at: middle(v, r), in: .rulers, of: .group(k))
        grudge(holder, against: k, "hold \(title(v, r)), which was ours", r)
        attack(k, on: holder, "revenge", r)
    }
}

// MARK: Grudges, and who is known for what
extension StatesDomain {
    static let envy = "Their store is full and ours is not"
    /// What an old wrong weighs on the day it happens.
    func sting(_ what: String) -> Float {
        if what.hasPrefix("hold ") { return -26 }
        switch what {
        case "killed our king": return -40
        case "called the sky down on us", "put a voice in our heads": return -30
        case "walked out on us": return -22
        case "shot one of ours": return -10
        default: return -18
        }
    }
    func partBadly(_ n: Ref, from k: Ref, _ r: Realm) {
        grudge(k, against: n, "walked out on us", r); grudge(n, against: k, "never listened to us", r)
    }
    /// Old wrongs between two kingdoms grow older by this many years.
    func soften(_ a: Ref, _ b: Ref, _ years: Double, _ r: Realm) {
        for (x, y) in [(a, b), (b, a)] {
            guard let n = r.groups[x]?.numbers else { continue }
            for (key, year) in n where key.hasPrefix("grudge.") && key.hasSuffix(".\(y)") {
                set(x, key, r.years - year + years >= 20 ? nil : year - years, r)
            }
        }
    }
    /// Two people found each other across a border.
    func across(_ a: BodyID, _ b: BodyID, _ e: Event, _ r: Realm) {
        guard let s = r.souls[a], let t = r.souls[b] else { return }
        let k = s[.kingdom], o = t[.kingdom]; guard k != o, lives(k, r), lives(o, r) else { return }
        func isRoyal(_ x: Soul, _ g: Ref) -> Bool {
            if ["king", "heir"].contains(x.office) { return true }
            guard let king = ruler(g, r) else { return false }
            return x.mother == king || x.father == king
        }
        guard isRoyal(s, k) || isRoyal(t, o) else { soften(k, o, e == .fellInLove ? 2 : 0.5, r); return }
        guard r.years - (r.groups[k]!.numbers["wed.\(o)"] ?? -99) >= 1 else { return }
        set(k, "wed.\(o)", r.years, r); set(o, "wed.\(k)", r.years, r); soften(k, o, 8, r)
        r.record("\(s.name) of \(title(k, r)) and \(t.name) of \(title(o, r)) cannot be kept apart. Two courts are practising their smiles.", 0xF2A6C0, at: r.place(a), in: .houses, of: .group(k))
    }

    /// The key under which a kingdom keeps the face of a traitor.
    func mark(_ id: BodyID) -> String { "out.\(id.index).\(id.generation)" }
    func isDisgraced(_ id: BodyID, in k: Ref, _ r: Realm) -> Bool { r.groups[k]?.numbers[mark(id)] != nil }
    /// Out of office, out of the gate, and the gate remembers the face.
    func banish(_ id: BodyID, from k: Ref, _ thought: String, _ r: Realm) {
        guard lives(k, r), r.isAlive(id) else { return }
        let at = r.place(id), v = r.souls[id]![.village]
        set(k, mark(id), r.years, r)
        if r.groups[k]!.heir == id { r.groups[k]!.heir = nil; set(k, "heirByGod", nil, r) }
        if r.groups[v]?.leader == id { r.groups[v]!.leader = nil }
        office(id, "", r); r.join(id, .army, 0); r.join(id, .kingdom, 0); r.join(id, .village, 0)
        r.cheer(id, -0.6, thought)
        r.remember(id, "Was shown out of \(title(k, r)) with one bag", about: ruler(k, r), at: at, weight: 1)
        r.record("\(called(id, r)) was shown out of \(title(k, r)) with one bag. The gate knows the face now.", 0xE8C79A, at: at, in: .rulers, of: .being(id))
    }
    /// It comes out who cooked the last king's soup.
    func unmask(_ k: Ref, _ r: Realm) {
        guard let n = r.groups[k]?.numbers, let i = n["soup.i"], let g = n["soup.g"] else { return }
        let id = BodyID(index: UInt32(i), generation: UInt32(g)), groups = Set([Ref(n["soup.clan"] ?? 0), Ref(n["soup.family"] ?? 0)]).subtracting([0])
        for key in ["soup", "soup.i", "soup.g", "soup.clan", "soup.family"] { set(k, key, nil, r) }
        guard r.isAlive(id) else { return }
        for x in Set(groups.flatMap { folk($0, r) }).sorted() where x != id { r.feel(x, for: id, -0.9); r.cheer(x, -0.3, "So it was never the mushrooms.") }
        r.souls[id]!.renown = max(0, r.souls[id]!.renown - 40)
        let isKing = ruler(k, r) == id
        r.record("It came out who cooked the last king’s soup in \(title(k, r)): \(isKing ? "King " : "")\(called(id, r)).\(isKing ? " Dinner at court is very quiet." : "")", 0xD1493F, at: r.place(id), in: .rulers, of: .group(k))
        if isKing { set(k, "tainted", r.years, r) } else { banish(id, from: k, "I only wanted to add some salt.", r) }
    }
}

// MARK: Why they march, and what it gets them
extension StatesDomain {
    /// The reason that weighs most, if it is one to march for. Who lives where is nobody's fault.
    func quarrel(_ a: Ref, _ b: Ref, _ why: [Reason], _ r: Realm) -> (kind: String, text: String?) {
        let circumstances: Set<String> = ["We are at war", "They live right behind the fence", "They live far away", "They are the strongest of all"]
        guard let worst = why.filter({ $0.weight <= -8 && !circumstances.contains($0.text) }).min(by: { ($0.weight, $0.text) < ($1.weight, $1.text) }) else { return ("conquest", nil) }
        if worst.text == Self.envy { return ("hunger", worst.text) }
        if worst.text == "They hear the wrong hum", let king = boss(a, r), r.souls[king]![.belief] > 0.6 { return ("faith", worst.text) }
        let old = r.groups[a]?.numbers.keys.contains { $0.hasPrefix("grudge.") && $0.hasSuffix(".\(b)") && "They \($0.dropFirst(7).dropLast("\(b)".count + 1))" == worst.text } ?? false
        return (old ? "revenge" : "conquest", worst.text)
    }
    /// Who is clearly winning: villages taken, enemies dead, soldiers left. Nil: nobody is.
    func ahead(_ w: Ref, _ r: Realm) -> Int? {
        guard let sides = r.groups[w]?.sides, sides.count == 2 else { return nil }
        func score(_ i: Int) -> Double { num(w, "won\(i)", r) * 8 + num(w, "dead\(1 - i)", r) + Double(sides[i].reduce(0) { $0 + soldiers($1, r) }) / 2 }
        let a = score(0), b = score(1); guard abs(a - b) >= 6, max(a, b) >= 1.5 * min(a, b) else { return nil }
        return a > b ? 0 : 1
    }
    /// What the loser signs, according to what it was about. Side 0 began it.
    func terms(_ w: Ref, winner: Int, _ r: Realm) -> String? {
        let x = r.groups[w]!; guard x.sides.count == 2, x.sides.indices.contains(winner) else { return nil }
        for k in x.sides[winner] where lives(k, r) { set(k, "won", r.years, r); if let id = ruler(k, r) { r.souls[id]!.renown += 15 } }
        for k in x.sides[1 - winner] where lives(k, r) { set(k, "lostface", r.years, r); if let id = ruler(k, r) { r.souls[id]!.renown = max(0, r.souls[id]!.renown - 15); r.cheer(id, -0.3, "I will say we came second.") } }
        func seated(_ s: [Ref]) -> Ref? { s.first { lives($0, r) && !villages(of: $0, r).isEmpty } }
        guard !["spite", "whisper"].contains(x.text), let a = seated(x.sides[winner]), let b = seated(x.sides[1 - winner]) else { return nil }
        func tribute() -> String { set(b, "owes.\(a)", r.years + 5, r); return "\(title(b, r)) will be paying for it for five years" }
        let isAttacker = winner == 0
        switch x.text {
        case "rebellion":
            if isAttacker { soften(a, b, 20, r); return "\(title(b, r)) has drawn the new border into its own map" }
            guard Ref(num(b, "mother", r)) == a else { return tribute() }
            let rebel = ruler(b, r); for v in villages(of: b, r) { occupy(v, to: a, wound: 0.4, r) }
            fall(b, r); if let rebel { banish(rebel, from: a, "It was a very good flag, though.", r) }
            return "The villages are back under the old roof"
        case "faith":
            let hymn = official(.religion, of: a, r); guard hymn != 0 else { return tribute() }
            for g in [b, r.groups[b]!.seat] { set(g, "religion", Double(hymn), r) }
            if let id = ruler(b, r), r.souls[id]![.religion] != hymn { change(id, .religion, hymn, by: ruler(a, r), r) }
            return "\(title(b, r)) will hum the right tune from now on"
        case "hunger" where isAttacker:
            let towns = r.part(TownsDomain.self), to = villages(of: a, r).first { r.groups[$0]!.numbers["famine"] != nil } ?? r.groups[a]!.seat
            guard let from = villages(of: b, r).max(by: { (towns.food($0, r), $1) < (towns.food($1, r), $0) }) else { return tribute() }
            let n = haul(towns.food(from, r) / 2, from: from, to: to, r) { $0.isFood }; guard n > 0 else { return tribute() }
            set(b, "owes.\(a)", r.years + 5, r); return "\(n) sacks of food went from \(title(from, r)) to \(title(to, r)), and more will follow"
        case "revenge" where isAttacker:
            soften(a, b, 20, r)
            guard x.regard.values.contains(where: { $0["They killed our king"] != nil }), ruler(b, r) != nil else { return "\(title(b, r)) has apologised in writing. " + tribute() }
            abdicate(b, "handed in his hat, as the peace demanded", r); return "\(title(b, r)) had to hand over its king’s hat"
        case "conquest" where isAttacker:
            let own = villages(of: a, r), seat = r.groups[b]!.seat
            guard let v = villages(of: b, r).filter({ v in v != seat && own.contains { isNear(v, $0, r) } }).min(by: { (num($0, "loyalty", r), $0) < (num($1, "loyalty", r), $1) }) else { return tribute() }
            occupy(v, to: a, wound: 0.6, r); return "\(title(v, r)) goes to \(title(a, r))"
        default: return tribute()
        }
    }
    func owes(_ k: Ref, _ r: Realm) -> Bool { r.groups[k]?.numbers.contains { $0.value > r.years && $0.key.hasPrefix("owes.") } ?? false }
    /// Once a year: a third of the treasury, or sacks if there is none.
    private func payDebts(_ k: Ref, _ r: Realm) {
        let debts = r.groups[k]!.numbers.filter { $0.key.hasPrefix("owes.") }.sorted { $0.key < $1.key }
        for (key, until) in debts {
            guard let o = Ref(key.dropFirst(5)), lives(o, r), !r.isAtWar(k, o) else { set(k, key, nil, r); continue }
            guard until > r.years else {
                set(k, key, nil, r)
                r.record("\(title(k, r)) has paid off the war with \(title(o, r)). The receipt is being framed.", 0x9FD8CB, at: middle(k, r), in: .wars, of: .group(k)); continue
            }
            let have = max(0, r.groups[k]!.money), sum = min(have, max(4, have / 3))
            if sum > 0 { r.groups[k]!.money -= sum; r.groups[o]!.money += sum; continue }
            let to = r.groups[o]!.seat
            guard let v = villages(of: k, r).max(by: { (spare($0, food: true, for: to, r), $1) < (spare($1, food: true, for: to, r), $0) }) else { continue }
            haul(min(10, spare(v, food: true, for: to, r)), from: v, to: to, r, isFair: true) { $0.isFood }
        }
    }
    /// Old enough to hold a spear, well enough and willing to.
    func stands(_ id: BodyID, _ r: Realm) -> Bool {
        guard let t = r.souls[id]?.traits, t.isDisjoint(with: ["coward", "peaceful", "dove"]) else { return false }
        return (r.people.being(id)?.health ?? 0) > 0.5
    }
    /// With nobody to fight, an army goes for the nest that its own villages fear. True while it is at it.
    func clearNest(_ a: Ref, _ men: [BodyID], _ at: SIMD2<Float>, _ r: Realm) -> Bool {
        let ruin = r.part(RuinDomain.self), home = r.groups[a]!.seat; var nest: Ref?
        if case let .structure(s)? = r.groups[a]!.target {
            guard let b = r.structures[s], b.health > 0 else {
                r.groups[a]!.target = nil; r.groups[a]!.text = "Home again, smelling of smoke"; return false
            }
            nest = s
        } else {
            guard men.count >= 3, r.dice.roll() < Float(0.05 * lap) else { return false }
            let own = villages(of: r.groups[a]!.parent, r).filter { simd_distance(middle($0, r), at) < 70 && canReach(home, $0, r) }
            for v in own.sorted(by: { (simd_distance(middle($0, r), at), $0) < (simd_distance(middle($1, r), at), $1) }) {
                guard let s = ruin.menace(for: v, r), let b = r.structures[s] else { continue }
                let name = Lore.find(.landmark, b.kind)?.name ?? b.kind; nest = s
                r.groups[a]!.target = .structure(s); r.groups[a]!.text = "Off to see about the \(name) near \(title(v, r))"
                r.record("\(title(a, r)) set out from \(title(home, r)) to see about the \(name) near \(title(v, r)).", 0xE88A3A, at: at, in: .places, of: .group(a)); break
            }
        }
        guard let nest else { return false }
        let fit = men.filter { (r.people.being($0)?.health ?? 0) >= 0.5 }
        guard fit.count >= 3 else { r.groups[a]!.target = nil; r.groups[a]!.text = "Licking its wounds, and the plates"; return false }
        ruin.send(fit.filter { r.souls[$0]!.urge != "ruin.smash" }, to: nest, r)
        return true
    }
}

// MARK: What a king does with a month
extension StatesDomain {
    private func voice(_ id: BodyID, _ r: Realm) -> String { (r.souls[id]?.office == "king" ? "King " : "") + called(id, r) }
    private func isHungry(_ v: Ref, _ r: Realm) -> Bool { r.groups[v]?.numbers["famine"] != nil }
    /// A famine, or a store that has stood empty for a season: nobody has to starve first.
    private func goesShort(_ v: Ref, _ r: Realm) -> Bool { isHungry(v, r) || r.groups[v]?.numbers["short"].map { r.years - $0 > 0.25 } ?? false }
    private func needsHelp(_ v: Ref, _ r: Realm) -> Bool { goesShort(v, r) || r.groups[v]?.numbers["stricken"].map { r.years - $0 < 0.6 } ?? false }

    /// Taxes, help, feasts, walls, debts and old secrets.
    func reign(_ k: Ref, _ vs: [Ref], _ r: Realm) {
        guard let id = boss(k, r) else { return }
        let isHard = vs.contains { isHungry($0, r) }, foes = allEnemies(k, r)
        levy(k, id, isHard: isHard, r)
        for v in vs where needsHelp(v, r) && r.years - (r.groups[v]!.numbers["helped"] ?? -99) > 0.25 { relieve(v, k, id, r) }
        if !isHard, !isGreedy(id, r) { lendAHand(k, vs, id, r) }
        if !foes.isEmpty {
            fortify(k, vs, foes, id, r)
            for v in vs { packUp(v, k, foes, r) }
            sue(k, id, r); guard lives(k, r) else { return }
        }
        whisper(k, r)
        guard (Int(r.time / Realm.month) + Int(k)) % 12 == 0 else { return }
        payDebts(k, r); forget(k, r)
        if !isHard, foes.isEmpty { feast(k, id, r) }
    }
    /// A greedy hand asks for more, a kind one for less, and in a hungry year most can be talked to.
    private func levy(_ k: Ref, _ id: BodyID, isHard: Bool, _ r: Realm) {
        habit(k, id, r)
        let was = num(k, "levy", r), want = isGreedy(id, r) ? 0.25 : isKind(id, r) ? (isHard ? -0.35 : -0.15) : isHard ? -0.1 : 0
        guard abs(want - was) > 0.01 else { return }
        set(k, "levy", want == 0 ? nil : want, r)
        guard r.groups[k]!.numbers["taxed"] == nil, want != 0, r.years - (r.groups[k]!.numbers["levied"] ?? -99) > 2 else { return }
        set(k, "levied", r.years, r)
        let what: String? = want > was && want > 0 ? "has raised the taxes of \(title(k, r)). The new rate is “yes”." : want < was ? (isHard ? "told the collectors of \(title(k, r)) to stay at home while people are hungry." : "has lowered the taxes of \(title(k, r)). People are biting the coins.") : nil
        if let what { r.record("\(voice(id, r)) \(what)", want > 0 ? 0xE88A3A : 0x9FD8CB, at: middle(k, r), in: .rulers, of: .group(k), as: .first(want > 0 ? "taxes.up" : "taxes.down")) }
    }

    /// Five years under the same kind of hand, whoever's it is, and nobody remembers it otherwise: it is the custom of the realm, and stays when the hand is gone. The opposite kind of hand takes as long to talk it away. What you ordered stands.
    private func habit(_ k: Ref, _ id: BodyID, _ r: Realm) {
        let isHeavy = isGreedy(id, r), bent: Double = isHeavy ? 1 : isKind(id, r) ? -1 : 0, old = r.groups[k]!
        guard bent != 0, old.numbers["taxed"] == nil, old.numbers["tributed"] == nil else { set(k, "bent", nil, r); return }
        guard old.numbers["bent"] == bent else { set(k, "bent", bent, r); set(k, "habit", r.years, r); return }
        guard r.years - num(k, "habit", r) >= 5 else { return }
        set(k, "habit", r.years, r)
        if let past = (isHeavy ? ["lowtribute", "lowtax"] : ["hightribute", "hightax"]).first(where: { old.traits.contains($0) }) {
            guard old.numbers["custom." + past] != nil else { return }
            set(k, "custom." + past, nil, r); r.setTrait(k, past, false)
            r.record("\(voice(id, r)) has talked \(title(k, r)) out of an old custom: \(lore("kingdom." + past)!.name).", isHeavy ? 0xE88A3A : 0x9FD8CB, at: middle(k, r), in: .rulers, of: .group(k))
            return
        }
        // From the provinces first, if there are any.
        let tribute = isHeavy ? "hightribute" : "lowtribute", tax = isHeavy ? "hightax" : "lowtax"
        let new = villages(of: k, r).count > 1 && !old.traits.contains(tribute) ? tribute : tax
        guard !old.traits.contains(new), let custom = lore("kingdom." + new) else { return }
        set(k, "custom." + new, 1, r); r.setTrait(k, new, true)
        r.record(isHeavy ? "Nobody in \(title(k, r)) can remember paying less, so it is a custom now: \(custom.name). \(custom.line)" : "\(title(k, r)) has been let off lightly for so long that it is a custom now: \(custom.name). \(custom.line)", isHeavy ? 0xE88A3A : 0x9FD8CB, at: middle(k, r), in: .rulers, of: .group(k))
    }

    /// What a village can give away to another without going short itself. Of what its own people eat it keeps a supper for everybody; what only the others eat can all go.
    func spare(_ v: Ref, food: Bool, for w: Ref, _ r: Realm) -> Int {
        let goods = r.groups[v]?.goods ?? [:]
        guard food else { return max(0, (goods[.wood] ?? 0) + (goods[.stone] ?? 0) - 36) }
        let (own, guests) = tables(v, w, r); var idle = 0, shared = 0
        for (g, n) in goods where g.isFood && n > 0 && TownsDomain.share(g, guests) > 0 { if TownsDomain.share(g, own) > 0 { shared += n } else { idle += n } }
        return idle + min(shared, surplus(v, own, r))
    }
    /// Who eats at either end, by what they can eat.
    private func tables(_ u: Ref, _ v: Ref, _ r: Realm) -> (own: [Diet: Int], guests: [Diet: Int]) {
        let towns = r.part(TownsDomain.self); return (towns.eaters(towns.people(u, r), r), towns.eaters(towns.people(v, r), r))
    }
    private func surplus(_ v: Ref, _ own: [Diet: Int], _ r: Realm) -> Int { isHungry(v, r) ? 0 : max(0, r.part(TownsDomain.self).meals(v, own, r) - own.values.reduce(0, +) * 3 / 2) }
    /// Moves goods from store to store; returns what really fitted in. Fair: first what the givers cannot eat themselves, never their own supper, and nothing the others would leave on the plate. A victor does not ask.
    @discardableResult func haul(_ n: Int, from u: Ref, to v: Ref, _ r: Realm, isFair: Bool = false, where fits: (Good) -> Bool) -> Int {
        let towns = r.part(TownsDomain.self); var left = n, goods = Good.allCases.filter(fits), own: [Diet: Int] = [:], most = Int.max
        if isFair {
            let all = tables(u, v, r); own = all.own; most = surplus(u, own, r)
            goods.removeAll { $0.isFood && TownsDomain.share($0, all.guests) == 0 }
            goods = goods.filter { TownsDomain.share($0, own) == 0 } + goods.filter { TownsDomain.share($0, own) > 0 }
        }
        for g in goods where left > 0 {
            let have = r.groups[u]!.goods[g] ?? 0, before = r.groups[v]!.goods[g] ?? 0, isSupper = g.isFood && TownsDomain.share(g, own) > 0
            let n = min(left, have, isSupper ? most : .max); guard n > 0 else { continue }
            towns.stock(v, g, n, r)
            let came = (r.groups[v]!.goods[g] ?? 0) - before; guard came > 0 else { continue }
            r.groups[u]!.goods[g] = have - came; left -= came; if isSupper, isFair { most -= came }
        }
        return n - left
    }
    /// The nearest store that can give something: one of the kingdom's own, or a foreign one that sells.
    private func source(for v: Ref, food: Bool, _ k: Ref, isBought: Bool, _ r: Realm) -> Ref? {
        let p = middle(v, r)
        return all(.village).filter { u in
            let o = r.groups[u]!.parent
            return u != v && (isBought ? o != k && o != 0 && !r.isAtWar(o, k) : o == k) && spare(u, food: food, for: v, r) >= 6 && canReach(u, v, r)
        }.min { (simd_distance(middle($0, r), p), $0) < (simd_distance(middle($1, r), p), $1) }
    }
    private func supply(_ v: Ref, _ n: Int, food: Bool, by k: Ref, _ r: Realm) -> (from: Ref, count: Int)? {
        let fits: (Good) -> Bool = food ? { $0.isFood } : { $0 == .wood || $0 == .stone }
        if let u = source(for: v, food: food, k, isBought: false, r) {
            let got = haul(min(n, spare(u, food: food, for: v, r)), from: u, to: v, r, isFair: food, where: fits); return got > 0 ? (from: u, count: got) : nil
        }
        guard r.isLaw("towns.trade"), r.groups[k]!.money >= 6, let u = source(for: v, food: food, k, isBought: true, r) else { return nil }
        let got = haul(min(n, spare(u, food: food, for: v, r), r.groups[k]!.money), from: u, to: v, r, isFair: food, where: fits); guard got > 0 else { return nil }
        r.groups[k]!.money -= got; r.groups[u]!.money += got; return (from: u, count: got)
    }
    /// One of the king's own villages starves or lies in pieces.
    private func relieve(_ v: Ref, _ k: Ref, _ id: BodyID, _ r: Realm) {
        let food = goesShort(v, r), people = folk(v, r), last = r.groups[v]!.numbers["helped"] ?? -99
        if isGreedy(id, r), r.groups[k]!.seat != v {
            guard r.years - (r.groups[v]!.numbers["unheard"] ?? -99) > 5, source(for: v, food: food, k, isBought: false, r) != nil || r.groups[k]!.money >= 6 else { return }
            set(v, "unheard", r.years, r)
            for x in people { r.feel(x, for: id, -0.2); r.cheer(x, -0.1, "We wrote to the king. He wrote back about taxes.") }
            r.record("\(title(v, r)) asked \(voice(id, r)) for help. \(voice(id, r)) is counting the spoons first.", 0xE88A3A, at: middle(v, r), in: .rulers, of: .group(v)); return
        }
        guard let got = supply(v, food ? max(8, people.count) : 24, food: food, by: k, r) else { return }
        set(v, "helped", r.years, r); set(v, "unheard", nil, r)
        for x in people { r.feel(x, for: id, 0.1); r.cheer(x, 0.15, food ? "The king sent food. Actual food." : "The king sent planks. Somebody up there has a roof too.") }
        guard r.years - last > 2 else { return }
        r.record("\(voice(id, r)) sent \(got.count) \(food ? "sacks of food" : "loads of wood and stone") from \(title(got.from, r)) to \(title(v, r)).", 0x9FD8CB, at: middle(v, r), in: .rulers, of: .group(v))
    }
    /// The neighbours are in trouble, and somebody here likes them enough.
    private func lendAHand(_ k: Ref, _ vs: [Ref], _ id: BodyID, _ r: Realm) {
        for v in all(.village) where needsHelp(v, r) {
            let o = r.groups[v]!.parent
            guard o != k, lives(o, r), !r.isAtWar(o, k), r.years - (r.groups[o]!.numbers["aid.\(k)"] ?? -99) > 1, vs.contains(where: { isNear($0, v, r) }), feeling(k, o, r) > (isKind(id, r) ? -10 : 5) else { continue }
            let food = goesShort(v, r); guard let got = supply(v, food ? max(12, folk(v, r).count) : 18, food: food, by: k, r) else { continue }
            set(o, "aid.\(k)", r.years, r); soften(k, o, 4, r)
            for x in folk(v, r) { r.feel(x, for: id, 0.15); r.cheer(x, 0.15, "The neighbours sent something. It was not even a letter.") }
            r.record("\(title(k, r)) sent \(got.count) \(food ? "sacks of food" : "loads of wood and stone") over the fence to \(title(v, r)).", 0x9FD8CB, at: middle(v, r), in: .places, of: .group(v)); return
        }
    }
    /// At war the village nearest to the enemy gets wood and stone for its walls.
    private func fortify(_ k: Ref, _ vs: [Ref], _ foes: [Ref], _ id: BodyID, _ r: Realm) {
        let theirs = foes.flatMap { villages(of: $0, r) }.map { middle($0, r) }; guard !theirs.isEmpty, vs.count > 1 || r.groups[k]!.money >= 12 else { return }
        func gap(_ v: Ref) -> Float { let p = middle(v, r); return theirs.reduce(.infinity) { min($0, simd_distance($1, p)) } }
        guard let v = vs.min(by: { (gap($0), $0) < (gap($1), $1) }), num(v, "capture", r) == 0, (r.groups[v]!.goods[.wood] ?? 0) + (r.groups[v]!.goods[.stone] ?? 0) < 24, let got = supply(v, 12, food: false, by: k, r) else { return }
        guard r.years - (r.groups[v]!.numbers["walled"] ?? -99) > 3 else { return }; set(v, "walled", r.years, r)
        r.record("\(voice(id, r)) sent \(got.count) loads of wood and stone to \(title(v, r)), which has the best view of the enemy.", 0xE8C79A, at: middle(v, r), in: .wars, of: .group(v))
    }
    /// A full treasury and a quiet year: one long table in the capital.
    private func feast(_ k: Ref, _ id: BodyID, _ r: Realm) {
        let v = r.groups[k]!.seat, people = folk(v, r), towns = r.part(TownsDomain.self)
        guard !isGreedy(id, r), people.count > 5, r.groups[k]!.money >= people.count * 3, r.years - (r.groups[k]!.numbers["feasted"] ?? -99) >= 3, towns.food(v, r) > people.count * 3 else { return }
        set(k, "feasted", r.years, r); r.groups[k]!.money -= people.count * 2
        var meals = people.count; for g in Good.allCases where g.isFood && meals > 0 { let n = min(meals, r.groups[v]!.goods[g] ?? 0); if n > 0 { r.groups[v]!.goods[g]! -= n; meals -= n } }
        for x in people { r.souls[x]!.money += 2; r.feel(x, for: id, 0.08); need(r, x, .food, 0.5); r.cheer(x, 0.25, "Seconds were encouraged.") }
        r.tell(Tiding(.feasted, id, at: middle(v, r)))
        r.record("\(voice(id, r)) opened the treasury of \(title(k, r)) and put one long table through \(title(v, r)).", 0xF3CF55, at: middle(v, r), in: .rulers, of: .group(k))
    }
    /// Soup is talked about for years.
    private func whisper(_ k: Ref, _ r: Realm) {
        guard let t = r.groups[k]!.numbers["soup"] else { return }
        if r.years - t > 15 { for key in ["soup", "soup.i", "soup.g", "soup.clan", "soup.family"] { set(k, key, nil, r) }; return }
        if r.dice.roll() < (ways(k, r).contains("gossips") ? 0.02 : 0.01) { unmask(k, r) }
    }
    /// Once a year: wrongs and faces nobody is left to remember, and what trade makes up for.
    private func forget(_ k: Ref, _ r: Realm) {
        let n = r.groups[k]!.numbers
        for (key, value) in n {
            let parts = key.split(separator: "."); guard parts.count > 1, let last = UInt32(parts.last!) else { continue }
            switch parts[0] {
            case "grudge": if r.years - value >= 20 || !lives(last, r) { set(k, key, nil, r) }
            case "aid": if r.years - value >= 15 || !lives(last, r) { set(k, key, nil, r) }
            case "out": if let i = UInt32(parts[1]), !r.isAlive(BodyID(index: i, generation: last)) { set(k, key, nil, r) }
            default: break
            }
        }
        for o in all(.kingdom) where o != k && num(k, "trade.\(o)", r) >= 5 { soften(k, o, 0.5, r) }
    }
}

// MARK: What the sky does, and what it means
extension StatesDomain {
    /// Something fell, shook or burned here. Whoever believes wonders, and prays; each faith explains it once.
    func omen(at p: SIMD2<Float>, isYours: Bool, _ r: Realm) {
        for v in all(.village) where simd_distance(r.groups[v]!.middle, p) < 16 {
            var faiths: Set<Ref> = []
            for id in folk(v, r) { let f = r.souls[id]![.religion]; guard f != 0 else { continue }; faiths.insert(f); if !isYours { need(r, id, .belief, -0.5) } }
            for f in faiths.sorted() where lives(f, r) && r.years - (r.groups[f]!.numbers["sign"] ?? -99) > 2 {
                set(f, "sign", r.years, r); let awe = num(f, "awe", r), name = title(f, r)
                let text: String = isYours
                    ? awe > 0.15 ? "\(name) is sure that what happened at \(title(v, r)) was kindly meant. The roofs disagree."
                    : awe < -0.15 ? "\(name) says it told everybody so. In \(title(v, r)) they are locking doors against the sky."
                    : "\(name) saw a hand over \(title(v, r)) and is holding a long meeting about it."
                    : "\(name) has looked into what happened at \(title(v, r)). Somebody hummed it wrong. Everybody is to hum it again."
                r.record(text, 0xC9B8F0, at: middle(v, r), in: .beliefs, of: .group(f), as: isYours ? .world : .first("omen"))
            }
        }
    }
    /// A building of a village fell down. Two in a month and the king should hear of it.
    func lostHouse(_ t: Tiding, _ r: Realm) {
        guard !["grave", "fire"].contains(t.word), case let .structure(s)? = t.subject, let v = r.structures[s]?.group, lives(v, r), r.groups[v]!.kind == .village else { return }
        r.groups[v]!.numbers["ruins", default: 0] += 1
    }
}
