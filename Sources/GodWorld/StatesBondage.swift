import WorldSim
import simd

/// A claim enforced by a particular crown, not the tie between an animal and its keeper.
struct Bond: Codable, Sendable {
    var holder: BodyID?, crown: Ref
    var taken = 0, price = 0, defied = false, rebuffed = false
    mutating func remap(_ now: (BodyID?) -> BodyID?) { holder = now(holder) }
}

extension StatesDomain {
    /// Only the defenders actually under arms at the fallen hall. A return home is not a conquest.
    func bondCapture(_ v: Ref, _ r: Realm) {
        guard let town = r.groups[v], town.kind == .village, town.ended == nil else { return }
        let k = town.parent, people = adults(v, r)
        for id in people where r.souls[id]?.bond != nil {
            releaseClaim(id, "The change of flag ended the claim on my work.", r)
        }
        guard town.numbers["taken"] != nil, lives(k, r), let king = boss(k, r), r.canAct(king),
              let ruler = r.souls[king], ruler.isCivicFree, ruler[.kingdom] == k else { return }
        let pull = bondPolicy(v, k, r)
        var claimed = 0, spared = 0
        for id in people.sorted() where id != king && r.has(status: "mustered", id) {
            guard let s = r.souls[id], s[.kingdom] == k, s.isCivicFree, s.office.isEmpty, s[.army] == 0,
                  s[.plot] == 0, s.job != "soldier", r.canAct(id), let p = r.place(id), simd_distance(p, town.middle) <= 7 else { continue }
            r.cure(id, "mustered")
            if claimInterest(king, id, pull, r) > 0.4 {
                r.souls[id]?.bond = Bond(holder: king, crown: k)
                r.civicMemory(id, "I defended the hall. Now \(called(king, r)) claims my wages and can sell me.", about: king, mood: -0.4, feeling: -0.55)
                claimed += 1
            } else {
                r.civicMemory(id, "I defended the hall. \(called(king, r)) let me go free.", about: king, mood: 0.1, feeling: 0.12)
                spared += 1
            }
        }
        guard claimed + spared > 0 else { return }
        r.civicChoice(king, .bondage, in: v, supports: claimed > 0)
        if claimed > 0 {
            set(v, "bond.roll", 1, r)
            r.civicMemory(king, "I took the defenders' labour as tribute after the siege.", about: nil, mood: 0.04)
            protest(v, "Our defenders were enslaved", r)
            r.record("\(called(king, r)) enslaved \(claimed) of the defenders of \(town.name). Their earnings now go to the conqueror.", at: town.middle, in: .places, of: .group(v))
        } else {
            r.civicMemory(king, "We took the hall. That gave me no claim on the people who defended it.", about: nil, mood: 0.08)
            r.record("\(called(king, r)) refused to enslave the defenders of \(town.name).", at: town.middle, in: .places, of: .group(v))
        }
    }

    private func bondPolicy(_ v: Ref, _ k: Ref, _ r: Realm) -> Float {
        let court = ways(k, r)
        var pull = r.civicPressure(.bondage, in: v) * 0.55
        if court.contains("closedhouse") { pull += 0.24 }
        if court.contains("richest") { pull += 0.12 }
        if court.contains("peaceable") { pull -= 0.25 }
        return pull
    }
    private func claimInterest(_ id: BodyID, _ worker: BodyID, _ pull: Float, _ r: Realm) -> Float {
        var interest = pull - r.civicResolve(id, toward: worker)
        if isGreedy(id, r) { interest += 0.3 }
        if has(id, .culture, "openhouse", r) { interest -= 0.16 }
        if has(id, .culture, "closedhouse", r) { interest += 0.16 }
        return interest
    }
    private func releaseClaim(_ id: BodyID, _ reason: String, _ r: Realm) {
        let holder = r.souls[id]?.bond?.holder
        r.souls[id]?.bond = nil
        r.civicMemory(id, reason, about: holder, mood: 0.3)
    }

    func bondMonth(_ v: Ref, _ grown: [BodyID], _ r: Realm) {
        guard let town = r.groups[v], town.numbers["bond.roll"] != nil else { return }
        // Include the dead and anybody who changed age or shape since capture. Nobody inherits a claim.
        let roll = (r.members[v] ?? []).filter { r.souls[$0]?.bond != nil }.sorted()
        guard !roll.isEmpty else { set(v, "bond.roll", nil, r); return }
        let k = town.parent, king = boss(k, r), pull = bondPolicy(v, k, r)
        var held = 0, strikers = [BodyID]()
        for id in roll {
            guard let s = r.souls[id], var bond = s.bond else { continue }
            guard town.ended == nil, lives(k, r), k == bond.crown, s[.kingdom] == k, isAdult(id, r), !s.isConfined,
                  Lore.species[s.species]?.isSapient == true, let owner = bond.holder, owner != id,
                  let h = r.souls[owner], isAdult(owner, r), h.isCivicFree, h[.kingdom] == k,
                  Lore.species[h.species]?.isSapient == true, h[.village] == v || owner == king else {
                releaseClaim(id, "The claim on my work died out. I keep my own pay now.", r); continue
            }
            if r.canAct(owner), claimInterest(owner, id, pull, r) < -0.3 {
                r.civicChoice(owner, .bondage, in: v, supports: false)
                r.civicMemory(owner, "I gave up my claim on \(called(id, r)) and all their earnings.", about: id, mood: 0.12)
                releaseClaim(id, "\(called(owner, r)) set me free. I can keep my pay.", r)
                r.record("\(called(owner, r)) freed \(called(id, r)) in \(town.name).", at: town.middle, in: .places, of: .group(v)); continue
            }
            held += 1
            guard r.canAct(id) else { continue }
            if defies(id, owner, s, bond, pull, r) {
                if !bond.defied {
                    bond.defied = true; r.souls[id]?.bond = bond
                    r.civicChoice(id, .bondage, in: v, supports: false)
                    r.civicMemory(id, "I refused to turn over my pay to \(called(owner, r)).", about: owner, mood: -0.12, feeling: -0.15)
                    r.civicMemory(owner, "\(called(id, r)) refused to hand over the wages.", about: id, mood: -0.12, feeling: -0.1)
                    protest(v, "Workers resisted slavery", r)
                }
                strikers.append(id); continue
            }
            // Jobs pay into loot. Taking actual unbanked earnings leaves nothing to spend or tax twice.
            if s.loot > 0 {
                if bond.taken == 0 { r.civicMemory(id, "\(called(owner, r)) took my pay. There was nothing to bring home.", about: owner, mood: -0.2, feeling: -0.2) }
                r.souls[id]?.loot = 0; r.souls[owner]?.money += s.loot
                bond.taken += s.loot; r.souls[id]?.bond = bond
            }
            // A distant conqueror can sell the claim locally. No repeated resale between neighbours.
            if h[.village] != v, r.canAct(owner), r.isLaw("towns.trade"), claimInterest(owner, id, pull, r) > 0.4 {
                sellClaim(id, owner, v, grown, bond, pull, r)
            }
        }
        if strikers.count > 1, strikers.count * 2 >= held, r.isLaw("states.rebellions") {
            for id in roll where r.souls[id]?.bond != nil { releaseClaim(id, "We stood together. Nobody in town can sell us now.", r) }
            r.tell(Tiding(.rebelled, strikers.first, by: king, at: town.middle, word: "slavery", subject: .group(v)))
            r.record("In \(town.name), \(strikers.count) workers refused to surrender their pay. The revolt ended slavery there.", at: town.middle, in: .places, of: .group(v))
        } else {
            for id in strikers { escapeClaim(id, v, pull, r) }
        }
    }

    private func sellClaim(_ id: BodyID, _ seller: BodyID, _ v: Ref, _ grown: [BodyID], _ bond: Bond, _ pull: Float, _ r: Realm) {
        let price = 3 + (r.souls[id]?.level ?? 1)
        var best: BodyID?, bid: Float = -.infinity
        for buyer in grown where buyer != seller && buyer != id {
            guard let b = r.souls[buyer], b.money >= price, b[.village] == v, b[.kingdom] == bond.crown,
                  b.isCivicFree, b[.army] == 0, b[.plot] == 0, r.canAct(buyer) else { continue }
            let interest = claimInterest(buyer, id, pull, r)
            if interest > bid || (interest == bid && best.map({ buyer < $0 }) == true) { best = buyer; bid = interest }
        }
        guard let buyer = best else { return }
        guard bid > 0.4 else {
            if !bond.rebuffed && bid < -0.2 {
                r.souls[id]?.bond?.rebuffed = true
                r.civicChoice(buyer, .bondage, in: v, supports: false)
                r.civicMemory(buyer, "I refused to buy \(called(id, r)). Their work belongs to them.", about: seller, mood: -0.08, feeling: -0.15)
                r.civicMemory(id, "\(called(buyer, r)) spoke against my sale.", about: buyer, mood: 0.08, feeling: 0.2)
            }
            return
        }
        r.souls[buyer]?.money -= price; r.souls[seller]?.money += price
        var sold = bond; sold.holder = buyer; sold.price = price; r.souls[id]?.bond = sold
        r.groups[v]?.numbers["bond.sales", default: 0] += 1
        r.civicChoice(buyer, .bondage, in: v, supports: true)
        r.civicMemory(seller, "I sold \(called(id, r)) for \(price) coins.", about: buyer, mood: 0.05)
        r.civicMemory(buyer, "I paid \(price) coins to take \(called(id, r))'s earnings.", about: id, mood: 0.04)
        r.civicMemory(id, "\(called(seller, r)) sold me. Now \(called(buyer, r)) takes my pay.", about: buyer, mood: -0.35, feeling: -0.55)
        r.tell(Tiding(.gave, seller, by: buyer, at: r.place(buyer), amount: Float(price), word: "slave trade", subject: .being(id)))
        r.record("\(called(seller, r)) sold \(called(id, r)) into slavery to \(called(buyer, r)) for \(price) coins.", at: r.place(id), in: .places, of: .group(v))
    }

    private func defies(_ id: BodyID, _ owner: BodyID, _ s: Soul, _ bond: Bond, _ pull: Float, _ r: Realm) -> Bool {
        guard s.loot > 0 || bond.taken > 0 || bond.price > 0 else { return false }
        var resistance = -r.civicResolve(id, toward: owner) * 0.45 - pull * 0.45
        if s.traits.contains("brave") || s.traits.contains("strongminded") { resistance += 0.55 }
        if s.traits.contains("coward") || s[.safety] < 0.2 { resistance -= 0.28 }
        if bond.taken > 0 { resistance += 0.15 }
        if s[.food] < 0.3 { resistance += 0.25 }
        return resistance > 0.62
    }
    private func escapeClaim(_ id: BodyID, _ v: Ref, _ pull: Float, _ r: Realm) {
        guard let s = r.souls[id], let owner = s.bond?.holder else { return }
        let ally = [s.lover, s.friend, s.mother, s.father].compactMap { $0 }.first { friend in
            guard friend != owner, let a = r.souls[friend], a[.village] == v, a.isCivicFree, a.money > 0, r.canAct(friend) else { return false }
            return r.civicResolve(friend, toward: id) - pull > 0.25
        }
        guard ally != nil || s.traits.contains("wanderer") || s[.food] < 0.3 else { return }
        if let ally {
            r.souls[ally]?.money -= 1; r.souls[id]?.money += 1
            r.civicChoice(ally, .bondage, in: v, supports: false)
            r.civicMemory(ally, "I gave \(called(id, r)) a coin to leave rather than see them sold.", about: id, mood: 0.1, feeling: 0.2)
            r.feel(owner, for: ally, -0.4); r.feel(id, for: ally, 0.4)
        }
        let reason = ally.map { "\(called($0, r)) helped me escape." } ?? "I left rather than work without pay."
        releaseClaim(id, reason, r)
        removeDuties(id, r); r.join(id, .village, 0); r.join(id, .kingdom, 0)
        r.record("\(called(id, r)) escaped slavery in \(title(v, r))." + (ally.map { " \(called($0, r)) paid for the journey." } ?? ""), at: r.place(id), in: .places, of: .group(v))
    }

    func bondPages(_ subject: Subject, _ r: Realm) -> [Page.Section] {
        var lines = [Page.Line]()
        switch subject {
        case let .being(id):
            guard let s = r.souls[id], r.isAlive(id) else { return [] }
            if let b = s.bond {
                lines.append(.init("Enslaved by", called(b.holder, r), link: b.holder.map { .being($0) }))
                lines.append(.init("Claim enforced by", title(b.crown, r), link: .group(b.crown)))
                lines.append(.init("Wages taken", "\(b.taken) coins"))
                if b.price > 0 { lines.append(.init("Sold for", "\(b.price) coins")) }
                if b.defied { lines.append(.init("Resistance", "Refused to surrender wages")) }
            } else {
                let g = boss(s[.kingdom], r) == id ? s[.kingdom] : s[.village]
                for person in r.members[g] ?? [] where r.souls[person]?.bond?.holder == id && r.isAlive(person) {
                    lines.append(.init("Enslaves", called(person, r), link: .being(person)))
                }
            }
        case let .group(v):
            guard let g = r.groups[v], g.kind == .village else { return [] }
            if let n = g.numbers["bond.sales"] { lines.append(.init("Slave sales", "\(Int(n))")) }
            if g.numbers["bond.roll"] != nil {
                for id in r.members[v] ?? [] where r.souls[id]?.bond != nil && r.isAlive(id) {
                    lines.append(.init("Enslaved", called(id, r), link: .being(id)))
                }
            }
        default: break
        }
        return lines.isEmpty ? [] : [.init("Slavery", lines)]
    }
}
