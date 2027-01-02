import Foundation
import simd
import WorldSim

/// Only an open case travels with a person. After release the stories belong to the people and the town.
struct TrialCase: Codable, Sendable {
    struct Witness: Codable, Sendable { var id: BodyID, saw: Bool }
    var village: Ref, crime: String, filed: Double, victim: BodyID?, name: String, family: Ref = 0
    var witnesses: [Witness] = [], judge: BodyID?, prison: Ref = 0, until = 0.0
    var imprisoned: Bool { prison != 0 }
    mutating func remap(_ now: (BodyID?) -> BodyID?) {
        victim = now(victim); judge = now(judge)
        witnesses = witnesses.compactMap { w in now(w.id).map { Witness(id: $0, saw: w.saw) } }
    }
}

extension StatesDomain {
    private func answerable(_ id: BodyID, in v: Ref, _ r: Realm) -> Bool {
        guard lives(v, r), r.groups[v]?.kind == .village, let s = r.souls[id], s[.village] == v,
              isAdult(id, r), !s.isConfined, r.has(id, tag: .person), thinks(id, r), !r.held.contains(id), !r.driven.contains(id),
              !r.has(status: "possessed", id), !r.has(status: "ordered", id) else { return false }
        return true
    }

    /// A witness weighing the danger of naming someone against the people left at risk.
    private func speaks(_ w: BodyID, against id: BodyID, _ c: TrialCase, _ pressure: Float, _ r: Realm) -> (yes: Bool, why: String) {
        let s = r.souls[w]!, kin = BodyDomain.isKin(w, id, r) || s.lover == id || s.friend == id
        let bereaved = (c.family != 0 && s[.family] == c.family) || (c.victim.map { BodyDomain.isKin(w, $0, r) || s.lover == $0 || s.friend == $0 } ?? false)
        let afraid = r.has(w, "coward") || r.has(status: "afraid", w) || s[.safety] < 0.3
        let duty = r.has(w, "brave") || r.has(w, "strongminded") || has(w, .culture, "lookouts", r)
        var voice: Float = (c.crime == "murder" ? 0.5 : 0.25) + pressure * 0.35
        voice += r.civicResolve(w, toward: id) * 0.28 - r.regard(w, id) * 0.35
        if duty { voice += 0.65 }; if bereaved { voice += 0.7 }
        if afraid { voice -= 1 }; if kin { voice -= 0.75 }
        if !duty && r.groups[c.village]?.leader == id { voice -= 0.35 }
        if voice > 0 { return (true, bereaved ? "I owed it to my own family." : kin ? "I couldn't put my own people above everyone else." : "Someone else could be next.") }
        return (false, kin ? "I wouldn't give up one of my own." : afraid ? "I was afraid of what would happen to me." : "I didn't trust the court with a neighbour's fate.")
    }

    func justiceEvidence(_ t: Tiding, _ saw: [BodyID], _ r: Realm) {
        guard !saw.isEmpty, !t.isYours, t.word != "news", t.event == .stole || t.event == .killed,
              let id = t.other, let victim = t.who, id != victim, let s = r.souls[id], let hurt = r.souls[victim],
              !r.isAtWar(s[.kingdom], hurt[.kingdom]), r.has(victim, tag: .person), !hurt.isEgg,
              answerable(id, in: s[.village], r), !r.has(status: "invisible", id), let p = r.place(id), let at = t.at else { return }
        let murder = t.event == .killed, v = s[.village]
        if murder {
            guard !r.isAlive(victim), t.cause != .hand, t.cause != .age, t.cause != .hunger, t.cause != .sickness,
                  !r.part(GiftsDomain.self).wasAccident(victim, by: id, r) else { return }
            if s.urge == "body.hitback", r.part(BodyDomain.self).more[id]?.foe == victim { return }
        }
        if let pending = s.trialCase, !murder || pending.crime == "murder" { return }
        var c = TrialCase(village: v, crime: murder ? "murder" : "theft", filed: r.time, victim: victim, name: r.say(victim), family: hurt[.family])
        let custom: CivicCustom = murder ? .murder : .justice
        let pressure = r.civicPressure(custom, in: v)
        var filed = false
        for w in saw.sorted() where w != id && w != victim && r.souls[w]?[.village] == v && r.canAct(w) {
            guard let q = r.place(w), simd_distance(q, at) <= 6, simd_distance(q, p) <= r.stats(w)[.sight],
                  r.people.being(w)?.isIndoors == false, !c.witnesses.contains(where: { $0.id == w }) else { continue }
            let choice = speaks(w, against: id, c, pressure, r)
            r.civicChoice(w, custom, in: v, supports: choice.yes)
            if choice.yes { filed = true }
            else { r.civicMemory(w, "I kept quiet. " + choice.why, about: id, mood: -0.1) }
            c.witnesses.append(.init(id: w, saw: true))
        }
        if filed { file(c, against: id, r) }
    }

    /// A finder can bring the ledger, not claim to have seen a killing. The dead may already be gone.
    func accuse(_ accused: BodyID, of crime: String, witness: BodyID, victim: BodyID?, in v: Ref, _ r: Realm) {
        guard crime == "murder", witness != accused, witness != victim, accused != victim, answerable(accused, in: v, r),
              r.canAct(witness), r.souls[witness]?[.village] == v, r.souls[accused]!.kills > 0,
              let p = r.place(accused), let q = r.place(witness), simd_distance(p, q) <= 6 else { return }
        let name: String, family: Ref
        if let victim, let s = r.souls[victim] {
            guard !r.isAlive(victim), r.has(victim, tag: .person), !r.isAtWar(s[.kingdom], r.souls[accused]![.kingdom]) else { return }
            if let by = r.lastBlow[victim]?.by, by != accused { return }
            name = s.called; family = s[.family]
        } else {
            guard let roll = r.souls[accused]?.murders, let last = roll.victims.last, last.id == victim, roll.readers.contains(witness) else { return }
            name = last.name; family = last.family
        }
        let finder = TrialCase.Witness(id: witness, saw: false)
        if var c = r.souls[accused]?.trialCase, c.crime == crime {
            guard c.village == v, c.victim == victim, !c.witnesses.contains(where: { $0.id == witness }) else { return }
            c.witnesses.append(finder); r.souls[accused]?.trialCase = c
        } else {
            file(TrialCase(village: v, crime: crime, filed: r.time, victim: victim, name: name, family: family, witnesses: [finder]), against: accused, r)
        }
    }

    private func file(_ c: TrialCase, against id: BodyID, _ r: Realm) {
        r.souls[id]?.trialCase = c
        r.civicMemory(id, "I was called to answer for \(c.crime). I'm free until the hearing.", about: c.victim, mood: -0.12)
        r.record("\(title(c.village, r)) called a hearing. \(r.say(id)) stands accused of \(c.crime).", at: middle(c.village, r), in: .places, of: .group(c.village), as: .own)
    }

    func justiceMonth(_ v: Ref, _ grown: [BodyID], _ r: Realm) {
        for id in grown {
            guard let c = r.souls[id]?.trialCase, !c.imprisoned, c.village == v, r.time >= c.filed + Realm.month else { continue }
            if r.time >= c.filed + Realm.year {
                r.souls[id]?.trialCase = nil
                r.civicMemory(id, "A year passed without a hearing. They dropped the charge.", about: c.victim, mood: 0.12)
                r.record("The court in \(title(v, r)) could not assemble. The \(c.crime) charge against \(r.say(id)) lapsed.", at: middle(v, r), in: .places, of: .group(v), as: .own)
                continue
            }
            let towns = r.part(TownsDomain.self)
            func present(_ x: BodyID) -> Bool {
                guard r.canAct(x), r.souls[x]?[.village] == v, !r.has(status: "silenced", x), !towns.awaitingPassage(x),
                      let p = r.place(x), simd_distance(p, middle(v, r)) <= 18 else { return false }
                return r.people.being(x)?.isIndoors == false || towns.inside[x] != nil
            }
            guard present(id), answerable(id, in: v, r) else { continue }
            // Neither an interested party nor one of the witnesses can take the bench.
            func mayJudge(_ x: BodyID) -> Bool {
                guard x != id, x != c.victim, r.souls[x]?.isCivicFree == true, r.souls[x]?.trialCase == nil,
                      !c.witnesses.contains(where: { $0.id == x }), present(x), !BodyDomain.isKin(x, id, r),
                      r.souls[x]?.lover != id, c.family == 0 || r.souls[x]?[.family] != c.family else { return false }
                return c.victim.map { !BodyDomain.isKin(x, $0, r) && r.souls[x]?.lover != $0 } ?? true
            }
            let leader = ruler(v, r).flatMap { mayJudge($0) ? $0 : nil }
            guard let judge = leader ?? grown.lazy.filter(mayJudge).min(by: { (r.souls[$0]!.born, $0) < (r.souls[$1]!.born, $1) }) else { continue }
            let local = c.witnesses.filter { r.isAlive($0.id) && r.souls[$0.id]?[.village] == v && r.souls[$0.id]?.isConfined == false }
            let attending = local.filter { present($0.id) }
            if attending.count != local.count { continue }
            hearCase(c, id, judge, attending, r)
        }
    }

    private func hearCase(_ c: TrialCase, _ id: BodyID, _ judge: BodyID, _ witnesses: [TrialCase.Witness], _ r: Realm) {
        let v = c.village, pressure = r.civicPressure(.justice, in: v), s = r.souls[id]!
        var forCharge = 0, opposed = 0, eye = false
        for w in witnesses {
            let choice = speaks(w.id, against: id, c, pressure, r)
            r.civicChoice(w.id, .justice, in: v, supports: choice.yes)
            let line: String
            if choice.yes {
                forCharge += 1; eye = eye || w.saw
                line = w.saw ? "I told the court what I saw." : "I showed the court the record I found."
            } else {
                opposed += 1
                line = BodyDomain.isKin(w.id, id, r) || r.souls[w.id]?.friend == id
                    ? "I spoke in \(r.say(id))'s defence." : "I refused to testify against \(r.say(id))."
            }
            r.civicMemory(w.id, line + " " + choice.why, about: id, mood: -0.08, feeling: choice.yes ? -0.12 : 0.05)
            r.feel(id, for: w.id, choice.yes ? -0.3 : 0.2)
        }
        let admits = forCharge > 0 && r.civicResolve(id, toward: c.victim) + pressure * 0.2 > 0.6
        if admits { r.civicMemory(id, "I admitted what I did to \(c.name).", about: c.victim, mood: -0.15) }
        let proof = forCharge > 0 && (admits || forCharge > opposed && (eye || forCharge >= 2))
        let kind = isKind(judge, r), mercy = r.civicResolve(judge, toward: id) + r.regard(judge, id) * 0.35 - pressure * 0.35
        let hungry = c.crime == "theft" && s[.food] < 0.3
        let conciliatory = kind && c.crime == "theft" && (has(judge, .culture, "peaceable", r) || ways(v, r).contains("peaceable"))
        let pardons = proof && (mercy > 0.85 || (hungry || admits) && (kind || mercy > 0.2) || conciliatory && mercy > 0.15)
        if proof { r.tell(Tiding(.discovered, id, by: judge, at: middle(v, r), word: c.crime, subject: .group(v))) }
        r.civicChoice(judge, .justice, in: v, supports: !pardons)
        let towns = r.part(TownsDomain.self)
        let hall = towns.towns[v]?.builds.first { soundPrison($0, v, r) }
        let outcome: String, thought: String
        if !proof {
            outcome = "acquitted \(s.called)"; thought = opposed > 0 ? "The testimony was disputed." : "There wasn't enough evidence."
            if opposed > 0 && forCharge > 0 { protest(v, "Witnesses refused the court", r) }
        } else if pardons {
            outcome = "refused to imprison \(s.called)"; thought = hungry ? "I wouldn't lock up a hungry neighbour." : admits ? "They admitted the wrong. I chose mercy." : "I chose mercy over prison."
            protest(v, "The judge refused a sentence", r)
        } else if let hall, let door = r.people.footing(near: towns.door(hall, r)) {
            let months = c.crime == "murder" ? 24 : 4
            var term = c; term.judge = judge; term.prison = hall; term.until = r.time + Double(months) * Realm.month
            term.witnesses = witnesses
            removeDuties(id, r)
            r.part(HandDomain.self).tasks[id] = nil; r.cure(id, "follower")
            r.souls[id]?.trialCase = term; r.souls[id]?.task = "In prison"
            r.people.place(id, at: door); towns.enter(id, hall, "", r)
            outcome = "sentenced \(s.called) to \(months) months in the town hall prison"
            thought = admits ? "They admitted it in court." : eye ? "I heard eyewitness testimony." : "Separate witnesses confirmed the record."
        } else { outcome = "let \(s.called) go"; thought = "We had no safe prison." }
        let sentenced = r.souls[id]?.isConfined == true
        if !sentenced { r.souls[id]?.trialCase = nil }
        r.civicMemory(judge, "I \(outcome). " + thought, about: id, mood: -0.05)
        r.civicMemory(id, "Judge \(r.say(judge)) \(sentenced ? "sent me to prison" : "let me go") after the \(c.crime) hearing.", about: judge, mood: sentenced ? -0.45 : 0.2, feeling: sentenced ? -0.35 : 0.18)
        if let victim = c.victim, r.isAlive(victim) {
            r.civicMemory(victim, "I heard the verdict. \(r.say(judge)) \(outcome).", about: judge, mood: sentenced ? 0.1 : -0.12, feeling: sentenced ? 0.15 : -0.12)
        } else if c.family != 0 {
            for kin in r.members[c.family] ?? [] where kin != id && kin != judge && r.isAlive(kin) && r.souls[kin]?[.village] == v {
                r.civicMemory(kin, "At the hearing for \(c.name), \(r.say(judge)) \(outcome).", about: judge, mood: sentenced ? 0.05 : -0.15, feeling: sentenced ? 0.1 : -0.2)
            }
        }
        r.record("At the \(c.crime) hearing in \(title(v, r)), Judge \(r.say(judge)) \(outcome). \(forCharge) testified, \(opposed) refused. “\(thought)”", at: middle(v, r), in: .places, of: .group(v))
    }

    private func soundPrison(_ hall: Ref, _ v: Ref, _ r: Realm) -> Bool {
        guard let h = r.structures[hall] else { return false }
        return h.group == v && h.kind == "hall" && h.fire == 0 && r.part(TownsDomain.self).works(hall, r)
    }

    func prisonTurn(_ id: BodyID, _ r: Realm) {
        guard let s = r.souls[id], let c = s.trialCase, c.imprisoned, !r.driven.contains(id), !r.held.contains(id) else { return }
        let towns = r.part(TownsDomain.self), v = c.village
        guard s[.village] == v, lives(v, r), soundPrison(c.prison, v, r) else { free(id, c, "the prison was lost", r); return }
        guard r.time < c.until else { free(id, c, "the sentence ended", r); return }
        if towns.inside[id]?.thing != c.prison {
            guard let p = r.place(id), simd_distance(p, r.structures[c.prison]!.middle) < 4 else { free(id, c, "the guards lost sight of them", r); return }
            towns.enter(id, c.prison, "", r)
        }
        if !s.urge.isEmpty { r.souls[id]?.urge = ""; r.people.order(id, .stay) }
        if s[.sleep] < 0.25 && !r.has(status: "asleep", id) { r.afflict(id, "asleep", for: 20) }
        let need = min(s[.food], s[.blood], s[.current]); guard need < 0.45 else { return }
        let ration: Good? = need == s[.blood] ? .blood : need == s[.current] ? .current : towns.meal(for: id, s, v, r)
        if let ration, r.take(ration, 1, from: v) { r.part(BodyDomain.self).eat(id, ration, r) }
        else if need < 0.18 { free(id, c, "the village could no longer feed its prisoners", r) }
    }

    func justiceDeparted(_ id: BodyID, _ v: Ref, _ r: Realm) {
        guard let c = r.souls[id]?.trialCase, c.village == v, r.souls[id]?[.village] != v else { return }
        if c.imprisoned { free(id, c, "the court lost authority", r) }
        else { r.souls[id]?.trialCase = nil; r.civicMemory(id, "I left \(title(v, r)) before the hearing.", about: c.victim, mood: -0.05) }
    }

    private func free(_ id: BodyID, _ c: TrialCase, _ why: String, _ r: Realm) {
        r.souls[id]?.trialCase = nil; r.souls[id]?.task = ""
        r.part(TownsDomain.self).leave(id, r)
        if !r.driven.contains(id) && !r.held.contains(id) { r.people.order(id, nil) }
        r.civicMemory(id, "I walked free when \(why).", about: c.judge, mood: 0.25)
        r.record("\(r.say(id)) left prison in \(title(c.village, r)) when \(why).", at: r.place(id), in: .places, of: .group(c.village))
    }

    func justicePages(_ subject: Subject, _ r: Realm) -> [Page.Section] {
        var lines: [Page.Line] = []
        switch subject {
        case let .being(id):
            guard r.isAlive(id), let c = r.souls[id]?.trialCase else { return [] }
            lines.append(.init("Charge", c.crime.capitalized)); lines.append(.init("Court", title(c.village, r), link: .group(c.village)))
            lines.append(.init("Victim", c.name, link: c.victim.flatMap { r.souls[$0] != nil ? .being($0) : nil }))
            if c.imprisoned {
                lines.append(.init("Town hall prison", "\(max(0, Int(((c.until - r.time) / Realm.month).rounded(.up)))) months left", link: .structure(c.prison)))
                if let j = c.judge, r.souls[j] != nil { lines.append(.init("Judge", r.say(j), link: .being(j))) }
            } else { lines.append(.init("Awaiting hearing", "Free pending judgment")) }
            for w in c.witnesses where r.isAlive(w.id) { lines.append(.init(w.saw ? "Eyewitness" : "Found evidence", r.say(w.id), link: .being(w.id))) }
        case let .group(v):
            guard r.groups[v]?.kind == .village else { return [] }
            for id in r.members[v] ?? [] where r.isAlive(id) {
                if let c = r.souls[id]?.trialCase, c.village == v { lines.append(.init(c.imprisoned ? "In prison" : "Awaiting hearing", "\(r.say(id)) · \(c.crime)", link: .being(id))) }
            }
        default: break
        }
        return lines.isEmpty ? [] : [.init("Court", lines)]
    }
}
