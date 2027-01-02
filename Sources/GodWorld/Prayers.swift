import Foundation
import simd
import VoxelEngine
import WorldSim

// What people ask of you when their own hands are not enough, and what becomes of them when you do, or do not.

/// Something somebody is asking of you right now.
public struct Prayer: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case fire, foes, hunger, illness, death, drought, war, child, grudge, small }
    public var id: Ref, kind: Kind, asker: BodyID, village: Ref, words: String, power: String?, place: SIMD2<Float>, since: Double
    /// Who has knelt for it besides the one who asks.
    public var with: [BodyID] = []
    public var others: Int { with.count }
    /// Whom it is about: the sick child, the dead one, the enemy, the other half of a couple.
    var about: BodyID?
    /// Your last deed there that helps with this, and since when it does.
    var helped: Int?, helpedAt: Double?
    /// The deed of yours that struck them while they were asking.
    var hurt: Int?
    /// Who asks and what for, in words that outlive both: "Ann", "rain".
    var name: String?, wish: String?
    /// The plate was put away. They go on praying.
    public var isIgnored = false
    /// It was put before you, out of all that is asked; and you have set eyes on it, there or on somebody's page.
    var isCalled: Bool?, isSeen: Bool?
    var isCalling: Bool { isCalled == true && !isIgnored }
    /// Where the one it is about lies buried.
    var grave: Ref?
}

/// A prayer as the screen shows it.
public struct PrayerSight: Sendable, Equatable, Identifiable {
    public var id: Ref, words: String, name: String, line: String, power: String?, powerName: String?, subject: Subject, place: SIMD2<Float>
    /// The same as in `Happening`.
    public var portrait: UInt8?, look: UInt16?, coat: UInt32?, metal: UInt32?
    public var isGrave: Bool, isIgnored: Bool
    /// Worth a plate. The others are heard in the village and written in the book.
    public var isCalling = true
    /// What would count, where the words alone do not say it.
    public var hint: String?
    public init(id: Ref, words: String, name: String, line: String, power: String? = nil, powerName: String? = nil, subject: Subject, place: SIMD2<Float>, portrait: UInt8? = nil, look: UInt16? = nil, coat: UInt32? = nil, metal: UInt32? = nil, isGrave: Bool = false, isIgnored: Bool = false, isCalling: Bool = true, hint: String? = nil) {
        (self.id, self.words, self.name, self.line, self.power, self.powerName, self.subject, self.place) = (id, words, name, line, power, powerName, subject, place)
        (self.portrait, self.look, self.coat, self.metal, self.isGrave, self.isIgnored) = (portrait, look, coat, metal, isGrave, isIgnored)
        (self.isCalling, self.hint) = (isCalling, hint)
    }
}

extension Prayer.Kind {
    /// What a whole place can kneel for together. The rest is one person's own business.
    var isShared: Bool { switch self { case .fire, .foes, .hunger, .illness, .drought, .war: true; default: false } }
    /// Everything of yours that can help with it, by the beginning of its name. The first is what the plate offers.
    var remedies: [String] { switch self {
    case .fire: ["sky.rain", "sky.snow", "gifts.rain", "land.water", "land.coolant"]
    case .foes: ["sky.lightning", "sky.great", "hand.kill", "hand.erase", "hand.army", "states.peace", "gifts.", "ruin."]
    case .hunger: ["land.plant.fruit", "land.plant.", "land.compost", "gifts.feed", "gifts.feast", "gifts.rain", "sky.rain", "sky.seeds", "hand.group.good", "hand.thing.good"]
    case .illness: ["gifts.cure", "gifts.light", "gifts.vaccinate", "hand.heal", "hand.be.heal", "hand.be.cleanse", "hand.be.status"]
    case .death: ["hand.revive", "gore.raise", "hand.be.heal"]
    case .drought: ["sky.rain", "gifts.rain", "land.water"]
    case .war: ["gifts.bless", "states.peace", "hand.be.status"]
    case .child: ["hand.stork", "hand.be.birth"]
    case .grudge: ["gifts.curse", "gifts.", "sky.lightning", "sky.great", "hand.kill", "hand.erase", "hand.be.", "ruin."]
    case .small: ["hand.spawn."]
    } }
    /// How long they go on hoping: half a year, and for a child a whole one.
    var patience: Double { self == .child ? Realm.year : Realm.year / 2 }
    /// How long before a place asks for the same again, in years.
    var rest: Double { switch self { case .fire, .foes: 0.25; case .hunger, .illness, .death, .war: 1; case .drought: 1.5; default: 3 } }
    /// Where helping takes more than one click in the right place.
    func hint(_ whom: String) -> String? { switch self {
    case .hunger: "Anything to eat helps, and so does rain. Their store has to fill again."
    case .drought: "All their fields have to get wet, not just a corner."
    case .death: "Bring \(whom) back at the grave, while it is fresh."
    case .war: "The blessing is for the one who asks. Peace will do as well."
    default: nil
    } }
    /// A life hangs on it.
    var isGrave: Bool { switch self { case .fire, .foes, .hunger, .illness, .death: true; default: false } }
}

extension Realm {
    /// What is asked of you, the gravest first.
    public var prayers: [Prayer] { part(HandDomain.self).prayers }
}

extension Desk {
    /// The same as `view.prayers`.
    public var prayers: [PrayerSight] { mail.withLockUnchecked { $0.view.prayers } }
    /// Puts the plate away, also while the world stands still. The prayer itself goes on.
    public func ignorePrayer(_ id: Ref) { mail.withLockUnchecked { m in
        m.ignored.append(id)
        for i in m.view.prayers.indices where m.view.prayers[i].id == id { m.view.prayers[i].isIgnored = true }
    } }
    /// The player has it before its eyes.
    public func sawPrayer(_ id: Ref) { mail.withLockUnchecked { if !$0.seen.contains(id) { $0.seen.append(id) } } }
    /// Nobody starts a conversation with somebody who has both hands full.
    public func holds(_ isHolding: Bool) { mail.withLockUnchecked { $0.isHandFull = isHolding } }
}

extension HandDomain {
    func ignore(_ ids: [Ref], _ r: Realm) {
        for i in prayers.indices where ids.contains(prayers[i].id) {
            if prayers[i].isCalling { quietSince = r.time }
            prayers[i].isIgnored = true; prayers[i].isSeen = true
        }
    }
    func saw(_ ids: [Ref]) { for i in prayers.indices where ids.contains(prayers[i].id) { prayers[i].isSeen = true } }

    func sights(_ r: Realm) -> [PrayerSight] {
        prayers.compactMap { x in
            guard let s = r.souls[x.asker], let b = r.people.being(x.asker) else { return nil }
            let town = r.groups[x.village]?.name, crowd = x.others == 0 ? nil : "with \(Self.few(x.others)) \(x.others == 1 ? "other" : "others")"
            let wear = r.builds[x.asker]
            // Where help has to go, which is not always where they kneel.
            let place: SIMD2<Float> = switch x.kind {
            case .fire, .foes, .drought, .death: x.place
            case .illness, .grudge: x.about.flatMap { r.place($0) } ?? x.place
            default: SIMD2(b.place.x, b.place.y)
            }
            return PrayerSight(id: x.id, words: x.words, name: s.displayName, line: [town, crowd].compactMap { $0 }.joined(separator: ", ").capitalizedFirst,
                power: x.power, powerName: x.power.flatMap { p in Realm.powers.first { $0.id == p }?.name },
                subject: .being(x.asker), place: place, portrait: b.kind.rawValue, look: b.look,
                coat: wear.flatMap { $0.coat == 0 ? nil : $0.coat }, metal: wear.flatMap { $0.metal == 0 ? nil : $0.metal },
                isGrave: x.kind.isGrave, isIgnored: x.isIgnored, isCalling: x.isCalling,
                hint: x.village == 0 && x.kind == .hunger ? nil : x.kind.hint(whom(x, r)?.displayName ?? "the dead"))
        }
    }
}

// MARK: What is wrong

extension HandDomain {
    /// Once a second the open prayers and the places in trouble; once a month everybody's own sorrow.
    func attend(_ r: Realm) {
        guard r.isLaw("hand.prayers") else { for x in prayers { release(x, r) }; prayers = []; return }
        if (60..<90).contains(r.steps % 150) { yearn(r) }
        guard r.steps % 30 == 11 else { return }
        tend(r); ring(r)
        let towns = r.part(TownsDomain.self), beat = Int(r.steps / 30)
        for (n, v) in towns.order.enumerated() {
            guard let t = towns.towns[v], let g = r.groups[v], g.ended == nil else { continue }
            if t.isAlarmed { plead(fire: t, r) }
            if t.hasFoes || r.part(HorrorDomain.self).dread(of: v) >= 1.5, mayAsk(.foes, v, r), let foe = threat(to: v, r), let p = r.place(foe) {
                begin(.foes, v, about: foe, at: p, isLast: true, folk(v, r) { r.souls[$0]!.job != "soldier" && !r.has($0, "hunter") && r.far($0, foe) > 6 }, r)
            }
            // Hunger, illness and dry ground do not come overnight.
            guard (n + beat) % 5 == 0 else { continue }
            plead(hunger: t, g, r); plead(illness: t, g, r); plead(drought: t, g, r); plead(war: t, g, r)
        }
    }

    /// Grown people of a place, the keeper of the faith first, then whoever believes most.
    private func folk(_ v: Ref, _ r: Realm, where fits: (BodyID) -> Bool = { _ in true }) -> [BodyID] {
        var all: [(rank: Float, id: BodyID)] = []
        for id in r.members[v] ?? [] { guard let s = r.souls[id], s.isGrown, r.isAlive(id), fits(id) else { continue }
            all.append(((s.office == "priest" ? 3 : 0) + (s[.religion] != 0 ? 1 : 0) + s[.belief] + Float(s.awe ?? 0), id)) }
        return all.sorted { ($1.rank, $0.id) < ($0.rank, $1.id) }.map(\.id)
    }
    private func plead(fire t: Town, _ r: Realm) {
        guard mayAsk(.fire, t.id, r), let house = t.builds.first(where: { (r.structures[$0]?.fire ?? 0) > 0.15 }), let p = r.structures[house]?.middle else { return }
        // Whoever can carry a bucket carries one.
        begin(.fire, t.id, at: p, isLast: true, folk(t.id, r) { r.souls[$0]!.job != "firefighter" && r.place($0).map { (5..<30).contains(simd_distance($0, p)) } ?? false }, r)
    }
    private func plead(hunger t: Town, _ g: Group, _ r: Realm) {
        guard mayAsk(.hunger, t.id, r), let since = g.numbers["famine"] ?? g.numbers["short"], r.years - since > (g.numbers["famine"] == nil ? 0.4 : 0.1) else { return }
        begin(.hunger, t.id, at: g.middle, isLast: r.years - since > 0.5, folk(t.id, r), r)
    }
    private func plead(illness t: Town, _ g: Group, _ r: Realm) {
        guard mayAsk(.illness, t.id, r) else { return }; let gifts = r.part(GiftsDomain.self); func health(_ id: BodyID) -> Float { r.people.being(id)?.health ?? 1 }
        guard let sick = gifts.patients(t.id, r).filter({ health($0) < 0.6 && r.has($0, tag: .person) }).min(by: { (health($0), $0) < (health($1), $1) }), let s = r.souls[sick], let p = r.place(sick) else { return }
        // Those who love it ask first, then whoever is fond of it. Alone it asks for itself.
        let near = kin(sick, s, r).map(\.id).filter { r.souls[$0]!.isGrown && !gifts.needsCare($0, r) }
        begin(.illness, t.id, about: sick, at: p, isLast: health(sick) < 0.3, near + folk(t.id, r) { !near.contains($0) && $0 != sick && r.regard($0, sick) > 0.3 } + [sick], r)
    }
    private func plead(drought t: Town, _ g: Group, _ r: Realm) {
        // In winter nobody waits for anything to grow.
        guard mayAsk(.drought, t.id, r), r.winter < 0.3, let damp = wetness(t, r), damp < 45 / 255, r.part(TownsDomain.self).food(t.id, r) < 4 * (r.members[t.id]?.count ?? 0) else { return }
        let p = r.land.middle(t.fields[t.fields.count / 2])
        begin(.drought, t.id, at: p, isLast: false, folk(t.id, r), r)
    }
    /// How wet its fields are, those left out that never needed rain.
    private func wetness(_ t: Town, _ r: Realm) -> Float? {
        let land = r.part(LandDomain.self), fields = t.fields.filter { !r.land[$0].biome.isDry }
        return fields.count < 3 ? nil : fields.reduce(Float(0)) { $0 + land.damp($1) } / Float(fields.count)
    }
    private func plead(war t: Town, _ g: Group, _ r: Realm) {
        let states = r.part(StatesDomain.self)
        guard !r.wars.isEmpty, mayAsk(.war, t.id, r), let king = r.groups[g.parent]?.leader, r.souls[king]?[.village] == t.id, !r.has(status: "blessed", king), let p = r.place(king),
              states.wars(of: g.parent, r).contains(where: { r.years - r.groups[$0]!.founded < 0.3 }) else { return }
        begin(.war, t.id, at: p, isLast: false, [king], r)
    }

    /// What one of them carries about alone.
    private func yearn(_ r: Realm) {
        let body = r.part(BodyDomain.self), gore = r.part(GoreDomain.self)
        for id in r.rota[Int(r.steps % 30)] {
            guard let s = r.souls[id], !s.isEgg, r.isAlive(id), r.has(id, tag: .person), let p = r.place(id) else { continue }; let v = s[.village]
            // Once, when the ground has closed. Most of the dead are only mourned.
            if s.statuses["mourning"] != nil, let d = body.more[id]?.graveOf, let n = gore.grave(of: d), let g = gore.graves[n], isTooEarly(g, r), let q = r.structures[n]?.middle {
                begin(.death, v, about: d, at: q, isLast: false, [id], grave: n, r); continue
            }
            if !s.isGrown {
                guard r.part(LifeDomain.self).misses(id, r), r.dice.roll() < 0.02, let pet = r.dice.pick(["dog", "cat", "rabbit"]) else { continue }
                begin(.small, v, at: p, isLast: true, [id], species: pet, r); continue
            }
            if v == 0 {
                if s[.food] < 0.1 { begin(.hunger, 0, at: p, isLast: true, [id], r); continue }
                if r.people.being(id)?.health ?? 1 < 0.5, r.part(GiftsDomain.self).needsCare(id, r) { begin(.illness, 0, about: id, at: p, isLast: true, [id], r); continue }
            }
            // Married a while, and the cradle is still empty.
            if s.children == 0, let o = s.lover, let x = r.souls[o], x.children == 0, x.sex != s.sex, r.years - (body.more[id]?.wed ?? r.years) > 1.5, r.years - s.born < r.lifespan(s.species) * 0.7, r.isLaw("body.births"), !awaits(id, r), !awaits(o, r), r.dice.roll() < 0.1 {
                begin(.child, v, about: o, at: p, isLast: false, [id], r); continue
            }
            // Most keep a grudge to themselves. The cruel ask for help with it.
            if s.traits.contains(where: { Lore.find(.trait, $0)?.tags.contains(.cruel) == true }), let foe = s.feelings.filter({ $0.value < -0.6 && r.isAlive($0.key) && r.has($0.key, tag: .person) }).min(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key, !isStruck(foe, r), r.dice.roll() < 0.05 {
                begin(.grudge, v, about: foe, at: r.place(foe) ?? p, isLast: false, [id], r)
            }
        }
    }
    /// A child, or somebody in its best years who was killed: that nobody can make sense of. Age, illness and hunger people know.
    private func isTooEarly(_ g: GoreDomain.Grave, _ r: Realm) -> Bool {
        guard g.asked != true, let s = g.soul else { return false }; if !s.isGrown { return true }
        let violent: Set<Wound> = [.bullet, .bite, .claw, .blast, .crush, .burn, .etch, .shock, .drained, .curse, .hand]
        return g.died - g.born < r.lifespan(s.species) * 0.5 && Wound(rawValue: g.cause).map(violent.contains) == true
    }
    private func awaits(_ id: BodyID, _ r: Realm) -> Bool { r.part(BodyDomain.self).more[id]?.due != nil || ["pregnant", "budding", "rooting"].contains { r.has(status: $0, id) } }
    private func isStruck(_ id: BodyID, _ r: Realm) -> Bool { !r.isAlive(id) || r.has(status: "cursed", id) || r.people.being(id)?.health ?? 0 < 0.4 }

    /// Whoever is out for the people of a place: a beast of the night, or soldiers of a king they are at war with.
    private func isThreat(_ id: BodyID, to v: Ref, _ r: Realm) -> Bool {
        guard r.isAlive(id), let s = r.souls[id], s[.village] != v, !s.isFavourite, !r.has(status: "tethered", id) else { return false }
        if r.has(id, tag: .monster) { return !r.has(id, tag: .tiny) }
        let k = r.groups[v]?.parent ?? 0; return k != 0 && s[.kingdom] != 0 && r.isAtWar(s[.kingdom], k)
    }
    private func threat(to v: Ref, _ r: Realm) -> BodyID? { r.groups[v].flatMap { g in r.around(g.middle, 14).first { isThreat($0.id, to: v, r) }?.id } }

    // MARK: On their knees

    /// Somebody asks, if one of these is free to kneel and there is anybody it believes in.
    private func begin(_ k: Prayer.Kind, _ v: Ref, about: BodyID? = nil, at p: SIMD2<Float>, isLast: Bool, _ folk: [BodyID], species: String? = nil, grave: Ref? = nil, _ r: Realm) {
        guard mayAsk(k, v, r), !prayers.contains(where: { $0.kind == k && $0.about == about && about != nil }) else { return }
        var tried = 0
        for id in folk where prayer(of: id) == nil && turns(id, isLast: isLast, r) {
            if let last = prayed["b\(id.key).\(k.rawValue)"], r.years - last < k.rest * 2 { continue }
            if unheard["b\(id.key).\(k.rawValue)"] != nil { continue }
            tried += 1; guard tried <= 6 else { return }
            var x = Prayer(id: 0, kind: k, asker: id, village: v, words: "", power: k == .small ? "hand.spawn.\(species ?? "dog")" : k.remedies[0], place: p, since: r.time)
            x.about = about; x.grave = grave; x.name = r.souls[id]?.displayName; x.wish = wish(x, species, r)
            guard kneel(id, x, 0, r) else { continue }
            if let grave { r.part(GoreDomain.self).graves[grave]?.asked = true }
            x.id = r.ref(); x.words = words(x, species, r); prayers.append(x); sort(); return
        }
    }
    /// Nobody asks for the same twice in a row. And what a place once asked for in vain it does not ask for again while most of it still remembers.
    private func mayAsk(_ k: Prayer.Kind, _ v: Ref, _ r: Realm) -> Bool {
        guard v != 0 else { return true }; let key = "\(v).\(k.rawValue)"
        if prayers.contains(where: { $0.kind == k && $0.village == v && k.isShared }) { return false }
        if let y = prayed[key], r.years - y < k.rest { return false }
        return unheard[key].map { !remembers(v, $0, r) } ?? true
    }
    /// Half the grown people of a place were grown already in that year.
    private func remembers(_ v: Ref, _ year: Double, _ r: Realm) -> Bool {
        var grown = 0, old = 0
        for id in r.members[v] ?? [] { guard let s = r.souls[id], s.isGrown, r.isAlive(id) else { continue }
            grown += 1; if year - s.born >= BodyDomain.grownAt(r.lifespan(s.species)) { old += 1 } }
        return old > 0 && old * 2 >= grown
    }
    private func sort() { let all = Prayer.Kind.allCases; prayers.sort { (all.firstIndex(of: $0.kind)!, $0.since, $0.id) < (all.firstIndex(of: $1.kind)!, $1.since, $1.id) } }

    /// Whoever believes in something up there, and has no reason to fear it. In the last need, or with nobody else left, anybody.
    private func turns(_ id: BodyID, isLast: Bool, _ r: Realm) -> Bool {
        guard let s = r.souls[id], r.isAlive(id), !s.isEgg, r.has(id, tag: .person), !r.has(id, tag: .monster), r.part(StatesDomain.self).thinks(id, r) else { return false }
        let awe = s.awe ?? 0; if awe < -0.4 { return false }
        if s[.religion] != 0 && s[.belief] > 0.2 || awe > 0.2 || isLast { return true }
        return ![s.lover, s.friend, s.mother, s.father].contains { $0.map { r.isAlive($0) } ?? false }
    }
    /// Running, eating and putting out the fire beside you come first.
    private func mustGo(_ id: BodyID, _ r: Realm) -> Bool {
        guard let s = r.souls[id], let p = r.place(id), !["burning", "afraid", "fighting", "onthehunt", "mustered", "marching"].contains(where: { s.statuses[$0] != nil }) else { return true }
        let v = s[.village]
        if s[.food] < 0.15, v != 0, r.part(TownsDomain.self).food(v, r) > 0 { return true }
        if r.land.under(p, Brush(radius: 3)).contains(where: { r.land[$0].fire > 0 }) { return true }
        return r.around(p, 5, most: 12).contains { isThreat($0.id, to: v, r) }
    }
    /// Before the temple if the place has one; beside the dead; else where it stands, the others behind.
    private func kneel(_ id: BodyID, _ x: Prayer, _ n: Int, _ r: Realm) -> Bool {
        guard !mustGo(id, r), let p = r.place(id) else { return false }
        let side: Float = n % 2 == 0 ? 1 : -1, row = SIMD2(side * Float((n % 5 + 1) / 2), Float(n / 5) * 0.9)
        var goal = p
        switch x.kind {
        case .hunger, .drought, .war, .illness:
            if let t = r.part(StatesDomain.self).temples[x.village], simd_distance(t, p) < 60 { goal = t + SIMD2(0, 2.6) + row }
            else if n > 0, let q = r.place(x.asker), simd_distance(p, q) < 60 { goal = q + SIMD2(0, 0.9) + row }
        case .death: let q = x.about.flatMap { r.place($0) } ?? x.place; if simd_distance(p, q) < 60 { goal = q + SIMD2(0, 0.9) + row }
        case .fire, .foes, .child, .grudge, .small: break
        }
        return order(.pray, id, from: p, to: goal, r)
    }
    func isPraying(_ id: BodyID) -> Bool { tasks[id].map { $0.kind == .pray || $0.kind == .kneel } ?? false }
    /// What somebody kneels for, if it is one of those who ask.
    func prayer(of id: BodyID) -> Prayer? { prayers.first { $0.asker == id || $0.with.contains(id) } }
    private func release(_ x: Prayer, _ r: Realm) { for id in [x.asker] + x.with where isPraying(id) { getUp(id, r) } }
    private func getUp(_ id: BodyID, _ r: Realm) { tasks[id] = nil; r.cure(id, "ordered"); r.people.order(id, nil); r.renew(id) }

    /// They kneel, get up and go about their day, and kneel again, until it is over one way or the other.
    private func tend(_ r: Realm) {
        for x in prayers {
            guard let k = prayers.firstIndex(where: { $0.id == x.id }) else { continue }; var x = x
            if r.souls[x.asker] == nil || !r.isAlive(x.asker), let next = x.with.first(where: { r.isAlive($0) }) {
                // The next one goes on asking.
                x.asker = next; x.with.removeAll { $0 == next || r.souls[$0] == nil }; x.name = r.souls[next]?.displayName
            }
            if x.kind == .small, x.helped != nil { hand(over: x, r) }
            if let end = outcome(x, r) { prayers.remove(at: k); close(x, end, r); continue }
            if x.kind == .foes, let foe = threat(to: x.village, r), let p = r.place(foe) { x.place = p }
            // You are reading about them.
            switch r.watched {
            case let .being(id)?: if id == x.asker || x.with.contains(id) { x.isSeen = true }
            case let .group(g)?: if g == x.village { x.isSeen = true }
            default: break
            }
            for id in [x.asker] + x.with where isPraying(id) && mustGo(id, r) { getUp(id, r) }
            if !isPraying(x.asker) { if r.dice.roll() < 0.2 { _ = kneel(x.asker, x, 0, r) } }
            else if x.kind.isShared || x.kind == .death, let id = r.dice.pick(r.members[x.village] ?? []), id != x.asker, id != x.about, !isPraying(id), prayer(of: id).map({ $0.id == x.id }) ?? true, cares(id, x, r), turns(id, isLast: false, r), kneel(id, x, x.with.firstIndex(of: id).map { $0 + 1 } ?? x.others + 1, r), !x.with.contains(id) { x.with.append(id) }
            prayers[k] = x
        }
    }
    private func cares(_ id: BodyID, _ x: Prayer, _ r: Realm) -> Bool {
        switch x.kind {
        case .illness: x.about.map { r.regard(id, $0) > 0.2 } ?? false || r.part(GiftsDomain.self).needsCare(id, r)
        case .death: x.about.map { r.souls[id]?.feelings[$0] ?? 0 > 0.2 || r.part(BodyDomain.self).more[id]?.graveOf == $0 } ?? false
        case .war: r.souls[id]?.isGrown == true
        default: true
        }
    }

    // MARK: Who gets through to you

    /// Anybody may ask, but one at a time is put before you: at once if many need help that can still come,
    /// and otherwise the one most worth hearing, when it has waited and there has been a year of quiet.
    private func ring(_ r: Realm) {
        let now = prayers.firstIndex { $0.isCalling }
        // A plate you have before you is not taken away, nor is a cry for help that waits for you to look up.
        guard !isHandFull, now.map({ prayers[$0].isSeen != true && !isUrgent(prayers[$0], r) }) ?? true else { return }
        let quiet = quietSince.map { r.time - $0 } ?? .infinity; guard quiet >= Realm.year / 4 else { return }
        let open = prayers.indices.filter { let x = prayers[$0]; return x.isCalled != true && !x.isIgnored && x.helped == nil && x.hurt == nil && x.since + x.kind.patience - r.time >= 8 }
        let next: Int
        if let i = open.first(where: { isUrgent(prayers[$0], r) && prayed[call(prayers[$0])].map { r.years - $0 >= 1 } ?? true }) {
            next = i; prayed[call(prayers[i])] = r.years; if let now { prayers[now].isCalled = nil }
        } else {
            guard now == nil, quiet >= Realm.year, let i = open.filter({ r.time - prayers[$0].since >= 10 }).max(by: { (interest(prayers[$0], r), prayers[$1].id) < (interest(prayers[$1], r), prayers[$0].id) }) else { return }
            next = i
        }
        prayers[next].isCalled = true; rang = prayers[next].kind
        r.note("prayer.called." + prayers[next].kind.rawValue)
    }
    private func call(_ x: Prayer) -> String { "\(x.village).call.\(x.kind.rawValue)" }
    /// Fire, foes, hunger and illness, where they are the trouble of many.
    private func isUrgent(_ x: Prayer, _ r: Realm) -> Bool {
        guard x.kind.isGrave, x.kind.isShared, x.village != 0 else { return false }
        let folk = (r.members[x.village] ?? []).reduce(0) { $0 + (r.isAlive($1) ? 1 : 0) }; guard folk >= 3 else { return false }
        return x.kind != .illness || r.part(GiftsDomain.self).patients(x.village, r).count >= max(3, folk / 4)
    }
    /// Those you care for, those who speak for others, and anything but the same again.
    private func interest(_ x: Prayer, _ r: Realm) -> Float {
        guard let s = r.souls[x.asker] else { return 0 }
        var n = Float(min(x.others, 6)) * 0.3 + Float(abs(s.awe ?? 0))
        if s.isFavourite || x.about.map({ r.souls[$0]?.isFavourite == true }) ?? false { n += 3 }
        if s.isTouched { n += 1 }; if !s.office.isEmpty { n += 1 }; if x.kind == .death || !s.isGrown { n += 1 }; if x.kind != rang { n += 1.5 }
        return n
    }

    // MARK: What comes of it

    private enum End { case answered, passed, harmed, unheard }
    private enum State { case on, over, lost }

    /// A stroke of yours that can help somebody who is asking.
    func help(_ b: Realm.Before, _ s: Stroke, _ r: Realm) {
        for i in prayers.indices { let x = prayers[i]
            guard x.kind == .small ? s.power == x.power : x.kind.remedies.contains(where: { s.power.hasPrefix($0) }) else { continue }
            let isMet: Bool
            if s.power == "states.peace" { isMet = b.wars != nil }
            else if s.power.hasPrefix("hand.group.") { isMet = b.groups[x.village] != nil }
            else { switch x.kind {
            case .illness, .death, .grudge: isMet = x.about.map { b.souls[$0] != nil } ?? false
            case .war: isMet = b.souls[x.asker] != nil
            case .child: isMet = b.souls[x.asker] != nil || x.about.map { b.souls[$0] != nil } ?? false
            case .fire, .foes, .hunger, .drought, .small: isMet = simd_distance(s.at, x.place) < 16 || x.kind != .small && x.village != 0 && r.owner(at: s.at) == x.village
            } }
            if isMet { prayers[i].helped = b.deed; prayers[i].helpedAt = r.time }
        }
    }
    /// The animal you sent goes to whoever asked for it, if nobody else has taken it in.
    private func hand(over x: Prayer, _ r: Realm) {
        let life = r.part(LifeDomain.self); guard r.animals(of: x.asker).isEmpty, let p = r.place(x.asker) else { return }
        guard let o = r.around(p, 16).first(where: { r.souls[$0.id]?.species == pet(x) && !r.isKept($0.id) && life.mayOwn(x.asker, $0.id, r) })?.id else { return }
        r.inYourName(x.helped) { life.bestow(o, on: x.asker, r) }
    }
    /// You opened a grave, and whoever lay in it got up.
    func returned(_ grave: Ref, as id: BodyID, _ r: Realm) {
        for i in prayers.indices where prayers[i].grave == grave { prayers[i].about = id; prayers[i].helped = r.deed; prayers[i].helpedAt = r.time }
    }
    /// You put an animal into somebody's arms, whichever way it got there.
    func gave(to id: BodyID, _ r: Realm) {
        guard let deed = r.deed else { return }
        for i in prayers.indices where prayers[i].kind == .small && prayers[i].asker == id && prayers[i].helped == nil { prayers[i].helped = deed; prayers[i].helpedAt = r.time }
    }
    /// What a deed of yours did afterwards: it rid them of somebody, or it struck those who were asking.
    func blame(_ t: Tiding, _ deed: Int, _ r: Realm) {
        guard !prayers.isEmpty, [.died, .ruined, .disaster].contains(t.event) else { return }
        for i in prayers.indices { let x = prayers[i]; var isHelp = false, isHurt = false
            switch t.event {
            case .died: guard let id = t.who else { continue }
                if x.kind == .grudge, id == x.about { isHelp = true }
                else if id == x.asker || id == x.about && x.kind != .foes || x.with.contains(id) { isHurt = true }
                else if x.kind == .foes, let p = t.at ?? r.place(id), simd_distance(p, x.place) < 20, r.souls[id]?[.village] != x.village { isHelp = true }
                else if x.village != 0, x.kind.isShared, r.has(id, tag: .person), r.souls[id]?[.village] == x.village { isHurt = true }
            case .ruined: if case let .structure(b)? = t.subject, b == x.grave || x.village != 0 && r.structures[b]?.group == x.village { isHurt = true }
            default: if x.kind != .foes, let p = t.at, simd_distance(p, r.place(x.asker) ?? x.place) < 10 { isHurt = true }
            }
            if isHelp { prayers[i].helped = deed; prayers[i].helpedAt = r.time }
            if isHurt { prayers[i].hurt = deed }
        }
    }
    /// You took a deed back: it neither helped nor hurt.
    func unanswer(_ deed: Int) {
        for i in prayers.indices { if prayers[i].helped == deed { prayers[i].helped = nil; prayers[i].helpedAt = nil }; if prayers[i].hurt == deed { prayers[i].hurt = nil } }
    }

    private func outcome(_ x: Prayer, _ r: Realm) -> End? {
        if x.hurt != nil { return .harmed }
        switch state(x, r) {
        case .over: return x.helped == nil ? .passed : .answered
        case .lost: return .unheard
        // Fruit has to ripen and clouds have to drift: what you began they wait for.
        case .on: return r.time > (x.helpedAt.map { $0 + Realm.year } ?? x.since + x.kind.patience) ? .unheard : nil
        }
    }
    private func state(_ x: Prayer, _ r: Realm) -> State {
        let g = r.groups[x.village], t = r.part(TownsDomain.self).towns[x.village]
        // The one it was all about can be gone before anybody gets up; who asked can be as well.
        if x.kind != .death, x.kind != .illness, x.kind != .grudge, !r.isAlive(x.asker) { return .lost }
        if x.village != 0, x.kind.isShared, t == nil || g?.ended != nil { return .lost }
        switch x.kind {
        case .fire: return t?.isAlarmed == true ? .on : .over
        case .foes: return threat(to: x.village, r) == nil ? .over : .on
        case .hunger: guard x.village != 0 else { return r.souls[x.asker]![.food] > 0.4 ? .over : .on }; return g!.numbers["famine"] == nil && g!.numbers["short"] == nil ? .over : .on
        case .illness: guard let id = x.about, r.isAlive(id) else { return .lost }; return r.part(GiftsDomain.self).needsCare(id, r) ? .on : .over
        case .death: guard r.isAlive(x.asker) else { return .lost }
            if let id = x.about, r.souls[id] != nil, r.people.being(id) != nil { return r.isAlive(id) ? .over : .on }
            return x.grave.map { r.part(GoreDomain.self).graves[$0]?.soul != nil } ?? false ? .on : .lost
        case .drought: return t.flatMap { wetness($0, r) }.map { $0 < 60 / 255 } ?? true ? .on : .over
        case .war: return r.has(status: "blessed", x.asker) || r.part(StatesDomain.self).allEnemies(r.souls[x.asker]![.kingdom], r).isEmpty ? .over : .on
        case .child: if awaits(x.asker, r) || r.souls[x.asker]!.children > 0 { return .over }; guard let o = x.about, r.isAlive(o) else { return .lost }; return awaits(o, r) || r.souls[o]!.children > 0 ? .over : .on
        case .grudge: guard r.isAlive(x.asker) else { return .lost }; return x.about.map { isStruck($0, r) || r.regard(x.asker, $0) > -0.3 } ?? true ? .over : .on
        case .small: return r.animals(of: x.asker).isEmpty ? .on : .over
        }
    }
    private func pet(_ x: Prayer) -> String { String((x.power ?? "").split(separator: ".").last ?? "") }

    /// Each end leaves something behind in everybody who knelt, and a line for you.
    private func close(_ x: Prayer, _ end: End, _ r: Realm) {
        release(x, r); if x.isCalling { quietSince = r.time }
        // A dead one and an enemy are somebody's own affair: the next to ask means another.
        let place = "\(x.village).\(x.kind.rawValue)", own = "b\(x.asker.key).\(x.kind.rawValue)", isOurs = x.village != 0 && x.kind != .death && x.kind != .grudge
        if x.village != 0 { prayed[place] = r.years }; prayed[own] = r.years
        switch end {
        case .answered: unheard[place] = nil
        case .unheard: if isOurs { unheard[place] = r.years }; if !isOurs || !x.kind.isShared { unheard[own] = r.years }
        case .passed, .harmed: break
        }
        if prayed.count > 400 { prayed = prayed.filter { r.years - $0.value < 6 } }
        if unheard.count > 400 { unheard = unheard.filter { k, _ in
            if k.hasPrefix("b") { return BodyID(key: k.dropFirst().split(separator: ".").prefix(2).joined(separator: ".")).map { r.isAlive($0) } ?? false }
            return k.split(separator: ".").first.flatMap { Ref($0) }.flatMap { r.groups[$0] }.map { $0.ended == nil } ?? false
        } }
        // What you never knew of is no news to you, and they hold it against you far less.
        let isKnown = x.isSeen == true
        let all = ([x.asker] + x.with).filter { r.isAlive($0) }, wish = x.wish ?? "help"
        func told(_ id: BodyID, _ amount: Double, _ word: String) { r.witness(id, amount, "I prayed for \(wish), \(word)", about: nil, at: r.place(id)) }
        switch end {
        case .answered: r.inYourName(x.helped) {
            let faith = all.lazy.compactMap { r.souls[$0]?[.religion] }.first { $0 != 0 }
            for id in all { told(id, x.kind.isGrave ? 0.6 : 0.35, "and the sky heard me"); r.cheer(id, 0.2, "Somebody up there was listening.")
                // Whoever had no faith now knows where to go with it.
                if let faith, r.souls[id]?[.religion] == 0, r.souls[id]?.isGrown == true, r.dice.roll() < 0.5 { r.part(StatesDomain.self).change(id, .religion, faith, by: nil, r) }
            }
            report(line(x, answer(x, r)), 0x6FBF73, at: r.place(x.asker) ?? x.place, of: subject(x, r), r)
        }
        case .passed: var thanks = 0
            for id in all { guard let s = r.souls[id] else { continue }
                // To those who believe it was you all the same.
                if isKnown, s[.religion] != 0 && s[.belief] > 0.5 || s.awe ?? 0 > 0.3 { thanks += 1; told(id, 0.12, "and it all came right") }
                else { r.remember(id, "Prayed for \(wish), and then it came right by itself", about: nil, at: r.place(id), weight: 0.5) }
            }
            if isKnown { r.record(line(x, passed(x)) + (thanks == 0 ? "" : thanks == 1 && all.count > 1 ? " One of them thanks you for it anyway." : " You get the thanks anyway."), 0xF4E8D0, at: r.place(x.asker) ?? x.place, in: .god, of: subject(x, r)) }
        case .harmed: r.inYourName(x.hurt) {
            for id in all { told(id, -0.6, "and the sky hurt us"); if let p = r.place(id) { order(.hide, id, from: p, r) } }
            report(line(x, "You hurt them instead."), 0xD1493F, at: r.place(x.asker) ?? x.place, of: subject(x, r), r)
        }
        case .unheard:
            guard isKnown else {
                for id in all {
                    if let b = r.souls[id]?[.belief] { r.souls[id]![.belief] = max(0, b - 0.03) }
                    r.remember(id, "Prayed for \(wish). Nothing came", about: nil, at: r.place(id), weight: 0.4); r.cheer(id, -0.05, "Perhaps I was not loud enough.")
                    if x.kind == .grudge, id == x.asker, x.about.map({ r.isAlive($0) }) ?? false { r.afflict(id, "angry", for: 20) }
                }
                return
            }
            for id in all { doubt(id, x, r) }
            let text = line(x, nothing(x, r))
            if x.kind.isGrave { report(text, 0xD1493F, at: r.place(x.asker) ?? x.place, of: subject(x, r), r) } else { r.record(text, 0xF4E8D0, at: r.place(x.asker) ?? x.place, in: .god, of: subject(x, r)) }
        }
    }
    /// Nothing came. Faith goes first, then fondness; some turn to a neighbour's faith, or to none, or see to it themselves.
    private func doubt(_ id: BodyID, _ x: Prayer, _ r: Realm) {
        guard let s = r.souls[id], let p = r.place(id) else { return }; let much: Float = x.kind.isGrave ? 0.35 : 0.15, left = max(0, s[.belief] - much)
        r.souls[id]![.belief] = left
        if let awe = s.awe, awe > 0 { r.souls[id]!.awe = awe * (x.kind.isGrave ? 0.5 : 0.8) }
        r.remember(id, "Prayed for \(x.wish ?? "help"). Nobody answered", about: nil, at: p, weight: x.kind.isGrave ? 0.85 : 0.5)
        r.cheer(id, x.kind.isGrave ? -0.15 : -0.05, "I asked nicely. Nobody was in.")
        if x.kind == .grudge, id == x.asker, x.about.map({ r.isAlive($0) }) ?? false { r.afflict(id, "angry", for: 20) }
        guard s[.religion] != 0, s.office.isEmpty, left < 0.3, r.dice.roll() < 0.35 else { return }
        let other = r.around(p, 12).first { o in guard let t = r.souls[o.id], r.isAlive(o.id) else { return false }; return t[.religion] != 0 && t[.religion] != s[.religion] && t[.belief] > 0.4 }
        if let other, let g = r.souls[other.id]?[.religion] { r.part(StatesDomain.self).change(id, .religion, g, by: other.id, r) } else { r.join(id, .religion, 0) }
    }

    // MARK: Words

    private func subject(_ x: Prayer, _ r: Realm) -> Subject? { x.others > 0 && r.groups[x.village] != nil ? .group(x.village) : r.souls[x.asker] == nil ? nil : .being(x.asker) }
    private func line(_ x: Prayer, _ end: String) -> String {
        let name = x.name ?? "Somebody", who = x.others == 0 ? name : "\(name) and \(Self.few(x.others)) \(x.others == 1 ? "other" : "others")"
        return "\(who.capitalizedFirst) prayed for \(x.wish ?? "help"). \(end)"
    }
    /// The one it is about, above the ground or under it.
    private func whom(_ x: Prayer, _ r: Realm) -> Soul? { x.about.flatMap { r.souls[$0] } ?? x.grave.flatMap { r.part(GoreDomain.self).graves[$0]?.soul } }
    private func them(_ x: Prayer, _ r: Realm) -> String { switch whom(x, r)?.sex { case .female?: "her"; case .male?: "him"; default: "it" } }
    private func answer(_ x: Prayer, _ r: Realm) -> String {
        switch x.kind {
        case .fire: "You put the fire out."
        case .foes: "You saw to that."
        case .hunger: "There is food again, thanks to you."
        case .illness: x.about == x.asker ? "You gave it back." : "You healed \(them(x, r))."
        case .death: "You gave \(them(x, r)) back."
        case .drought: "You sent it."
        case .war: "You gave it."
        case .child, .small: "You sent one."
        case .grudge: "You saw to it."
        }
    }
    private func passed(_ x: Prayer) -> String {
        switch x.kind {
        case .fire: "The fire went out without you."
        case .foes: "The danger passed by itself."
        case .hunger: "They found some themselves."
        case .illness: "It passed by itself."
        case .death: "It happened without you."
        case .drought: "It came by itself."
        case .war: "The war ended without one."
        case .child, .small: "One came by itself."
        case .grudge: "It was settled without you."
        }
    }
    private func nothing(_ x: Prayer, _ r: Realm) -> String {
        if x.kind == .illness, x.about.map({ !r.isAlive($0) }) ?? true { return x.about == x.asker ? "It was too late." : "\(x.wish ?? "Somebody") died." }
        return x.kind == .death ? "Nobody was given back." : "Nothing came."
    }
    /// What goes after "prayed for".
    private func wish(_ x: Prayer, _ species: String?, _ r: Realm) -> String {
        let other = whom(x, r)?.displayName ?? "somebody"
        return switch x.kind {
        case .fire, .drought: "rain"
        case .foes: "help"
        case .hunger: "food"
        case .illness: x.about == x.asker ? "health" : other
        case .death: other
        case .war: "a blessing"
        case .child: "a child"
        case .grudge: "harm to \(other)"
        case .small: Self.a(species ?? "dog")
        }
    }
    private func words(_ x: Prayer, _ species: String?, _ r: Realm) -> String {
        let other = whom(x, r)?.displayName ?? "somebody", isMany = x.village != 0
        let all: [String] = switch x.kind {
        case .fire: ["Our houses are burning. Please send rain.", "Fire! Rain, please. A lot of it."]
        case .foes: x.about.map { r.has($0, tag: .monster) } ?? false ? ["Something is hunting us. Please make it go away.", "\(Self.a(r.souls[x.about!]!.species).capitalizedFirst) is here. Please help us."] : ["They have come with spears. Please help us.", "There are soldiers at our door. Please do something."]
        case .hunger: isMany ? ["The store is empty. Please send us something to eat.", "We have nothing left to eat. Please help us."] : ["I have nothing left to eat. Please help me."]
        case .illness: x.about == x.asker ? ["I am so ill. Please make me well again."] : ["Please make \(other) well again.", "\(other) is so ill. Please do not take \(them(x, r))."]
        case .death: ["Please give me \(other) back.", "It was too early for \(other). Please give \(them(x, r)) back."]
        case .drought: ["Nothing grows any more. Please let it rain.", "The fields are cracking. Please send us rain."]
        case .war: ["There is a war on. Please bless me before it reaches us.", "Bless me. Tomorrow we fight."]
        case .child: ["We would so love to have a child.", "The cradle has been ready for ages. Please send us a child."]
        case .grudge: ["Please let something bad happen to \(other).", "\(other) has it coming. Please see to it."]
        case .small: ["Please can I have \(Self.a(species ?? "dog"))? I will look after it.", "I would like \(Self.a(species ?? "dog")). Please. I have been good."]
        }
        return r.dice.pick(all)!
    }

    // MARK: To be seen

    /// What is said aloud on its knees.
    public func marks(_ r: Realm) -> [Mark] {
        prayers.compactMap { x in
            guard tasks[x.asker]?.kind == .kneel, let b = r.people.being(x.asker), !b.isIndoors else { return nil }
            return Mark(.speech, at: b.place + [0, 0, 2.2], text: x.words, village: x.village)
        }
    }
    /// For the page of a person, of a place, or of the world: what is asked there.
    func lines(asked x: (Prayer) -> Bool, _ r: Realm) -> [Page.Line] {
        prayers.filter(x).map { p in .init("\u{201C}\(p.words)\u{201D}", (p.name ?? "Somebody") + (p.others == 0 ? "" : " and \(Self.few(p.others)) \(p.others == 1 ? "other" : "others")"), colour: p.kind.isGrave ? 0xD1493F : nil, link: .being(p.asker)) }
    }
}
