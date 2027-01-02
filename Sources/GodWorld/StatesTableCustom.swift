import WorldSim

extension StatesDomain {
    func keepsTable(_ v: Ref, _ r: Realm) -> Bool {
        guard let g = r.groups[v], g.ended == nil, g.numbers["table.since"] != nil else { return false }
        return r.laws["hand.run.states"] != false
    }

    /// A willingness to eat the dead is not a willingness to kill. Even in a village
    /// that accepts the meal, a family can insist on a burial instead.
    func acceptsTable(_ id: BodyID, _ other: BodyID, _ r: Realm) -> Bool {
        guard let s = r.souls[id], let x = r.souls[other], x.isGrown, !x.isEgg, x.species == s.species,
              r.canAct(id), r.isLaw("body.hunger"), s[.food] < 0.4, !BodyDomain.isKin(id, other, r),
              s[.family] == 0 || s[.family] != x[.family], s.lover != other, s.friend != other,
              r.part(BodyDomain.self).more[id]?.graveOf != other, (s.feelings[other] ?? 0) < 0.35 else { return false }
        let v = s[.village], diet = r.diet(id), custom = keepsTable(v, r)
        let accustomed = diet.contains(.ownKind) || s.traits.contains("cannibal")
        guard accustomed || diet.meets([.meat, .carrion]) && (custom || s[.food] < 0.06) else { return false }
        let stocked = r.groups[v] != nil && r.part(TownsDomain.self).meal(for: id, s, v, r) != nil
        if r.isAlive(other) {
            guard !stocked, s[.food] < 0.03 || s.traits.contains("cannibal"),
                  s.traits.contains("cannibal") || r.has(id, tag: .cruel) || (s.feelings[other] ?? 0) < -0.6 else { return false }
            return r.civicResolve(id, toward: other) < -0.2
        }
        var need: Float = stocked ? -0.22 : s[.food] < 0.06 ? 0.32 : 0
        if accustomed { need += 0.4 }
        if custom { need += 0.32 }
        if let stance = r.groups[v]?.precedents?[.table]?.first(where: { $0.who == id }) {
            need += stance.strength(r.years) * (stance.supports ? 0.14 : -0.34)
        }
        if s.statuses["mourning"] != nil || has(id, .culture, "peaceable", r) { need -= 0.26 }
        if s.traits.contains("strongminded") { need -= 0.32 }
        else { need += r.civicPressure(.table, in: v) * (has(id, .culture, "handeddown", r) ? 0.55 : 0.3) }
        return need > r.civicResolve(id, toward: other)
    }

    func refuseTable(_ id: BodyID, _ dead: BodyID, _ r: Realm) {
        guard let s = r.souls[id], let p = r.place(id), r.canAct(id), !r.isAlive(dead),
              !s.memories.contains(where: { $0.other == dead && $0.what?.hasPrefix("I refused") == true }) else { return }
        let v = s[.village], kin = BodyDomain.isKin(id, dead, r) || r.part(BodyDomain.self).more[id]?.graveOf == dead
        let reason = kin ? "I refused. I want a grave for \(r.say(dead))." : "I refused to eat our dead. I went looking for other food."
        r.civicMemory(id, reason, about: dead, mood: -0.08)
        guard keepsTable(v, r), r.around(p, 6, most: 12).contains(where: {
            $0.id != id && r.souls[$0.id]?[.village] == v && r.canAct($0.id) && r.people.being($0.id)?.isIndoors == false
        }) else { return }
        r.civicChoice(id, .table, in: v, supports: false)
    }

    /// The last portion can have taken the body out of the world. The meal's
    /// word is set only after a real bite; ordinary meat never enters this tally.
    func tableMeal(_ t: Tiding, _ r: Realm) {
        guard t.event == .ate, t.word == "kin" || t.word == "famine", let id = t.who, let dead = t.other,
              dead != id, !r.isAlive(dead), let p = t.at, let s = r.souls[id], r.isAlive(id), s.isGrown,
              r.has(id, tag: .person), r.souls[dead].map({ $0.species == s.species }) ?? true else { return }
        let v = s[.village], custom = keepsTable(v, r), hungry = t.word == "famine"
        let pressure = r.civicPressure(.table, in: v), body = r.part(BodyDomain.self)
        var defenders = 0, opposed = 0, bereaved = false
        for (o, _) in r.around(p, 6, most: 12) where o != id && r.canAct(o) && r.people.being(o)?.isIndoors == false {
            guard let x = r.souls[o] else { continue }
            let local = x[.village] == v && lives(v, r)
            let grieving = body.more[o]?.graveOf == dead || x.mother == dead || x.father == dead || (x.feelings[dead] ?? 0) > 0.35
            let familiar = x.tableYear != nil || r.diet(o).contains(.ownKind) || x.traits.contains("cannibal")
            var sympathy: Float = familiar ? 0.38 : -0.18
            if x.lover == id || x.friend == id { sympathy += 0.65 }
            sympathy += x.feelings[id] ?? 0
            if hungry && (x[.food] < 0.25 || r.groups[x[.village]]?.numbers["famine"] != nil) { sympathy += 0.45 }
            if local, !x.traits.contains("strongminded") { sympathy += (custom ? 0.38 : 0) + pressure * 0.3 }
            let accepts = !grieving && sympathy > r.civicResolve(o, toward: dead)
            let line = accepts ? (hungry ? "I saw what hunger drove \(s.called) to. I defended them." : "I stood by \(s.called) at the table.") :
                (grieving ? "I saw \(s.called) eat someone I mourned." : "I spoke against \(s.called) for eating our dead.")
            r.civicMemory(o, line, about: id, mood: accepts ? -0.02 : -0.3, feeling: accepts ? 0.08 : -0.6)
            guard local else { continue }
            r.civicChoice(o, .table, in: v, supports: accepts)
            if accepts { defenders += 1 } else { opposed += 1; bereaved = bereaved || grieving }
        }
        guard defenders + opposed > 0 else { return }
        r.souls[id]?.tableYear = r.years
        r.civicChoice(id, .table, in: v, supports: true)
        if r.groups[v]?.numbers["table.first"] == nil { r.groups[v]?.numbers["table.first"] = r.years }
        r.groups[v]?.numbers["table.last"] = r.years
        if custom, opposed > defenders || bereaved { protest(v, "Families want graves for their dead", r) }
        if !custom, opposed > defenders, opposed >= 2 || bereaved, s.isCivicFree, r.laws["hand.run.horror"] != false {
            r.join(id, .village, 0); r.part(HorrorDomain.self).frighten(v, 1, at: p, r)
            r.civicMemory(id, "They drove me out for eating one of our own.", about: nil, mood: -0.35)
            r.record("\(s.called) was banished for eating one of their own.", 0xE2582E, at: p, in: .horrors, of: .being(id), also: v)
        }
    }

    func tableMonth(_ v: Ref, _ grown: [BodyID], _ r: Realm) {
        guard let g = r.groups[v], g.ended == nil, let first = g.numbers["table.first"], let last = g.numbers["table.last"] else { return }
        let pressure = r.civicPressure(.table, in: v), custom = g.numbers["table.since"] != nil
        var eaters = 0
        if !custom {
            for id in grown {
                guard r.isAlive(id), let s = r.souls[id], s[.village] == v, let year = s.tableYear, year >= first, r.years - year < 5 else { continue }
                eaters += 1; if eaters == 2 { break }
            }
        }
        if r.years - last >= 5 || !custom && eaters == 0 || custom && pressure < -0.1 {
            for key in ["table.first", "table.last", "table.since"] { r.groups[v]?.numbers[key] = nil }
            if custom {
                let why = pressure < -0.1 ? "After neighbours spoke against it" : "After years without a public meal"
                r.record("\(why), \(g.name) gave up eating its dead.", 0xA99273, at: g.middle, in: .places, of: .group(v))
            }
        } else if !custom, eaters >= 2, pressure >= 0.2 {
            r.groups[v]?.numbers["table.since"] = r.years
            r.record("After repeated meals, \(g.name) came to accept eating its own dead, even in times of plenty.", 0xA99273, at: g.middle, in: .places, of: .group(v))
        }
    }

    func tablePages(_ subject: Subject, _ r: Realm) -> [Page.Section] {
        var lines: [Page.Line] = []
        switch subject {
        case let .group(v):
            guard let g = r.groups[v], g.ended == nil, let first = g.numbers["table.first"], let last = g.numbers["table.last"] else { return [] }
            lines.append(.init("Eating their own dead", g.numbers["table.since"].map { "Accepted since year \(Int($0))" } ?? "Disputed"))
            lines.append(.init("Last public meal", "Year \(Int(last))"))
            for id in (r.members[v] ?? []).sorted() where r.isAlive(id) && (r.souls[id]?.tableYear ?? -.infinity) >= first {
                lines.append(.init("Ate at the table", r.say(id), link: .being(id)))
            }
        case let .being(id):
            guard let s = r.souls[id], let g = r.groups[s[.village]], g.ended == nil, let first = g.numbers["table.first"] else { return [] }
            lines.append(.init(g.name, keepsTable(g.id, r) ? "Accepts eating its dead" : "Divided over eating its dead", link: .group(g.id)))
            if let year = s.tableYear, year >= first { lines.append(.init("Last ate at the table", "Year \(Int(year))")) }
        default: return []
        }
        return [.init("The village table", lines)]
    }
}
