import simd
import WorldSim

extension StatesDomain {
    func levyAge(_ id: BodyID, _ s: Soul, _ r: Realm) -> Bool {
        !s.isGrown && !s.isEgg && s.turnsBack == nil && thinks(id, r) &&
        r.years - s.born >= max(2, BodyDomain.grownAt(Double(r.stats(id)[.lifespan])) * 0.75)
    }

    // A declaration isn't an emergency. Away from the siege itself, count the losses
    // and the forces still in the field on BOTH sides, including allies.
    private func losingWar(_ k: Ref, _ r: Realm) -> Bool {
        for w in wars(of: k, r) {
            guard let sides = r.groups[w]?.sides, let i = sides.firstIndex(where: { $0.contains(k) }) else { continue }
            let dead = num(w, "dead\(i)", r), lostGround = num(w, "won\(1-i)", r) > 0
            if !lostGround && dead < 2 { continue }
            let ours = sides[i].reduce(0) { $0 + soldiers($1, r) }
            if lostGround || dead >= Double(ours), sides[1-i].reduce(0, { $0 + soldiers($1, r) }) > 2 * ours { return true }
        }
        return false
    }

    // Only after ordinary hiring has run out. A refused or protected child's place
    // stays struck from the roll (false); the next muster cannot just ask again.
    func levy(_ v: Ref, _ a: Ref, _ r: Realm) {
        let k = r.groups[v]!.parent, siege = num(v, "capture", r) > 0
        guard siege || losingWar(k, r), (r.members[a] ?? []).contains(where: { isAdult($0, r) && r.souls[$0]?.isCivicFree == true }) else { return }
        func present(_ id: BodyID) -> Bool {
            r.canAct(id) && r.souls[id]?[.village] == v && r.souls[id]?[.kingdom] == k && !r.has(status: "ordered", id)
        }
        guard let caller = [ruler(v, r), ruler(a, r), boss(k, r)].compactMap({ $0 }).first(where: {
            present($0) && r.souls[$0]?.isCivicFree == true && r.place($0).map { simd_distance($0, middle(v, r)) < 14 } == true
        }), let at = r.place(caller) else { return }
        func available(_ s: Soul) -> Bool {
            s.isCivicFree && s.office.isEmpty && s[.army] == 0 && s[.plot] == 0 && s.job != "soldier" && s.urge != "towns.board" && s.urge != "towns.settle"
        }
        let here = near(at, 9, r)
        guard let id = here.filter({ id in
            guard let s = r.souls[id], s[.village] == v, s[.kingdom] == k, s.levied == nil, available(s), levyAge(id, s, r),
                  !r.driven.contains(id), !r.held.contains(id), (r.people.being(id)?.health ?? 0) > 0.5 else { return false }
            return !["asleep", "stunned", "possessed", "held", "ordered", "frozen"].contains { r.has(status: $0, id) }
        }).min(by: { (r.souls[$0]!.born, $0) < (r.souls[$1]!.born, $1) }), let child = r.souls[id], let p = r.place(id) else { return }

        let custom = ways(v, r), cause = siege ? "the village was under siege" : "the army was losing the war"
        var pressure = r.civicPressure(.levy, in: v) * 0.4 + Float(way(.warlust, v, r) - 1) * 0.2
        if siege { pressure += 0.25 }
        if custom.contains("earlyboot") { pressure += 0.15 }
        if custom.contains("youthfirst") || (custom.contains("womenarms") && child.sex == .male) || (custom.contains("menarms") && child.sex == .female) { pressure -= 0.25 }
        func protect(_ adult: BodyID) -> Float {
            var care = r.civicResolve(adult, toward: id) * 0.5 + r.regard(adult, id) * 0.3
            if BodyDomain.isKin(adult, id, r) { care += 0.3 }
            if r.has(adult, "peaceful") || r.has(adult, "dove") || has(adult, .culture, "youthfirst", r) { care += 0.4 }
            if r.has(adult, tag: .cruel) { care -= 0.65 }
            return care
        }
        func news(_ line: String) { r.record(line, 0xE8A977, at: p, in: .places, of: .group(v)) }
        let who = called(id, r), officer = called(caller, r)
        r.souls[id]!.levied = false
        if protect(caller) > pressure {
            r.civicChoice(caller, .levy, in: v, supports: false)
            r.civicMemory(caller, "We were short of soldiers. I left a child's name off the roll.", about: id, mood: -0.06)
            r.civicMemory(id, "Even though \(cause), \(officer) said I was too young to serve.", about: caller, mood: 0.12, feeling: 0.25)
            news("\(officer) kept \(who) out of the army. The watch in \(title(v, r)) went short."); return
        }
        r.civicChoice(caller, .levy, in: v, supports: true)
        var will = pressure + r.regard(id, caller) * 0.45 - r.civicResolve(id, toward: caller) * 0.35
        if r.has(id, "brave") || r.has(id, "loyal") { will += 0.55 }
        if r.has(id, "coward") || r.has(status: "afraid", id) || child[.safety] < 0.25 { will -= 0.5 }
        if has(id, .culture, "peaceable", r) { will -= 0.25 }
        if will < 0 || r.has(id, "peaceful") || r.has(id, "dove") {
            r.civicChoice(id, .levy, in: v, supports: false)
            r.civicMemory(id, "They called me up because \(cause). I would not fight.", about: caller, mood: -0.15, feeling: -0.35)
            r.civicMemory(caller, "I tried to put a child on the roll. \(who) refused in front of the watch.", about: id, mood: -0.12, feeling: -0.15)
            protest(v, "They called up children", r); news("\(who) refused \(officer)'s call to serve while still a child."); return
        }
        // Kin have to be there to intervene. A willing adult can actually take the place,
        // even where the village's usual rules would have kept them out of the ranks.
        let kin = here.filter { o in
            o != caller && o != id && (BodyDomain.isKin(o, id, r) || child.friend == o || (child[.family] != 0 && child[.family] == r.souls[o]?[.family])) && present(o)
        }.sorted()
        if let guardID = kin.first(where: { protect($0) > pressure }), let adult = r.souls[guardID] {
            let replaces = available(adult) && stands(guardID, r), name = called(guardID, r)
            if replaces { r.join(guardID, .army, a); r.souls[guardID]!.job = "soldier"; r.renew(guardID) }
            r.civicChoice(guardID, .levy, in: v, supports: false)
            r.civicMemory(guardID, replaces ? "I took \(who)'s place in the army." : "I stood up to \(officer) to keep \(who) out of the army.", about: caller, mood: -0.12, feeling: -0.3)
            r.civicMemory(id, "\(name) stopped them from taking me to war.", about: guardID, mood: 0.15, feeling: 0.4)
            r.civicMemory(caller, "\(name) challenged me for calling up children.", about: guardID, mood: -0.12, feeling: -0.2)
            protest(v, "Families opposed the call for children", r)
            news(replaces ? "\(name) took \(who)'s place in the army of \(title(v, r))." : "\(name) defied \(officer) and kept \(who) out of the war."); return
        }
        r.join(id, .army, a); r.souls[id]!.levied = true; r.souls[id]!.job = "soldier"; r.renew(id)
        r.civicChoice(id, .levy, in: v, supports: true); need(r, id, .safety, -0.3)
        r.civicMemory(id, "I joined the watch because \(cause). I was not grown yet.", about: caller, mood: -0.18, feeling: -0.1)
        r.civicMemory(caller, "I called up \(who), still a child, because \(cause).", about: id, mood: -0.1)
        for o in kin { r.civicMemory(o, "I watched \(who) leave for war before growing up.", about: id, mood: -0.16) }
        news("\(officer) called up \(who), still a child, because \(cause).")
    }

    func levyPages(_ subject: Subject, _ r: Realm) -> [Page.Section] {
        switch subject {
        case let .being(id):
            guard r.isAlive(id), let s = r.souls[id], !s.isGrown, let serving = s.levied else { return [] }
            let g = serving ? s[.army] : s[.village]; guard lives(g, r) else { return [] }
            return [.init("Wartime levy", [.init(serving ? "Serving as a child" : "Exempt until grown", title(g, r), link: .group(g))])]
        case let .group(g):
            guard lives(g, r), r.groups[g]?.kind == .village || r.groups[g]?.kind == .army else { return [] }
            let lines = (r.members[g] ?? []).compactMap { id -> Page.Line? in
                guard r.isAlive(id), r.souls[id]?.levied == true else { return nil }
                return .init("Child soldier", called(id, r), link: .being(id))
            }
            return lines.isEmpty ? [] : [.init("Wartime levy", lines)]
        default: return []
        }
    }
}
