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

    func welcomes(_ s: Soul, to v: Ref, among residents: [BodyID], _ r: Realm) -> Bool {
        guard let first = residents.first, let host = r.souls[first] else { return true }
        let ways = r.part(StatesDomain.self).ways(v, r)
        if ways.contains("openhouse") { return true }
        if ways.contains("closedhouse") { return s.species == host.species && s[.culture] == host[.culture] }
        return s.species == host.species || s.traits.contains("generous")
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
