import simd
import WorldSim

extension BodyDomain {
    // Public expectations matter less to somebody used to standing apart. A family's own
    // upbringing can differ from that of the village where they now live.
    private func expectations(_ id: BodyID, in v: Ref, _ r: Realm) -> Float {
        let states = r.part(StatesDomain.self), ways = states.ways(v, r)
        var publicView = 0.35 * r.civicPressure(.kin, in: v)
        if ways.contains("youthfirst") { publicView += 0.15 }
        if ways.contains("eldersfirst") { publicView -= 0.1 }
        if r.has(id, "strongminded") { publicView *= 0.2 }
        if states.has(id, .culture, "youthfirst", r) { publicView += 0.2 }
        if states.has(id, .culture, "eldersfirst", r) { publicView -= 0.1 }
        return publicView
    }

    private func familyChoice(_ id: BodyID, _ line: String, about other: BodyID?, in v: Ref, supports: Bool, mood: Float, feeling: Float = 0, _ r: Realm) {
        more[id, default: More()].kinStory = line
        r.civicMemory(id, line, about: other, mood: mood, feeling: feeling)
        r.civicChoice(id, .kin, in: v, supports: supports)
    }

    /// A relative has to be present, able and willing to take a turn. A frightened
    /// parent can turn away help from someone who has hurt them.
    private func watch(_ id: BodyID, partner: BodyID?, against threat: BodyID?, in v: Ref, _ r: Realm) -> BodyID? {
        guard let p = r.place(id), let s = r.souls[id] else { return nil }
        for (other, _) in r.around(p, 3) where other != id && other != threat {
            guard other == partner || other == s.lover || other == s.friend || Self.isKin(other, id, r),
                  r.canAct(other), r.can(other, .reason), let helper = r.souls[other], helper[.sleep] > 0.2 else { continue }
            if threat == nil, (s.feelings[other] ?? 0) < -0.25 || s.traits.contains("suspicious") && r.regard(id, other) <= 0 { continue }
            let risk: Float = threat == nil ? 0.15 : 0.4
            let duty: Float = other == partner || Self.isKin(other, id, r) ? 0.2 : 0
            if r.civicResolve(other, toward: id) + duty + expectations(other, in: v, r) > risk { return other }
        }
        return nil
    }

    /// Only the person carrying can decide. Illness and having gone without food for
    /// some time can change a plan made when the family was well and fed.
    func considerPregnancy(_ id: BodyID, _ s: Soul, _ m: More, _ r: Realm) {
        let v = s[.village]
        let hungry = s[.food] < 0.22 && (s.nutrition ?? 1) < 0.4 && m.ration == nil && m.waitingFor == nil
            && r.isLaw("body.hunger") && r.groups[v]?.numbers["famine"] != nil
        let ill = r.has(status: "sick", id) && (r.people.being(id)?.health ?? 1) < 0.35
        guard hungry || ill, r.has(status: "pregnant", id), r.canAct(id), r.can(id, .reason) else { return }
        let partner = m.sire.flatMap { r.isAlive($0) ? $0 : nil }
        let helper = watch(id, partner: partner, against: nil, in: v, r)
        if !ill, helper == nil, r.part(TownsDomain.self).meal(for: id, s, v, r) != nil { return }
        let why = ill ? "I was seriously ill" : "I had gone hungry through the famine"
        var prospect = expectations(id, in: v, r) + 0.25 * r.civicResolve(id, toward: partner)
        if let partner { prospect += 0.3 * (s.feelings[partner] ?? 0) }
        if s.traits.contains("fertile") || s.traits.contains("sunny") { prospect += 0.45 }
        if s.children > (m.buried ?? 0) { prospect -= 0.15 }
        if ill && hungry { prospect -= 0.3 }
        if helper != nil { prospect += 0.5 }
        guard prospect > 0.18 else {
            finishPregnancy(id, r)
            let reason = s.children > (m.buried ?? 0) ? "I chose to end my pregnancy to care for my family." : "I chose to end my pregnancy."
            familyChoice(id, "\(why). \(reason)", about: nil, in: v, supports: false, mood: 0.04, r)
            return
        }
        more[id]?.carriedOn = true
        var decision = "I chose to carry on with my pregnancy."
        if let helper {
            r.souls[helper]?[.sleep] -= 0.2; r.souls[id]?[.company] += 0.25
            // Use a carried supper or a meal actually at hand, never somebody else's delivery.
            var supper: Good?
            if hungry, more[helper]?.feeding == nil, let meal = more[helper]?.ration, BodyFoods.suits(meal, r.diet(id)) {
                supper = meal; more[helper]?.ration = nil
            } else if hungry, let place = r.place(id), let town = r.groups[v], simd_distance(place, town.middle) < 3,
                      let meal = r.part(TownsDomain.self).meal(for: id, s, v, r), r.take(meal, 1, from: v) { supper = meal }
            if let supper { eat(id, supper, r); r.tell(Tiding(.gave, id, by: helper, at: r.place(id), word: supper.rawValue)) }
            let work = supper == nil ? "stayed up with" : "stayed up to feed"
            familyChoice(helper, "I \(work) \(r.say(id)) through a difficult pregnancy.", about: id, in: v, supports: true, mood: 0.06, feeling: 0.15, r)
            decision = "With help from \(r.say(helper)), I chose to continue my pregnancy."
        }
        familyChoice(id, "\(why). \(decision)", about: helper, in: v, supports: true, mood: 0.08, feeling: helper == nil ? 0 : 0.3, r)
    }

    /// One decision at a real delivery, not one per sibling. A parent who has already
    /// decided to carry on won't turn on the child; the other parent still has a will.
    func atCradle(_ child: BodyID, mother: BodyID, father: BodyID?, promised: Bool, _ r: Realm) {
        guard let v = r.souls[child]?[.village], r.groups[v]?.numbers["famine"] != nil,
              r.isLaw("body.hunger"), r.has(child, tag: .person), r.isAlive(child) else { return }
        var choice: (who: BodyID, care: Float)?
        for case let parent? in [mother, father] {
            guard !(parent == mother && promised), let s = r.souls[parent], s[.village] == v,
                  s[.food] < 0.15, (s.nutrition ?? 1) < 0.32, r.canAct(parent), r.can(parent, .reason),
                  r.far(child, parent) < 2, more[parent]?.ration == nil,
                  r.part(TownsDomain.self).meal(for: parent, s, v, r) == nil else { continue }
            let partner = parent == mother ? father : mother
            let hatred = partner.map { (s.feelings[$0] ?? 0) < -0.5 } ?? false
            var care = r.civicResolve(parent, toward: child) + expectations(parent, in: v, r)
            if (more[parent]?.buried ?? 0) > 0 { care += 0.55 }
            let cruel = r.has(parent, tag: .cruel)
            if hatred { care -= 0.35 }
            if cruel { care -= 0.35 }
            // Hunger and custom alone do not make a parent violent.
            if !hatred && !cruel { care = max(0, care) }
            if care < (choice?.care ?? .infinity) { choice = (parent, care) }
        }
        guard let (parent, care) = choice else { return }
        let protects = care >= 0
        if let keeper = protects ? parent : watch(child, partner: nil, against: parent, in: v, r) {
            r.souls[keeper]?[.sleep] -= 0.2
            r.afflict(child, "shielded", for: 12); r.feel(child, for: keeper, 0.4)
            let reason = (more[parent]?.buried ?? 0) > 0 ? "I had already lost a child." : "There was nothing left to eat."
            let line = protects ? "\(reason) I kept watch over my newborn through the famine." : "I stood up to \(r.say(parent)) and kept the baby safe during the famine."
            familyChoice(keeper, line, about: protects ? child : parent, in: v, supports: true, mood: protects ? 0.12 : -0.12, feeling: protects ? 0.2 : -0.6, r)
            if !protects {
                familyChoice(parent, "I turned on my newborn in the famine. \(r.say(keeper)) stopped me.", about: keeper, in: v, supports: false, mood: -0.35, feeling: -0.25, r)
                r.record("\(r.say(keeper)) stepped in to protect a newborn during the famine.", at: r.place(child), in: .places, of: .being(keeper))
            }
            return
        }
        r.harm(child, 2 * max(1, r.stats(child)[.health]), .crush, by: parent)
        let killed = !r.isAlive(child)
        let line = killed ? "I killed my newborn during the famine." : "I tried to kill my newborn during the famine. The child survived."
        familyChoice(parent, line, about: child, in: v, supports: false, mood: -0.55, r)
        if killed { r.record("A newborn died by a parent's hand during the famine in \(r.groups[v]!.name).", at: r.place(child), in: .places, of: .group(v)) }
    }
}

extension StatesDomain {
    func kinPages(_ subject: Subject, _ r: Realm) -> [Page.Section] {
        guard case let .being(id) = subject, let s = r.souls[id], let line = r.part(BodyDomain.self).more[id]?.kinStory,
              let memory = s.memories.last(where: { $0.what == line }) else { return [] }
        var lines = [Page.Line(line)]
        if let other = memory.other, r.souls[other] != nil { lines.append(.init("Remembered", r.say(other), link: .being(other))) }
        if let village = r.groups[s[.village]], village.ended == nil { lines.append(.init("Home", village.name, link: .group(village.id))) }
        return [Page.Section("Family in crisis", tab: "Mind", lines)]
    }
}
