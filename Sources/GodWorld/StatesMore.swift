import Foundation
import simd
import VoxelEngine
import WorldSim

extension StatesDomain {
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

    func canTrade(_ v: Ref, _ o: Ref, _ r: Realm) -> Bool {
        guard r.isLaw("towns.trade"), let a = r.groups[v], let b = r.groups[o], a.ended == nil, b.ended == nil else { return false }
        return !r.isAtWar(a.parent, b.parent)
    }

    func protectedRoof(_ x: Structure, _ r: Realm) -> Bool {
        guard isMine(x), let f = r.groups[x.group]?.numbers["religion"], let faith = r.groups[Ref(f)], faith.ended == nil else { return false }
        return faith.traits.contains("ashblessed")
    }
}
