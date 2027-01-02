import Foundation
import simd
import VoxelEngine
import WorldSim

// Runs the rules: what everybody is made of, what happens to them, and what their minds choose. Knows no entry by name.

extension Lore { public static let species: [String: Species] = Dictionary(Realm.kinds.flatMap { $0.species }.map { ($0.id, $0) }) { a, _ in a }
    static let speciesOfKind: [BodyKind: String] = Dictionary(Realm.kinds.flatMap { $0.species }.map { ($0.kind, $0.id) }) { a, _ in a } }

/// A page's stable effects. Never copy the entire Entry or re-parse its links on a rebuild.
private final class Source: Sendable {
    // A voice changes social perception and pulse rules, not the body or equipment.
    let voice: Bool
    let entry: Entry, key: String, arts: [String], pulse: [Rule], events: [(Event, Rule)]
    let add, times: [(Stat, Float)], weights: [(UrgeID, Float)], likes: [(Tag, Float)]
    init(_ e: Entry) {
        add = e.add.map { ($0.key, $0.value) }; times = e.times.map { ($0.key, $0.value) }
        weights = e.urges.map { ($0.key, $0.value) }; likes = e.regard.map { ($0.key, $0.value) }
        entry = e; key = e.key
        var names: [String] = []
        if e.kind == .trait, Lore.find(.move, e.id) != nil { names.append(e.id) }
        for k in e.affects {
            if k.hasPrefix("spell.") { names.append(String(k.dropFirst(6))) }
            else if k.hasPrefix("move.") { names.append(String(k.dropFirst(5))) }
        }
        arts = names
        pulse = e.rules.filter { $0.when == .always }
        events = e.rules.compactMap { r in r.when.event.map { ($0, r) } }
        voice = e.kind == .status && e.tags == [.loud] && e.add.keys.allSatisfy { $0 == .charm }
            && e.times.isEmpty && e.regard.isEmpty && e.urges.isEmpty && names.isEmpty
            && !e.rules.isEmpty && e.rules.allSatisfy { $0.when == .always }
    }
    static let book = Lore.byKind.mapValues { $0.mapValues(Source.init) }
}

/// A being worked out from all its sources, until one of them changes.
final class Build {
    var stature: Float = 1
    var coat: UInt32 = 0, metal: UInt32 = 0
    var stats = Stats.plain, tags = Tags(), on: [Event: [(String, Rule)]] = [:], urges: [UrgeID: Float] = [:], regard: [(Tag, Float)] = []
    fileprivate var always: [Source] = [], ladder: [Choice]?, revision: UInt64 = 0
    fileprivate var ordinaryCharm: Float = 0, charmScale: Float = 1, otherwiseLoud = false
    fileprivate func projectVoice() {
        var charm = ordinaryCharm, loud = otherwiseLoud
        for source in always where source.voice {
            charm += source.entry.add[.charm] ?? 0; loud = true
        }
        stats[.charm] = charm * charmScale
        if loud { tags.insert(.loud) } else { tags.bits &= ~Tags(arrayLiteral: .loud).bits }
    }
    var arts: [String] = []
    /// How old for its kind: 0 until three quarters of a life are over, 1 at the end of it.
    var old: Float = 0
    /// The worst it can think of a stranger for what that one is.
    fileprivate var enmity: Float = 0
    /// What it set aside for the wish it just chose.
    fileprivate var runners: [UrgeID] = []
    var alerted = true
    var previousNeeds = SIMD8<Float>(repeating: 1)
}

/// Fixed tests can discard an urge for the lifetime of a build. Check local needs before
/// looking at the terrain or rolling dice. Keep the book's order within each cost class.
final class Wish: Sendable {
    let urge: Urge, fixed, tests: [Rule.If], needsPlace: Bool
    /// Whether looking at the being itself is enough to know if it applies.
    let isPlain: Bool
    private static func needsTile(_ c: Rule.If) -> Bool {
        switch c { case .ground, .biome, .snow: true; case let .not(inner): needsTile(inner); default: false }
    }
    init(_ u: Urge) {
        urge = u
        func rank(_ c: Rule.If) -> Int {
            switch c {
            case .me(.loud), .stat(.charm, _): 1
            case .me, .trait, .belongs, .age, .law, .stat: 0
            case .need, .mood, .night: 1
            case .status, .single, .paired, .grudge: 2
            case .chance: 4
            case let .not(inner): rank(inner)
            default: 3
            }
        }
        needsPlace = u.ifs.contains { Self.needsTile($0) }
        isPlain = u.ifs.allSatisfy { rank($0) < 3 }
        fixed = u.ifs.filter { rank($0) == 0 }
        tests = u.ifs.filter { rank($0) != 0 }.sorted { rank($0) < rank($1) }
    }
}
struct Choice { let wish: Wish, weight: Float }
/// One rule's here and now.
struct Moment { var me: BodyID, other: BodyID?, at: SIMD2<Float>?, key: String, reactingToHurt = false, was: Tags? = nil }

extension Realm {
    func note(_ key: String) { tally[key, default: 0] += 1 }
    /// Something it is made of changed.
    public func renew(_ id: BodyID) { builds[id] = nil }
    func changeStatus(_ id: BodyID, _ key: StatusID, adding: Bool) {
        if !adding, key == "possessed" { changes.show(.release, id, self) }
        if !adding, key == "petrified" { changes.show(.crumble, id, self) }
        guard let b = builds[id] else { return }
        guard let source = Source.book[.status]?[key], source.voice else { renew(id); return }
        if adding {
            // Statuses follow species and traits, before jobs, in lexical order.
            let index = b.always.firstIndex { other in
                switch other.entry.kind {
                case .species, .trait: false
                case .status: other.entry.id > key
                default: true
                }
            } ?? b.always.endIndex
            b.always.insert(source, at: index)
        } else { b.always.removeAll { $0 === source } }
        b.projectVoice()
    }
    /// Everything somebody is, bears, wears and belongs to that has a say in its numbers, and how strongly.
    func sources(_ id: BodyID) -> [(Entry, Float)] {
        guard let s = souls[id] else { return [] }
        var result: [(Entry, Float)] = []
        visitSources(id, s) { source, much, slot in
            var e = source.entry
            if let slot { e.add = e.add.filter { slot.takes($0.key) } }
            result.append((e, much))
        }
        return result
    }
    private func visitSources(_ id: BodyID, _ s: Soul, _ visit: (Source, Float, Item.Slot?) -> Void) {
        var arts = s.spells
        func take(_ kind: Entry.Kind, _ name: String, _ much: Float = 1, slot: Item.Slot? = nil) {
            guard let source = Source.book[kind]?[name] else { return }
            visit(source, much, slot)
            if kind != .spell && kind != .move && !source.arts.isEmpty { arts.formUnion(source.arts) }
        }
        take(.species, s.species)
        for t in s.traits.sorted() { take(.trait, t) }
        for t in s.statuses.keys.sorted() { take(.status, t) }
        if !s.job.isEmpty { take(.job, s.job) }; if !s.office.isEmpty { take(.job, s.office) }
        if !s.items.isEmpty { for slot in Item.Slot.allCases {
            guard let i = s.items[slot].flatMap({ items[$0] }), i.wear > 0 else { continue }
            take(.item, i.kind); take(.material, i.material, slot: i.slot)
            for q in i.qualities.keys.sorted() { take(.quality, q, Float(i.qualities[q]!)) }
        } }
        for k in GroupKind.allCases where s[k] != 0 { if let t = k.traits, let g = groups[s[k]] { for x in g.traits.sorted() { take(t, x) } } }
        take(.age, age.rawValue)
        for p in parts { arts.formUnion(p.arts(of: id, self)) }
        for a in arts.sorted() { take(Source.book[.spell]?[a] != nil ? .spell : .move, a) }
    }
    func build(_ id: BodyID) -> Build? { if let b = builds[id] { return b }; guard let s = souls[id] else { return nil }; let start = profileMind == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        defer { profileMind?("build", DispatchTime.now().uptimeNanoseconds - start) }
        let b = Build(); builds[id] = b
        // Always in the same order: float sums depend on it.
        var add = SIMD32<Float>.zero, times = SIMD32<Float>(repeating: 1), likes: [Tag: Float] = [:]
        if let m = groups[s[.make]]?.make { for (k, v) in m.add { add[k.rawValue] += v }; for (k, v) in m.times { times[k.rawValue] *= v }; for (k, v) in s.sex == .male ? m.his : s.sex == .female ? m.hers : [:] { add[k.rawValue] += v } }
        for (i, k) in BodyDomain.skills.enumerated() { add[k.rawValue] += s.skills[i] }
        visitSources(id, s) { source, much, slot in
            if source.voice { b.always.append(source); return }
            if source.entry.kind == .spell || source.entry.kind == .move { b.arts.append(source.entry.id) }
            for (k, v) in source.add where slot?.takes(k) != false { add[k.rawValue] += v * much }
            for (k, v) in source.times { times[k.rawValue] *= much == 1 ? v : 1 + (v - 1) * much }
            b.tags.formUnion(source.entry.tags)
            if !source.pulse.isEmpty { b.always.append(source) }
            for (event, rule) in source.events { b.on[event, default: []].append((source.key, rule)) }
            for (u, v) in source.weights { b.urges[u, default: 1] *= v }
            for (t, v) in source.likes { likes[t, default: 0] += v }
        }
        if s.murders?.target != nil { b.urges[StatesDomain.murderUrge.id] = 1 }
        b.regard = likes.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key, $0.value) }
        for (_, v) in b.regard where v < 0 { b.enmity += v }
        let grown: Float = s.isGrown ? 1 : 0.55, level = Float(s.level - 1); add[Stat.health.rawValue] += level * 6; add[Stat.damage.rawValue] += level * 0.8
        b.stats.all = (b.stats.all + add) * times; b.stats.all.replace(with: 0, where: b.stats.all .< 0); if !Figures.hasYoung(Lore.species[s.species]?.kind ?? .civilian) { b.stats[.size] *= grown }; b.stats[.damage] *= grown; b.stats[.pace] = max(0.05, b.stats[.pace])
        if s.isGrown, s.turnsBack == nil, let k = Lore.species[s.species], k.birth != .made, k.birth != .none, !b.tags.contains(.undead), !s.traits.contains("immortal") {
            b.old = max(0, min(1, (Float(years - s.born) / max(1, b.stats[.lifespan]) - 0.75) * 4))
            if b.old > 0 { b.tags.insert(.elder); b.stats[.pace] *= 1 - 0.25 * b.old; b.stats[.damage] *= 1 - 0.35 * b.old; b.stats[.puff] *= 1 - 0.3 * b.old }
        }
        if GiantPose.usesRig(s.species) { b.stats[.size] = 1 }
        for x in [Stat.loyalty, .charm, .diplomacy, .stealth, .will] { b.stats[x] = add[x.rawValue] * times[x.rawValue] }
        if !s.isGrown { b.tags.insert(.child) }; if ["king", "heir"].contains(s.office) { b.tags.insert(.royal) }; if s.renown >= 100 { b.tags.insert(.famous) }; if s.money >= 500 { b.tags.insert(.wealthy) }
        b.ordinaryCharm = add[Stat.charm.rawValue]; b.charmScale = times[Stat.charm.rawValue]
        b.otherwiseLoud = b.tags.contains(.loud); b.projectVoice()
        tune(id, b); return b }
    /// How the numbers show in the body. Parts may colour it further through `tints`.
    /// Whoever is drawn at every stage of life gets the look of the one it is in.
    private func tune(_ id: BodyID, _ b: Build) { if let s = souls[id], let was = people.being(id) { let look = Figures.look(was.look, was.kind, s.isEgg ? .egg : s.isGrown ? .grown : .young); if look != was.look { people.turn(id, into: was.kind, look: look) } }
        var t = Tuning(pace: b.stats[.pace], strength: b.stats[.damage] / 10, armour: 1 + b.stats[.armour] / 50, isShielded: has(status: "shielded", id), size: b.stats[.size]); t.reach = b.stats[.reach]; t.life = max(0.01, b.stats[.health] / 100)
        if let s = souls[id] { aim(&t, s, b) }
        for p in parts { p.dress(id, &t, self) }; Figures.dress(id, &t, self)
        b.stature = t.size
        // A dye covers the face and eyes too. Leave at least two fifths of the original contrast, even under overlapping effects.
        t.tinted = min(0.6, t.tinted)
        b.coat = t.coat; b.metal = t.metal
        people.tune(id, t) }

    // MARK: A step
    func live(_ dt: Double) {
        guard let measure else { clock(dt); adopt(); hear(); react(); pulse(); think(); return }
        var start = DispatchTime.now().uptimeNanoseconds
        func mark(_ key: String) { let end = DispatchTime.now().uptimeNanoseconds; measure(key, end - start); start = DispatchTime.now().uptimeNanoseconds }
        clock(dt); adopt(); hear(); mark("engine.input")
        react(); mark("engine.react"); pulse(); mark("engine.pulse"); think(); mark("engine.think")
    }
    private func clock(_ dt: Double) {
        let y = time / Self.year; if Int(y * 12) != Int((time - dt) / Self.year * 12) { tell(Tiding(.month)) }; if Int(y) != Int((time - dt) / Self.year) { tell(Tiding(.year)) }
        if isNight != wasNight { wasNight = isNight; if isNight { nights += 1; isBloodMoon = isLaw("horror.bloodmoon") && nights % 12 == 0; if isBloodMoon { tell(Tiding(.bloodMoon)) } } else { isBloodMoon = false }; tell(Tiding(isNight ? .dusk : .dawn)) }
        if isFullMoon != wasFull { wasFull = isFullMoon; if isFullMoon { tell(Tiding(.fullMoon)) } }
        if !ages.isHeld, !ages.slots.isEmpty { ages.left -= dt / Self.year; if ages.left <= 0 { part(SkyDomain.self).advance(self) } } }
    /// Bodies the city brought along get souls, a few rows a step.
    private func adopt() { let n = people.rows; guard n > 0 else { return }; for row in stride(from: Int(steps % 15), to: n, by: 15) { guard let b = people.being(row), souls[b.id] == nil, !b.isDead, let s = Lore.speciesOfKind[b.kind] else { continue }
        var x = Soul(species: s); x.traits = Set(Lore.species[s]!.traits); x.born = years - 18 - Double(Dice.hash(UInt64(b.id.index), 3) % 40); x.sex = Dice.hash(UInt64(b.id.index), 5) % 2 == 0 ? .female : .male; enrol(b.id, x); tell(Tiding(.joined, b.id, at: SIMD2(b.place.x, b.place.y), word: "city")) } }
    /// What the crowd did by itself.
    func hear() { for e in events { switch e { case let .fell(id): died(id); case let .gone(id): forget(id)
        case let .wound(id, at, _, force, cause): if isAlive(id) { let by = people.striker(of: id) ?? lastBlow[id]?.by; lastBlow[id] = (by, cause); tell(Tiding(cause == .bite ? .bitten : .hurt, id, by: by, at: SIMD2(at.x, at.y), amount: force, cause: cause)) }
        case let .severed(id, part, at, _): if let soul = souls[id], soul.lost & part.mark == 0 { souls[id]!.lost |= part.mark; renew(id); tell(Tiding(.maimed, id, by: lastBlow[id]?.by, at: SIMD2(at.x, at.y), word: "\(part)")) }
        default: break } } }
    private static let remembered: Set<Event> = [.died, .killed, .drained, .bitten, .maimed, .turned, .stole, .crowned, .spell, .possessed]
    private static let witnessed: Set<Event> = {
        var events = remembered
        for e in Lore.entries { for r in e.rules { if case let .seen(event) = r.when { events.insert(event) } } }
        return events
    }()
    /// What is worth knowing here is whom it happened to. Of everything else one remembers who did it.
    private static let suffered: Set<Event> = [.hurt, .died, .killed, .bitten, .drained, .maimed, .turned, .healed, .buried, .possessed]
    /// Done alone: whoever it is told of is also the one who did it.
    private static let alone: Set<Event> = [.built, .learned, .discovered, .plotted]
    private static let worldwide: Set<Event> = [.dawn, .dusk, .fullMoon, .bloodMoon, .aged, .year], quiet: Set<Event> = [.left, .month, .ate, .slept, .woke, .talked]
    private func react() { for t in tidings where !t.isReaction {
        if Self.worldwide.contains(t.event) || t.event == .ruled { for b in rota { for id in b {
            if t.event != .ruled { run(t.event, .to(t.event), id, nil, t) }
            if t.event == .bloodMoon || t.event == .ruled { run(t.event, .seen(t.event), id, nil, t) }
        } }; continue }
        if let w = t.who { builds[w]?.alerted = true; run(t.event, .to(t.event), w, t.other, t) }; if let o = t.other { run(t.event, .by(t.event), o, t.who, t) } else if let w = t.who, Self.alone.contains(t.event) { run(t.event, .by(t.event), w, nil, t) }
        guard Self.witnessed.contains(t.event), !Self.quiet.contains(t.event), let p = t.at else { continue }
        if t.event == .hurt {
            guard let victim = t.who, let striker = t.other, victim != striker, time >= (nextWitness[victim] ?? 0), souls[victim] != nil else { continue }
            nextWitness[victim] = time + 2
        } else if t.event == .joined || t.event == .founded {
            guard case let .group(g)? = t.subject, groups[g]?.kind == .village else { continue }
        }
        let sound: Float = t.event == .blast ? 14 : 6; var n = 0, saw: [BodyID] = []
        people.near(p, sound) { b in if b.id != t.who, b.id != t.other, isAlive(b.id) { saw.append(b.id); n += 1 }; return n < 12 }
        let about = Self.suffered.contains(t.event) ? t.who : t.other ?? t.who
        // A death by somebody's hand is told twice; what sticks is who did it to whom.
        let killer = t.other.flatMap { souls[$0] == nil || $0 == t.who ? nil : $0 }, sticks = Self.remembered.contains(t.event) && (t.event != .died || killer == nil)
        for id in saw { builds[id]?.alerted = true; run(t.event, .seen(t.event), id, about, t)
            guard sticks, let o = about else { continue }
            var m = Memory(event: t.event, other: o, name: souls[o]?.name ?? "", year: years, weight: 0.5 + abs(regard(id, t.who ?? o)))
            if t.event == .killed, let killer { m.other = killer; m.name = souls[killer]?.name ?? ""; m.what = "Saw \(say(killer)) kill \(say(o))"; m.at = p }
            remember(id, m) }
        if t.event == .killed || t.event == .stole, laws["hand.run.states"] != false {
            let states = part(StatesDomain.self)
            if t.event == .killed { states.murderEvidence(t, saw, self) }
            states.justiceEvidence(t, saw, self)
        }
    } }
    private func run(_ e: Event, _ way: Rule.When, _ id: BodyID, _ other: BodyID?, _ t: Tiding) { guard souls[id] != nil else { return }; if trial != nil { trial!.heard["\(way)", default: 0] += 1 }
        guard let rules = build(id)?.on[e] else { return }; for (key, r) in rules where r.when == way { follow(r, Moment(me: id, other: other, at: t.at ?? place(id), key: key, reactingToHurt: e == .hurt, was: other == t.who ? t.was : nil)) } }
    func follow(_ r: Rule, _ m: Moment) { let start = profileMind == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        defer { profileMind?("rule." + m.key, DispatchTime.now().uptimeNanoseconds - start) }
        for c in r.ifs where !holds(c, m) { return }; note(m.key); for t in r.thens { act(t, m) } }

    /// Once a second for each: what it is, where it stands, and what runs out.
    private static let biomeRules = Biome.allCases.map { terrainRules(.biome, "\($0)") }
    private static let coverRules = Cover.allCases.map { terrainRules(.cover, "\($0)") }
    private static func terrainRules(_ kind: Entry.Kind, _ name: String) -> [(String, Rule)] {
        guard let e = Lore.find(kind, name) else { return [] }
        return e.rules.compactMap { $0.when == .always ? (e.key, $0) : nil }
    }
    private func pulse() { let slot = Int(steps % 30); for id in rota[slot] { guard !dead.contains(id), !held.contains(id), var s = souls[id] else { continue }
        if !s.statuses.isEmpty {
            expiring.removeAll(keepingCapacity: true)
            for (k, until) in s.statuses where until <= time { expiring.append(k) }
            if !expiring.isEmpty {
                expiring.sort()
                for k in expiring {
                    souls[id]?.statuses[k] = nil; changeStatus(id, k, adding: false)
                    if let e = Source.book[.status]?[k], !e.entry.ending.isEmpty {
                        let m = Moment(me: id, other: nil, at: place(id), key: e.key)
                        for t in e.entry.ending { act(t, m) }
                    }
                }
                guard !dead.contains(id), let current = souls[id] else { continue }; s = current
            }
        }
        if let back = s.turnsBack, back <= time, let was = s.was { turn(id, into: was) }
        guard let b = build(id), let being = people.being(id) else { continue }; let p = SIMD2(being.place.x, being.place.y)
        // Five successive visits to a rota row cover one month. Only listeners pay for delivery.
        if UInt64(id.index / 30) % 5 == steps / 30 % 5, b.on[.month] != nil { run(.month, .to(.month), id, nil, Tiding(.month, id, at: p)) }
        for source in b.always {
            let m = Moment(me: id, other: nil, at: p, key: source.key)
            for rule in source.pulse {
                if source.entry.kind == .status, (source.voice || builds[id] !== b), !has(status: source.entry.id, id) { break }
                follow(rule, m)
            }
        }
        if let i = land.index(p), !being.isIndoors, !b.tags.contains(.flying) { if s.lastTile != i { souls[id]?.lastTile = i }; let t = land[i]
            if t.biome != .none { ground(Self.biomeRules[Int(t.biome.rawValue)], id, p) }; if t.cover != .none { ground(Self.coverRules[Int(t.cover.rawValue)], id, p) } } } }
    private func ground(_ rules: [(String, Rule)], _ id: BodyID, _ p: SIMD2<Float>) { for (key, rule) in rules { follow(rule, Moment(me: id, other: nil, at: p, key: key)) } }

    func holds(_ c: Rule.If, _ m: Moment) -> Bool { switch c {
        case let .me(t): has(m.me, tag: t); case let .other(t): m.was?.contains(t) ?? m.other.map { has($0, tag: t) } ?? false; case let .trait(t): has(m.me, t); case let .status(s): has(status: s, m.me)
        case let .need(n, x): (souls[m.me]?[n] ?? 1) < x; case let .ground(f, x): (m.at.flatMap(land.index).map { level(f, at: $0) } ?? 0) > x; case let .biome(b): m.at.flatMap(land.index).map { land[$0].biome == b } ?? false
        case let .law(l): isLaw(l); case let .age(a): age == a; case .night: isNight; case .indoors: people.being(m.me)?.isIndoors ?? false
        case let .stat(s, x): stats(m.me)[s] > x; case let .mood(below: x): (souls[m.me]?.mood ?? 0) < x; case let .healthBelow(x): (people.being(m.me)?.health ?? 1) < x; case .likesOther: m.other.map { regard(m.me, $0) > 0.2 } ?? false; case .hatesOther: m.other.map { regard(m.me, $0) < -0.2 } ?? false
        case let .sameGroup(k): m.other.map { souls[m.me]?[k] != 0 && souls[m.me]?[k] == souls[$0]?[k] } ?? false; case let .belongs(k): (souls[m.me]?[k] ?? 0) != 0; case let .chance(x): dice.roll() < x; case let .not(x): !holds(x, m)
        case .single: souls[m.me].map(isSingle) ?? false; case .paired: souls[m.me].map(isPaired) ?? false; case .grudge: souls[m.me].map { bearsGrudge(m.me, $0) } ?? false; case .rain: (m.at ?? place(m.me)).map(isRaining) ?? false; case .snow: m.at.flatMap(land.index).map(snowy) ?? false; case .kept: isKept(m.me) } }
    /// Under a cloud that rains, or under where it will be in a moment.
    func isRaining(over p: SIMD2<Float>) -> Bool { age == .greatRain || clouds.values.contains { c in guard c.kind == "raincloud" || c.kind == "thundercloud" else { return false }
        return [0, 2, 4].contains { (s: Float) in simd_distance(SIMD2(c.at.x, c.at.y) + c.drift * s, p) < c.size + 1 } } }
    private func isSingle(_ s: Soul) -> Bool { s.lover == nil && (s.statuses["mourning"] ?? 0) <= time }
    private func isPaired(_ s: Soul) -> Bool {
        guard let l = s.lover, let x = souls[l] else { return false }
        func rests(_ s: Soul) -> Bool { (s.statuses["pregnant"] ?? 0) > time || (s.statuses["afterglow"] ?? 0) > time }
        return !rests(s) && !rests(x)
    }
    /// Whether anybody could be hated enough to fight: for what they did, for what they are, or for the flag they stand under.
    private func bearsGrudge(_ id: BodyID, _ s: Soul) -> Bool {
        var worst = (s.feelings.values.min() ?? 0) + (build(id)?.enmity ?? 0); let k = s[.kingdom]
        if k != 0, worst >= -0.6, wars.contains(where: { $0.x == k || $0.y == k }) { worst -= 0.8 }
        return worst < -0.6
    }
    func act(_ t: Rule.Then, _ m: Moment) { let id = m.me; switch t {
        case let .need(n, x): if souls[id] != nil { souls[id]![n] += x }
        case let .health(x, w): if x < 0 { let damage = w == .sickness ? -x * (1.35 - 1.15 * resistance(id)) : -x; harm(id, damage, w, by: m.other, isReaction: m.reactingToHurt) } else if isAlive(id) { mend(id, x) }
        case let .afflict(s, x): afflict(id, s, for: Double(x)); case let .cure(s): cure(id, s); case let .gain(x): gain(id, x); case let .lose(x): lose(id, x)
        case let .ground(f, x, r): if let p = m.at { for i in land.under(p, Brush(radius: r)) { if f == .blood { part(GoreDomain.self).addBlood(self, i, x) } else { land.edit(i) { $0[f] += x; $0.isTouched = true } } } }
        case let .biome(b, r): if let p = m.at { for i in land.under(p, Brush(radius: r)) where !land[i].isBuilt && !land[i].soil.isSea { land.edit(i) { $0.biome = b; $0.isTouched = true } } }
        case let .mood(x, why): cheer(id, x, why); case let .feel(x): if let o = m.other { feel(id, for: o, x) }
        // Becoming one of them takes a place among them, like being born one.
        case let .turn(s, x): if let k = Lore.species[s], hasRoom(for: k) { turn(id, into: s, forSeconds: Double(x), by: m.other) }; case let .spawn(s): if let p = m.at { create(s, at: p) }
        case let .drop(g, n): if let v = souls[id]?[.village], groups[v] != nil { groups[v]!.goods[g, default: 0] += n }
        // A trait says on its card what its end does to others; the bang itself is light, noise and a shove.
        case let .tell(e): tell(Tiding(e, id, by: m.other, at: m.at, word: e == .blast && m.key.hasPrefix("trait.") ? "bang" : "")); case let .renown(n): souls[id]?.renown += n; case let .money(n): if let x = souls[id]?.money { souls[id]!.money = max(0, x + n) }
        case let .pocket(n): if let o = m.other, o != id, souls[id] != nil, let purse = souls[o]?.money, purse > 0 {
            let coins = min(n, purse); heed(.being(o)); heed(.being(id)); souls[o]!.money -= coins; souls[id]!.money += coins; tell(Tiding(.stole, o, by: id, at: m.at)) }
        case let .other(x): if let o = m.other, souls[o] != nil { act(x, Moment(me: o, other: id, at: place(o) ?? m.at, key: m.key, reactingToHurt: m.reactingToHurt)) }
        case let .near(tag, radius, effect):
            guard let p = m.at else { return }
            // Collect before applying: a nested rule can move or remove its neighbours.
            withUnsafeTemporaryAllocation(of: BodyID.self, capacity: 24) { targets in
                var count = 0
                people.near(p, radius) { other in
                    if other.id != id, tag == nil || has(other.id, tag: tag!) {
                        targets.initializeElement(at: count, to: other.id); count += 1
                    }
                    return count < targets.count
                }
                for i in 0..<count {
                    let o = targets[i]
                    switch effect {
                    case let .cure(status): cure(o, status)
                    case let .afflict(status, seconds): afflict(o, status, for: Double(seconds))
                    case let .mood(change, thought): cheer(o, change, thought)
                    case let .need(need, amount): souls[o]?[need] += amount
                    default: if souls[o] != nil { act(effect, Moment(me: o, other: id, at: place(o), key: m.key, reactingToHurt: m.reactingToHurt)) }
                    }
                }
            }
        }
    }

    // MARK: Minds
    /// Keep the cadence promised to pursuit handlers. Deliberation is separate:
    /// an interrupted mind responds now; a busy one only checks back on its turn.
    private static let pressure = SIMD8<Float>(0.4, 0.4, 0.35, 0.2, 0.85, 0, 0, 0.4)
    private func think() {
        let phase = Int(steps % 30)
        let interval = 10 / Int(Self.framesPerTick)
        for slot in stride(from: phase % interval, to: 30, by: interval) {
            let turn = slot == phase, combatOnly = slot % 10 != phase % 10
            for id in rota[slot] {
                guard !dead.contains(id), (driven.isEmpty || !driven.contains(id)), (held.isEmpty || !held.contains(id)), let s = souls[id], !s.isEgg else { continue }
                // A blow can fall every third of a physical second. A mind
                // changes jobs or reconsiders needs only on the calendar beat.
                if combatOnly && !Moves.inCombat(s.urge, id, self) { continue }
                if s.isConfined {
                    if !combatOnly { part(StatesDomain.self).prisonTurn(id, self) }
                    continue
                }
                let mind = builds[id]
                let low = s.needs .< Self.pressure
                let alerted = mind.map { $0.alerted || any(low .& ($0.previousNeeds .>= Self.pressure)) } ?? true
                if !combatOnly { mind?.previousNeeds = s.needs }
                if s.urge.isEmpty {
                    if !turn && !alerted { continue }
                } else {
                    let current = s.urge
                    switch pursue(current, id) {
                    case .going:
                        if combatOnly { continue }
                        let reconsider = turn && (steps / 30 + UInt64(id.index / 30)) % 3 == 0
                        if alerted || (turn && any(low)) || reconsider {
                            let layer = Lore.urge[current]?.layer
                            if layer != .now, let u = choose(id, above: layer) { begin(u, id) }
                        }
                        continue
                    case .done, .failed:
                        guard souls[id]?.urge == current else { continue }
                        if souls[id] != nil { souls[id]!.rests[current] = time + Double(Lore.urge[current]?.rest ?? 5) }
                        souls[id]?.urge = ""
                        // A fight that is over leaves nobody swinging.
                        if combatOnly || current == "gifts.fight" || Moves.inCombat(current, id, self) { people.order(id, nil) }
                        if combatOnly { continue }
                    }
                }
                // A wish nothing can be done about rests, and the next best one gets its try now instead of a whole turn later.
                for _ in 0..<3 {
                    guard let u = choose(id, above: nil) else { people.order(id, nil); break }
                    begin(u, id)
                    guard let s = souls[id], s.urge.isEmpty else { break }
                }
            }
        }
    }
    private func pursue(_ urge: UrgeID, _ id: BodyID) -> Pursuit {
        let start = profileMind == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        defer { profileMind?("pursue." + urge, DispatchTime.now().uptimeNanoseconds - start) }
        return pursuing[urge]?.pursue(urge, id, self) ?? .failed
    }
    /// A wish takes over only once it is really under way. If nothing can be done about it, or it is done on the spot, whoever had it goes on with what it was doing.
    private func begin(_ u: Urge, _ id: BodyID) {
        guard let was = souls[id]?.urge, let task = souls[id]?.task else { return }
        let runners = builds[id]?.runners ?? []
        souls[id]!.urge = u.id; souls[id]!.task = u.name
        let step = pursue(u.id, id)
        guard souls[id] != nil else { return }
        if step != .going {
            souls[id]!.rests[u.id] = time + Double(u.rest)
            guard souls[id]!.urge == u.id else { return }
            if was.isEmpty || has(status: "asleep", id) { souls[id]!.urge = "" } else {
                souls[id]!.urge = was; souls[id]!.task = task; part(BodyDomain.self).acts[id]?.isOut = true
            }
            if step == .failed { return }
        } else { note("urge." + u.id) }
        // What was dropped for it comes first among the things it nearly did.
        var nearly = was.isEmpty || was == u.id || souls[id]!.urge == was ? [] : [was]
        for x in runners where nearly.count < 3 && !nearly.contains(x) { nearly.append(x) }
        if nearly != souls[id]!.nearly { souls[id]!.nearly = nearly }
    }

    static let wishes = Urge.Layer.allCases.reversed().flatMap { layer in
        Lore.urges.filter { $0.layer == layer }.map(Wish.init)
    }
    static let wishIndex = Dictionary(wishes.enumerated().map { ($0.element.urge.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    func indexWishes() {
        common = Array(repeating: 0, count: (Self.wishes.count + 63) / 64)
        candidates = Array(repeating: 0, count: common.count); multipliers = Array(repeating: 1, count: Self.wishes.count)
        for (i, w) in Self.wishes.enumerated() where w.urge.isCommon && pursuing[w.urge.id] != nil {
            common[i / 64] |= 1 << (i % 64)
        }
    }
    /// The most pressing layer with something to do wins; within it chance decides by weight. `above`: only what is more pressing than that.
    private func choose(_ id: BodyID, above: Urge.Layer?) -> Urge? { let start = profileMind == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        defer { profileMind?("choose", DispatchTime.now().uptimeNanoseconds - start) }
        guard let b = build(id), let s = souls[id] else { return nil }
        b.alerted = false; b.previousNeeds = s.needs
        var location: SIMD2<Float>?
        func fitsWish(_ c: Rule.If) -> Bool {
            switch c {
            case let .me(t): b.tags.contains(t)
            case let .trait(t): s.traits.contains(t)
            case let .status(t): (s.statuses[t] ?? -.infinity) > time
            case let .need(n, x): s[n] < x
            case let .mood(x): s.mood < x
            case let .belongs(k): s[k] != 0
            case let .not(inner): !fitsWish(inner)
            case let .age(a): age == a
            case let .law(l): isLaw(l)
            case let .stat(k, x): b.stats[k] > x
            case .night: isNight
            case let .chance(x): dice.roll() < x
            case .single: isSingle(s)
            case .paired: isPaired(s)
            case .grudge: bearsGrudge(id, s)
            default: holds(c, Moment(me: id, other: nil, at: location, key: ""))
            }
        }
        if b.ladder == nil || b.revision != lawRevision {
            // Start with the lawful common urges, then visit only this being's modifiers.
            // Bit order is the original book order, not dictionary iteration order.
            for i in common.indices { candidates[i] = common[i] }
            for (key, weight) in b.urges {
                guard let i = Self.wishIndex[key], pursuing[key] != nil else { continue }
                candidates[i / 64] |= 1 << (i % 64); multipliers[i] = weight
            }
            var options: [Choice] = []
            options.reserveCapacity(32)
            for (word, bits) in candidates.enumerated() {
                var remaining = bits
                while remaining != 0 {
                    let i = word * 64 + remaining.trailingZeroBitCount
                    remaining &= remaining - 1
                    let w = Self.wishes[i], multiplier = multipliers[i]
                    multipliers[i] = 1
                    if multiplier > 0, w.fixed.allSatisfy(fitsWish) {
                        options.append(Choice(wish: w, weight: w.urge.weight * multiplier))
                    }
                }
            }
            b.ladder = options; b.revision = lawRevision
        }
        eligible.removeAll(keepingCapacity: true)
        var sum: Float = 0, layer: Urge.Layer?
        for candidate in b.ladder! {
            let w = candidate.wish
            if let layer, w.urge.layer != layer { break }
            if let above, w.urge.layer.rawValue <= above.rawValue { break }
            if !w.tests.isEmpty {
                if location == nil, w.needsPlace { location = place(id) }
                if !w.tests.allSatisfy(fitsWish) { continue }
            }
            if !s.hushed.isEmpty, s.hushed.contains(w.urge.id) { continue }
            if !s.rests.isEmpty, let until = s.rests[w.urge.id], until > time { continue }
            layer = w.urge.layer; eligible.append(candidate); sum += candidate.weight
        }
        guard !eligible.isEmpty else { return nil }
        var draw = dice.roll() * sum
        let won = eligible.first { draw -= $0.weight; return draw < 0 } ?? eligible.last!
        var first: Choice?, second: Choice?, third: Choice?
        func ahead(_ w: Choice, _ old: Choice?) -> Bool {
            guard let old else { return true }
            if w.wish.urge.layer != old.wish.urge.layer { return w.wish.urge.layer.rawValue > old.wish.urge.layer.rawValue }
            return w.weight == old.weight ? w.wish.urge.id < old.wish.urge.id : w.weight > old.weight
        }
        func line(_ w: Choice) {
            if ahead(w, first) { third = second; second = first; first = w }
            else if ahead(w, second) { third = second; second = w }
            else if ahead(w, third) { third = w }
        }
        for w in eligible where w.wish !== won.wish && w.wish.urge.id != s.urge { line(w) }
        // Work left standing for a nap counts too. Idling does not: nobody gives that up.
        if third == nil, let top = layer?.rawValue, top > Urge.Layer.daily.rawValue {
            for w in b.ladder! where w.wish.urge.layer.rawValue < top {
                let u = w.wish.urge
                if u.layer.rawValue < Urge.Layer.daily.rawValue { break }
                if w.wish.isPlain, u.id != s.urge, !s.hushed.contains(u.id), (s.rests[u.id] ?? 0) <= time, w.wish.tests.allSatisfy(fitsWish) { line(w) }
            }
        }
        b.runners.removeAll(keepingCapacity: true)
        if let first { b.runners.append(first.wish.urge.id) }; if let second { b.runners.append(second.wish.urge.id) }; if let third { b.runners.append(third.wish.urge.id) }
        return won.wish.urge
    }
}
