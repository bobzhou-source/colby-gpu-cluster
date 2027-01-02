import Foundation
import WorldSim

// Keep case files off the hot path: a passing animal needs neither the space nor a copy of them.
indirect enum CivicRecord<Value: Codable & Sendable>: Codable, Sendable {
    case kept(Value)
    var value: Value { switch self { case .kept(let x): x } }
}

extension Soul {
    var bond: Bond? {
        get { bondage?.value }
        set { bondage = newValue.map(CivicRecord.kept) }
    }
    var murders: MurderPattern? {
        get { pattern?.value }
        set { pattern = newValue.map(CivicRecord.kept) }
    }
    var trialCase: TrialCase? {
        get { hearing?.value }
        set { hearing = newValue.map(CivicRecord.kept) }
    }
    var isConfined: Bool { trialCase?.imprisoned == true }
    var isCivicFree: Bool { bondage == nil && !isConfined }
    mutating func remapCivic(_ now: (BodyID?) -> BodyID?) {
        bond?.remap(now); murders?.remap(now); trialCase?.remap(now)
    }
}

enum CivicCustom: String, Codable, Sendable, CaseIterable {
    case hospitality, kin, bondage, levy, murder, justice, table
    var name: String { switch self {
    case .hospitality: "Welcoming outsiders"
    case .kin: "Raising a family"
    case .bondage: "Slavery"
    case .levy: "Recruiting children"
    case .murder: "Reporting murder"
    case .justice: "Public hearings"
    case .table: "Eating their own kind"
    } }
}

struct CivicVoice: Codable, Sendable {
    var who: BodyID?, year: Double, supports: Bool
    func strength(_ now: Double) -> Float { Float(max(0, 1 - (now - year) / 10)) }
}

extension Group {
    mutating func remapVoices(_ now: (BodyID?) -> BodyID?) {
        guard precedents != nil else { return }
        for custom in CivicCustom.allCases {
            guard let indices = precedents?[custom]?.indices else { continue }
            for i in indices {
                let who = precedents?[custom]?[i].who
                precedents?[custom]?[i].who = now(who)
            }
        }
    }
}

extension Realm {
    func canAct(_ id: BodyID) -> Bool {
        guard isAlive(id), let s = souls[id], s.isGrown, !s.isEgg, !s.isConfined,
              Lore.species[s.species]?.isSapient == true, can(id, .reason), !held.contains(id), !driven.contains(id) else { return false }
        return !has(status: "asleep", id) && !has(status: "stunned", id) && !has(status: "possessed", id) && !has(status: "frozen", id)
    }

    /// News of a death reaches absent kin. The identity of a concealed killer need not.
    func knowsKiller(_ killer: BodyID, of victim: BodyID, witness: BodyID) -> Bool {
        guard souls[killer]?.murders?.victims.last?.id == victim else { return true }
        return souls[witness]?.memories.contains { $0.event == .killed && $0.other == killer && $0.year == years } == true
    }

    /// A gift makes the next stranger easier to trust. An injury has a name, not a whole people's face.
    func civicResolve(_ id: BodyID, toward other: BodyID? = nil) -> Float {
        guard let s = souls[id] else { return 0 }
        var resolve: Float = s.mood * 0.12
        if has(id, tag: .kind) { resolve += 0.28 }
        if has(id, tag: .cruel) { resolve -= 0.35 }
        if s.traits.contains("strongminded") || s.traits.contains("brave") { resolve += 0.25 }
        if s.traits.contains("generous") || s.traits.contains("kindhearted") || s.traits.contains("peaceful") { resolve += 0.26 }
        if s.traits.contains("greedy") || s.traits.contains("bloodthirsty") || s.traits.contains("wicked") { resolve -= 0.32 }
        if s.traits.contains("coward") || s.traits.contains("suspicious") { resolve -= 0.18 }
        if let other, other != id, let o = souls[other] {
            resolve += 0.45 * (s.feelings[other] ?? 0)
            if s.friend == other || s.lover == other || s.mother == other || s.father == other || o.mother == id || o.father == id { resolve += 0.42 }
            else if s[.family] != 0 && s[.family] == o[.family] { resolve += 0.3 }
            else if s[.clan] != 0 && s[.clan] == o[.clan] { resolve += 0.14 }
            else if isAtWar(s[.kingdom], o[.kingdom]) { resolve -= 0.22 }
        }
        var lesson: Float = 0
        for m in s.memories {
            let personal = other != nil && other == m.other
            let trust: Float
            if let feeling = m.civicTrust { trust = feeling * (personal ? 1 : 0.3) }
            else if m.event == .gave || m.event == .healed { trust = personal ? 0.4 : 0.2 }
            else if personal && (m.event == .stole || m.event == .killed || m.event == .betrayed) { trust = -0.45 }
            else { continue }
            lesson += trust * min(1, m.weight) * Float(max(0, 1 - (years - m.year) / 15))
        }
        return max(-1, min(1, resolve + max(-0.5, min(0.5, lesson))))
    }

    func civicMemory(_ id: BodyID, _ line: String, about other: BodyID?, mood: Float, feeling: Float = 0) {
        guard isAlive(id) else { return }
        var m = Memory(event: .discovered, other: other, name: other.flatMap { souls[$0]?.name } ?? "", year: years, weight: min(1.5, 0.8 + abs(mood) + abs(feeling)))
        m.what = line; m.at = place(id); m.civicTrust = feeling == 0 ? mood : feeling
        if can(id, .memory) { keep(id, m) }
        cheer(id, mood, line)
        if let other, feeling != 0 { feel(id, for: other, feeling) }
    }

    /// Each person can change their mind, but cannot make a custom by repeating themselves.
    func civicChoice(_ id: BodyID, _ custom: CivicCustom, in v: Ref, supports: Bool) {
        guard isAlive(id), groups[v]?.kind == .village, groups[v]?.ended == nil else { return }
        heed(.group(v))
        if groups[v]?.precedents == nil { groups[v]?.precedents = [:] }
        let now = years
        groups[v]?.precedents?[custom, default: []].removeAll { $0.who == id || $0.strength(now) == 0 }
        groups[v]?.precedents?[custom, default: []].append(CivicVoice(who: id, year: now, supports: supports))
    }

    func civicPressure(_ custom: CivicCustom, in v: Ref) -> Float {
        guard let examples = groups[v]?.precedents?[custom], examples.count >= 2 else { return 0 }
        var net: Float = 0, total: Float = 0, voices = 0
        for example in examples {
            let weight = example.strength(years); guard weight > 0 else { continue }
            voices += 1; total += weight; net += example.supports ? weight : -weight
        }
        return voices < 2 ? 0 : net / (2 + total)
    }
}

extension StatesDomain {
    func protest(_ v: Ref, _ reason: String, _ r: Realm) {
        guard lives(v, r) else { return }
        r.heed(.group(v)); r.groups[v]?.grievance = reason; set(v, "protest", r.years, r)
    }
    func civicLoyalty(_ v: Ref, _ r: Realm) -> Reason? {
        guard let words = r.groups[v]?.grievance, let since = r.groups[v]?.numbers["protest"], r.years - since < 8 else { return nil }
        return (words, -18 * Float(1 - (r.years - since) / 8))
    }

    func removeDuties(_ id: BodyID, _ r: Realm) {
        guard let s = r.souls[id] else { return }
        let k = s[.kingdom], plot = s[.plot]
        if r.groups[k]?.leader == id { abdicate(k, "lost the crown", r) }
        if r.groups[k]?.heir == id { r.groups[k]?.heir = nil; set(k, "heirByGod", nil, r) }
        for g in [s[.village], s[.clan], s[.army], s[.religion]] where r.groups[g]?.leader == id { r.groups[g]?.leader = nil }
        if r.groups[plot]?.leader == id { drop(plot, "Its leader could no longer act.", r) }
        else if plot != 0 { r.join(id, .plot, 0); r.cure(id, "scheming") }
        if s[.army] != 0 { r.join(id, .army, 0); demob(id, r) }
        office(id, "", r); r.souls[id]?.job = ""; r.souls[id]?.urge = ""; r.souls[id]?.task = ""
        r.part(TownsDomain.self).leave(id, r); r.people.order(id, nil); r.renew(id)
    }

    func civicMonth(_ v: Ref, _ grown: [BodyID], _ r: Realm) {
        justiceMonth(v, grown, r); bondMonth(v, grown, r); murderMonth(v, grown, r)
        tableMonth(v, grown, r); hospitalityMonth(v, grown, r)
    }

    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] {
        var page: [Page.Section] = []
        if case let .group(v) = s, let g = r.groups[v], g.kind == .village {
            var lines: [Page.Line] = []
            if g.precedents != nil {
                for custom in CivicCustom.allCases {
                    let pull = r.civicPressure(custom, in: v)
                    guard abs(pull) > 0.05 else { continue }
                    let trend = pull > 0 ? "In favour" : "Against"
                    lines.append(Page.Line(custom.name, trend, bar: abs(pull)))
                }
            }
            if let reason = civicLoyalty(v, r) { lines.append(Page.Line("Protest", reason.text)) }
            if !lines.isEmpty { page.append(Page.Section("Local customs", lines)) }
        }
        page += kinPages(s, r); page += bondPages(s, r); page += levyPages(s, r)
        page += murderPages(s, r); page += justicePages(s, r); page += tablePages(s, r); page += hospitalityPages(s, r)
        return page
    }
}
