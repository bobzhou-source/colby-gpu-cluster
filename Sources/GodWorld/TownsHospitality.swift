import simd
import WorldSim

extension StatesDomain {
    // The hungry traveller asks at the common fire, not from the other side of the map.
    // Being refused there doesn't prevent somebody nearby from sharing their own supper.
    func hospitalityMonth(_ v: Ref, _ grown: [BodyID], _ r: Realm) {
        guard r.isLaw("body.hunger"), r.laws["hand.run.towns"] != false, !grown.isEmpty,
              let town = r.groups[v], town.ended == nil, !r.part(GiftsDomain.self).isShut(v, r) else { return }
        var visitor: BodyID?, hunger: Float = 0.22
        r.people.near(town.middle, 5) { body in
            let id = body.id
            guard !body.isDead, !body.isIndoors, let s = r.souls[id], s[.village] != v, !s.isEgg, !s.isConfined,
                  s[.food] < hunger || (s[.food] == hunger && visitor.map { id < $0 } == true),
                  !r.held.contains(id), !r.driven.contains(id), r.isAlive(id), r.has(id, tag: .person),
                  s.statuses["asleep"] == nil, s.statuses["frozen"] == nil, s.statuses["mustered"] == nil,
                  !isFoe(id, of: town.parent, r) else { return true }
            visitor = id; hunger = s[.food]; return true
        }
        let pantry = r.part(TownsDomain.self)
        guard let guest = visitor, let s = r.souls[guest], let p = r.place(guest),
              let meal = pantry.meal(for: guest, s, v, r), meal.isFood else { return }
        let hosts = grown.compactMap { id -> (BodyID, Float)? in
            guard let q = r.place(id), simd_distance_squared(q, p) <= 9, let h = r.souls[id], h[.village] == v,
                  h[.food] > 0.25, h.isCivicFree, h.statuses["mustered"] == nil, h.statuses["burning"] == nil,
                  r.people.being(id)?.isIndoors == false, r.canAct(id) else { return nil }
            return (id, simd_distance_squared(q, p))
        }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
        guard let first = hosts.first?.0 else { return }
        let mouths = pantry.eaters(folk(v, r), r)
        let short = TownsDomain.share(meal, mouths) > 0 && (town.numbers["famine"] != nil || pantry.meals(v, mouths, r) <= mouths.values.reduce(0, +))
        let precedent = r.civicPressure(.hospitality, in: v), custom = Float(way(.strangers, v, r)) / 50
        let guestName = r.say(guest)
        for (host, _) in hosts {
            guard let h = r.souls[host] else { continue }
            let kin = BodyDomain.isKin(host, guest, r) || h.friend == guest || h.lover == guest
            let old = onceAGuest(h), owes = old?.other == guest
            let need: Float = hunger < 0.1 ? 0.25 : 0
            let welcome = custom + precedent * 0.35 + r.civicResolve(host, toward: guest) + need
            let caution: Float = short ? 0.55 : -0.1
            let shares = owes || kin || welcome > caution || (old != nil && !short && r.regard(host, guest) >= 0)
            if !shares {
                guard host == first else { continue }
                r.civicChoice(host, .hospitality, in: v, supports: false)
                let reason = short ? "There isn't a supper here for everyone." : "I wouldn't open our stores to \(guestName)."
                r.civicMemory(host, reason, about: guest, mood: -0.04)
                r.civicMemory(guest, "\(r.say(host)) turned me away hungry.", about: host, mood: -0.08, feeling: -0.1)
                r.note("hospitality.refused"); continue
            }
            guard r.take(meal, 1, from: v) else { return }
            pantry.eat(guest, meal, p, r)
            r.tell(Tiding(.gave, guest, by: host, at: p, word: meal.rawValue))
            r.civicChoice(host, .hospitality, in: v, supports: true)
            let name = r.say(host)
            if r.can(guest, .memory), onceAGuest(s)?.other != host {
                var m = Memory(event: .gave, other: host, name: name, year: r.years, weight: 0.95)
                m.what = "\(name) fed me when I had nowhere to eat in \(town.name)."; m.at = p; r.remember(guest, m)
            }
            let thought: String
            if owes { thought = "\(guestName) once fed me. Today it was my turn." }
            else if kin { thought = "I know \(guestName). I couldn't turn them away." }
            else if let old { thought = "I fed \(guestName) as \(old.name) once fed me." }
            else { thought = "I shared our \(meal.rawValue) with \(guestName)\(short ? ", though we're short ourselves" : "")." }
            r.civicMemory(host, thought, about: guest, mood: 0.08, feeling: 0.05)
            r.groups[v]?.numbers["hospitality.meals", default: 0] += 1; r.note("hospitality.shared")
            if host != first {
                r.feel(first, for: host, short ? -0.15 : -0.04); r.note("hospitality.intervened")
                r.record("\(r.say(first)) turned \(guestName) away. \(name) shared the village's \(meal.rawValue) anyway.", at: p, in: .places, of: .being(host), as: .own, also: v)
            }
            return
        }
    }

    func onceAGuest(_ s: Soul) -> Memory? { s.memories.last { $0.event == .gave && $0.what != nil } }

    func hospitalityPages(_ subject: Subject, _ r: Realm) -> [Page.Section] {
        switch subject {
        case let .being(id):
            guard let s = r.souls[id], let m = onceAGuest(s) else { return [] }
            let host = m.other.flatMap { r.souls[$0] == nil ? nil : $0 }
            return [.init("On the road", [.init("Fed me", host.map(r.say) ?? m.name, link: host.map(Subject.being))])]
        case let .group(v):
            let n = Int(num(v, "hospitality.meals", r)); guard n > 0 else { return [] }
            return [.init("At the common fire", [.init("Meals shared with travellers", "\(n)")])]
        default: return []
        }
    }
}
