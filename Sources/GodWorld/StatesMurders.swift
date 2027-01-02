import simd
import WorldSim

/// A private roll of grudges. Each name crossed off keeps a spark image of the deed.
struct MurderPattern: Codable, Sendable {
    struct Victim: Codable, Sendable {
        var id: BodyID?, name: String, family: Ref, year: Double
    }
    enum Stage: String, Codable, Sendable { case following, seen, ready, struck }
    var village: Ref, target: BodyID?, stage = Stage.following
    var victims: [Victim] = [], readers: [BodyID] = []
    var seal: Float = 0, exposed = false, stopped: String?

    mutating func remap(_ now: (BodyID?) -> BodyID?) {
        target = now(target); readers = readers.compactMap { now($0) }
        for i in victims.indices { victims[i].id = now(victims[i].id) }
    }
}

extension StatesDomain {
    static let murderUrge = Urge("states.shadow", "Following a grudge", "One more name on a private roll.", .wish, weight: 5, rest: 3, common: false,
                                if: [.belongs(.village), .not(.me(.child)), .not(.need(.safety, below: 0.5))])

    private func holdsScore(_ s: Soul) -> Bool {
        s.traits.contains("wicked") || s.traits.contains("bloodthirsty") || s.traits.contains("coldhearted")
    }

    private func closeTo(_ id: BodyID, _ o: BodyID, _ r: Realm) -> Bool {
        guard let a = r.souls[id], let b = r.souls[o] else { return false }
        return a.friend == o || a.lover == o || BodyDomain.isKin(id, o, r) || (a[.family] != 0 && a[.family] == b[.family])
    }

    private func onFoot(_ id: BodyID, _ r: Realm) -> Bool {
        r.canAct(id) && r.people.being(id)?.isIndoors == false && !r.has(status: "ordered", id)
            && !r.has(status: "frozen", id) && !r.has(status: "carried", id)
    }

    /// A quarrel's bruises do not count. Once the first grudge has been settled this way,
    /// a smaller wrong can be enough. A new friendship or a kindness can still undo the plan.
    private func grievance(_ id: BodyID, _ s: Soul, _ o: BodyID, _ r: Realm) -> Float? {
        let wrong = -(s.feelings[o] ?? 0) - (s.bruises?[o] ?? 0)
        guard wrong > 0.15, o != id, let x = r.souls[o], x[.village] == s[.village], x[.army] == 0,
              isAdult(o, r), !x.isConfined, Lore.species[x.species]?.isSapient == true, !closeTo(id, o, r),
              !r.isAtWar(s[.kingdom], x[.kingdom]), !s.traits.contains("peaceful"), !s.traits.contains("dove") else { return nil }
        var pull = wrong - 0.5 * r.civicResolve(id, toward: o)
        if s.murders?.victims.isEmpty == false { pull += 0.18 }
        if has(id, .culture, "peaceable", r) { pull -= 0.18 }
        if s.memories.contains(where: { $0.event == .killed && $0.other == o }) { pull += 0.2 }
        return pull >= 0.76 ? pull : nil
    }

    private func stopRoll(_ id: BodyID, _ why: String, _ r: Realm) {
        guard var m = r.souls[id]?.murders, m.stopped == nil else { return }
        r.civicMemory(id, why, about: m.target, mood: -0.12)
        m.stopped = why; m.target = nil; r.souls[id]?.murders = m; r.renew(id)
    }

    func murderMonth(_ v: Ref, _ grown: [BodyID], _ r: Realm) {
        for id in grown {
            guard let s = r.souls[id], s.murders != nil || (!s.feelings.isEmpty && holdsScore(s)), s[.village] == v, r.isAlive(id) else { continue }
            if let m = s.murders {
                if m.village != v { stopRoll(id, "I left the old scores behind when I moved.", r); continue }
                if let c = s.trialCase {
                    stopRoll(id, "They called me to a hearing. No more names.", r)
                    if let last = m.victims.last, c.crime == "murder", c.victim == last.id { r.souls[id]?.murders?.exposed = true }
                    continue
                }
                if !m.exposed, !m.victims.isEmpty, readRoll(id, m, r) { continue }
                if m.stopped != nil { continue }
                if !holdsScore(s) || !s.isCivicFree || s[.army] != 0 || s[.plot] != 0 {
                    stopRoll(id, "My life has changed. I have put the roll away.", r); continue
                }
            }
            guard s.isCivicFree, s.trialCase == nil, s[.army] == 0, s[.plot] == 0, r.canAct(id), r.can(id, .reason), r.can(id, .memory),
                  !s.hushed.contains(Self.murderUrge.id), r.stats(id)[.wits] >= 5, !r.has(status: "fighting", id) else { continue }
            if let m = s.murders, let o = m.target {
                guard grievance(id, s, o, r) != nil else { stopRoll(id, "I crossed out the grudge instead of the name.", r); continue }
                if m.stage == .seen { r.souls[id]?.murders?.stage = .ready }
                continue
            }
            var worst: (pull: Float, who: BodyID)?
            for (o, feeling) in s.feelings where feeling < -0.15 {
                guard let pull = grievance(id, s, o, r), s.murders?.victims.contains(where: { $0.id == o }) != true else { continue }
                if let w = worst, w.pull > pull || (w.pull == pull && w.who < o) { continue }
                worst = (pull, o)
            }
            guard let o = worst?.who else { continue }
            var m = s.murders ?? MurderPattern(village: v)
            m.target = o; m.stage = .following; r.souls[id]?.murders = m; r.renew(id)
            let line = m.victims.isEmpty ? "I wrote down the name I cannot forgive: \(r.say(o))." : "I know what to do about \(r.say(o)). I have done it before."
            r.civicMemory(id, line, about: o, mood: -0.05)
        }
    }

    /// Two encounters, with a village reckoning between them. This wish competes with
    /// work, ordinary fights and the need to eat; the monthly chore never moves a body.
    func shadow(_ id: BodyID, _ r: Realm) -> Pursuit {
        guard let s = r.souls[id], let m = s.murders, let o = m.target, m.stage == .following || m.stage == .ready,
              s[.village] == m.village, lives(m.village, r), s.isCivicFree, s.trialCase == nil, s[.army] == 0, s[.plot] == 0,
              onFoot(id, r), onFoot(o, r), !s.hushed.contains(Self.murderUrge.id), !r.has(status: "fighting", id), !r.has(status: "fighting", o),
              r.can(id, .reason), r.can(id, .memory), !r.has(status: "invisible", o),
              let p = r.place(id), let q = r.place(o), holdsScore(s), grievance(id, s, o, r) != nil else { return .failed }
        let d = simd_distance(p, q), stats = r.stats(id)
        guard d <= stats[.sight], s.puff >= 0.3, stats[.wits] >= 5 else { return .failed }
        if d > 1.4 {
            guard spent(Self.murderUrge.id, id, r) < Realm.month else { return .done }
            go(id, q, run: false, r); return .going
        }
        busy[id] = nil
        if m.stage == .following {
            r.souls[id]?.murders?.stage = .seen; r.souls[id]?.puff -= 0.12; return .done
        }
        var company = 0, defender: BodyID?
        for w in near(q, 3, r) where w != id && w != o && onFoot(w, r) {
            company += 1
            let loyal = closeTo(w, o, r) || r.regard(w, o) > 0.55
            if (loyal || r.has(w, "brave") || r.has(w, "suspicious")) && r.civicResolve(w, toward: o) > (loyal ? 0 : 0.2) {
                defender = min(defender ?? w, w)
            }
        }
        if let w = defender {
            stopRoll(id, "\(r.say(w)) stood between us. I put the roll away.", r)
            r.civicMemory(w, "I stepped between \(r.say(id)) and \(r.say(o)).", about: id, mood: -0.12, feeling: -0.35)
            r.civicMemory(o, "\(r.say(w)) came to my defence.", about: w, mood: 0.12, feeling: 0.35)
            r.feel(o, for: id, -0.4); r.tell(Tiding(.foiled, id, by: w, at: q, word: "grudge", subject: .group(m.village)))
            return .done
        }
        guard company < 2 else { return .done }
        r.souls[id]?.puff -= 0.3
        r.harm(o, 8 * stats[.damage] + 4 * stats[.wits], .crush, by: id)
        if r.isAlive(o) {
            stopRoll(id, "\(r.say(o)) survived and knows what I tried to do.", r)
            r.civicMemory(o, "\(r.say(id)) tried to kill me. I got away.", about: id, mood: -0.5, feeling: -0.9)
            r.souls[o]?[.safety] = 0.1
        } else { r.souls[id]?.murders?.stage = .struck }
        return .done
    }

    /// Only a death caused by the committed action above counts. An ordinary fight
    /// with the very same person while the plan is brewing is not part of the roll.
    func murderEvidence(_ t: Tiding, _ saw: [BodyID], _ r: Realm) {
        guard t.event == .killed, t.cause == .crush, !t.isYours, let id = t.other, let o = t.who,
              var m = r.souls[id]?.murders, m.stage == .struck, m.target == o else { return }
        let name = r.say(o)
        m.victims.append(.init(id: o, name: name, family: r.souls[o]?[.family] ?? 0, year: r.years))
        m.target = nil; m.stage = .following
        m.readers = saw.filter { r.canAct($0) && r.people.being($0)?.isIndoors == false }
        m.seal = 0
        if let s = r.souls[id], s.spark >= 0.3 {
            r.souls[id]?.spark -= 0.3; m.seal = 5 + r.stats(id)[.stealth]
        }
        r.souls[id]?.murders = m; r.renew(id)
        r.civicMemory(id, "I killed \(name). The roll still shows it happening.", about: o, mood: -0.18)
        if let w = m.readers.lazy.filter({ !r.has(status: "invisible", $0) }).min() {
            stopRoll(id, "\(r.say(w)) was there. I cannot do this again.", r)
        }
    }

    /// Not a public death notice. Someone must actually get close enough to read
    /// the roll. Each new image makes the whole pattern harder to conceal.
    private func readRoll(_ id: BodyID, _ roll: MurderPattern, _ r: Realm) -> Bool {
        guard let last = roll.victims.last, last.id.map(r.isAlive) != true, onFoot(id, r), let p = r.place(id),
              !r.has(status: "invisible", id) else { return false }
        let v = roll.village, pressure = r.civicPressure(.murder, in: v)
        var exposed = false
        for w in near(p, 2, r).sorted() where w != id && !roll.readers.contains(w) {
            guard let s = r.souls[w], s[.village] == v, onFoot(w, r), r.can(w, .reason), !r.has(status: "silenced", w) else { continue }
            let bereaved = last.family != 0 && s[.family] == last.family || last.id.map { closeTo(w, $0, r) } == true
            var notice = r.stats(w)[.wits] + Float(roll.victims.count - 1) * 2
            if bereaved || s.traits.contains("suspicious") || has(w, .culture, "keepers", r) { notice += 4 }
            guard notice >= 4 + roll.seal else { continue }
            r.souls[id]?.murders?.readers.append(w)
            let attached = closeTo(w, id, r) || r.regard(w, id) > 0.6
            var speak = r.civicResolve(w, toward: last.id) + 0.45 * pressure
            if bereaved || s.traits.contains("straight") { speak += 0.55 }
            if attached { speak -= 0.75 }
            if s.traits.contains("coward") || s[.safety] < 0.4 { speak -= 0.4 }
            if has(w, .culture, "gossips", r) { speak += 0.15 }
            let reports = speak >= 0
            r.civicChoice(w, .murder, in: v, supports: reports)
            if !reports {
                let why = attached ? "I could not give up someone I love." : "I was afraid to speak."
                r.civicMemory(w, "I saw \(last.name) die on the roll. \(why)", about: id, mood: -0.28, feeling: -0.16)
                continue
            }
            r.civicMemory(w, "I showed the village how \(last.name) died on \(r.say(id))’s roll.", about: id, mood: -0.18, feeling: -0.65)
            r.feel(id, for: w, -0.35)
            accuse(id, of: "murder", witness: w, victim: last.id, in: v, r)
            if !exposed {
                r.tell(Tiding(.discovered, id, by: w, at: p, word: "murder", subject: .group(v)))
                let names = roll.victims.map(\.name).joined(separator: ", ")
                r.record("\(r.say(w)) exposed \(r.say(id))’s roll of murders: \(names).", 0xD1493F, at: p, in: .places, of: .group(v))
                exposed = true
            }
        }
        if exposed {
            r.souls[id]?.murders?.exposed = true
            stopRoll(id, "The village has seen my roll.", r)
        }
        return exposed
    }

    func murderPages(_ subject: Subject, _ r: Realm) -> [Page.Section] {
        guard case let .being(id) = subject, let m = r.souls[id]?.murders else { return [] }
        var lines = [Page.Line("Village", title(m.village, r), link: .group(m.village))]
        if let why = m.stopped { lines.append(.init("Stopped", why)) }
        else if let o = m.target, r.isAlive(o) {
            lines.append(.init(m.stage == .ready ? "Intends to kill" : "Following", r.say(o), link: .being(o)))
        } else { lines.append(.init("Now", "Nursing old grudges")) }
        if !m.victims.isEmpty {
            lines.append(.init("Evidence", m.exposed ? "Reported" : m.seal > 0 ? "Sealed spark images" : "Unsealed spark images"))
            for x in m.victims {
                let link = x.id.flatMap { r.souls[$0] == nil ? nil : Subject.being($0) }
                lines.append(.init("Killed · \(Words.date(x.year))", x.name, link: link))
            }
        }
        return [.init(m.victims.count > 1 ? "Serial murders" : "A private roll", lines)]
    }
}
