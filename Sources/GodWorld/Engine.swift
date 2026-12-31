import Foundation
import simd
import VoxelEngine
import WorldSim

// Runs the rules: what everybody is made of, what happens to them, and what their minds choose. Knows no entry by name.

extension Lore { public static let species: [String: Species] = Dictionary(Realm.kinds.flatMap { $0.species }.map { ($0.id, $0) }) { a, _ in a }
    static let speciesOfKind: [BodyKind: String] = Dictionary(Realm.kinds.flatMap { $0.species }.map { ($0.kind, $0.id) }) { a, _ in a } }

/// A being worked out from all its sources, until one of them changes.
final class Build { var stats = Stats.plain, tags = Tags(), always: [(String, StatusID?, Rule)] = [], on: [Event: [(String, Rule)]] = [:], urges: [UrgeID: Float] = [:], ladder: [[Wish]]?, regard: [(Tag, Float)] = []
    /// Spells and moves it can use, sorted.
    var arts: [String] = [] }
/// An urge somebody can have at all, and its weight for them. Shared by reference: copying urges was most of the cost of a mind.
final class Wish: Sendable { let urge: Urge, weight: Float, law: String; init(_ u: Urge, _ w: Float) { (urge, weight) = (u, w); law = "hand.run." + u.id.prefix { $0 != "." } } }
/// One rule's here and now.
struct Moment { var me: BodyID, other: BodyID?, at: SIMD2<Float>?, key: String, reactingToHurt = false }

extension Realm {
    func note(_ key: String) { tally[key, default: 0] += 1 }
    /// Something it is made of changed.
    public func renew(_ id: BodyID) { builds[id] = nil }
    /// Everything somebody is, bears, wears and belongs to that has a say in its numbers, and how strongly.
    func sources(_ id: BodyID) -> [(Entry, Float)] { guard let s = souls[id] else { return [] }; var from: [(Entry, Float)] = []; func take(_ k: Entry.Kind, _ n: String, _ much: Float = 1) { if let e = Lore.find(k, n) { from.append((e, much)) } }
        take(.species, s.species); for t in s.traits.sorted() { take(.trait, t) }; for t in s.statuses.keys.sorted() { take(.status, t) }; if !s.job.isEmpty { take(.job, s.job) }; if !s.office.isEmpty { take(.job, s.office) }
        for slot in Item.Slot.allCases { if let i = s.items[slot].flatMap({ items[$0] }), i.wear > 0 { take(.item, i.kind); if var m = Lore.find(.material, i.material) { m.add = m.add.filter { i.slot.takes($0.key) }; from.append((m, 1)) }; for q in i.qualities.keys.sorted() { take(.quality, q, Float(i.qualities[q]!)) } } }
        for k in GroupKind.allCases { if let t = k.traits, let g = groups[s[k]] { for x in g.traits.sorted() { take(t, x) } } }; take(.age, age.rawValue)
        // Whoever bears something that names a spell or a move can use it.
        var arts = s.spells; for (e, _) in from { if e.kind == .trait, Lore.find(.move, e.id) != nil { arts.insert(e.id) }; for k in e.affects { if k.hasPrefix("spell.") { arts.insert(String(k.dropFirst(6))) } else if k.hasPrefix("move.") { arts.insert(String(k.dropFirst(5))) } } }
        for p in parts { arts.formUnion(p.arts(of: id, self)) }; for a in arts.sorted() { take(Lore.find(.spell, a) != nil ? .spell : .move, a) }
        return from }
    func build(_ id: BodyID) -> Build? { if let b = builds[id] { return b }; guard let s = souls[id] else { return nil }; let start = profileMind == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        defer { profileMind?("build", DispatchTime.now().uptimeNanoseconds - start) }
        let b = Build(); builds[id] = b
        // Always in the same order: float sums depend on it.
        let from = sources(id); b.arts = from.filter { $0.0.kind == .spell || $0.0.kind == .move }.map(\.0.id); var add = SIMD32<Float>.zero, times = SIMD32<Float>(repeating: 1), likes: [Tag: Float] = [:]
        if let m = groups[s[.make]]?.make { for (k, v) in m.add { add[k.rawValue] += v }; for (k, v) in m.times { times[k.rawValue] *= v }; for (k, v) in s.sex == .male ? m.his : s.sex == .female ? m.hers : [:] { add[k.rawValue] += v } }
        for (i, k) in BodyDomain.skills.enumerated() { add[k.rawValue] += s.skills[i] }
        for (e, much) in from { for (k, v) in e.add { add[k.rawValue] += v * much }; for (k, v) in e.times { times[k.rawValue] *= much == 1 ? v : 1 + (v - 1) * much }; b.tags.formUnion(e.tags)
            for r in e.rules { if let v = r.when.event { b.on[v, default: []].append((e.key, r)) } else { b.always.append((e.key, e.kind == .status ? e.id : nil, r)) } }
            for (u, v) in e.urges { b.urges[u] = (b.urges[u] ?? 1) * v }; for (t, v) in e.regard { likes[t, default: 0] += v } }
        b.regard = likes.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key, $0.value) }
        let grown: Float = s.isGrown ? 1 : 0.55, level = Float(s.level - 1); add[Stat.health.rawValue] += level * 6; add[Stat.damage.rawValue] += level * 0.8
        b.stats.all = (b.stats.all + add) * times; b.stats.all.replace(with: 0, where: b.stats.all .< 0); if !Figures.hasYoung(Lore.species[s.species]?.kind ?? .civilian) { b.stats[.size] *= grown }; b.stats[.damage] *= grown; b.stats[.pace] = max(0.05, b.stats[.pace])
        for x in [Stat.loyalty, .charm, .diplomacy, .stealth, .will] { b.stats[x] = add[x.rawValue] * times[x.rawValue] }
        if !s.isGrown { b.tags.insert(.child) }; if ["king", "heir"].contains(s.office) { b.tags.insert(.royal) }; if s.renown >= 100 { b.tags.insert(.famous) }; if s.money >= 500 { b.tags.insert(.wealthy) }
        tune(id, b); return b }
    /// How the numbers show in the body. Parts may colour it further through `tints`.
    /// Whoever is drawn at every stage of life gets the look of the one it is in.
    private func tune(_ id: BodyID, _ b: Build) { if let s = souls[id], let was = people.being(id) { let look = Figures.look(was.look, was.kind, s.isEgg ? .egg : s.isGrown ? .grown : .young); if look != was.look { people.turn(id, into: was.kind, look: look) } }
        var t = Tuning(pace: b.stats[.pace], strength: b.stats[.damage] / 10, armour: 1 + b.stats[.armour] / 50, isShielded: has(status: "shielded", id), size: b.stats[.size]); t.reach = b.stats[.reach]; t.life = max(0.01, b.stats[.health] / 100)
        for p in parts { p.dress(id, &t, self) }; Figures.dress(id, &t, self); people.tune(id, t) }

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
    private func hear() { for e in events { switch e { case let .fell(id): died(id); case let .gone(id): forget(id)
        case let .wound(id, at, _, force, cause): if isAlive(id) { let by = people.striker(of: id) ?? lastBlow[id]?.by; lastBlow[id] = (by, cause); tell(Tiding(cause == .bite ? .bitten : .hurt, id, by: by, at: SIMD2(at.x, at.y), amount: force, cause: cause)) }
        case let .severed(id, part, at, _): if let soul = souls[id], soul.lost & part.mark == 0 { souls[id]!.lost |= part.mark; renew(id); tell(Tiding(.maimed, id, by: lastBlow[id]?.by, at: SIMD2(at.x, at.y), word: "\(part)")) }
        default: break } } }
    private static let remembered: Set<Event> = [.died, .killed, .drained, .bitten, .maimed, .turned, .stole, .crowned, .spell, .possessed]
    private static let witnessed: Set<Event> = {
        var events = remembered
        for e in Lore.entries { for r in e.rules { if case let .seen(event) = r.when { events.insert(event) } } }
        return events
    }()
    private static let worldwide: Set<Event> = [.dawn, .dusk, .fullMoon, .bloodMoon, .aged, .year], quiet: Set<Event> = [.left, .month, .ate, .slept, .woke, .talked]
    private func react() { for t in tidings where !t.isReaction {
        if Self.worldwide.contains(t.event) || t.event == .ruled { for b in rota { for id in b {
            if t.event != .ruled { run(t.event, .to(t.event), id, nil, t) }
            if t.event == .bloodMoon || t.event == .ruled { run(t.event, .seen(t.event), id, nil, t) }
        } }; continue }
        if let w = t.who { run(t.event, .to(t.event), w, t.other, t) }; if let o = t.other { run(t.event, .by(t.event), o, t.who, t) }
        guard Self.witnessed.contains(t.event), !Self.quiet.contains(t.event), let p = t.at else { continue }
        if t.event == .hurt {
            guard let victim = t.who, let striker = t.other, victim != striker, time >= (nextWitness[victim] ?? 0), souls[victim] != nil else { continue }
            nextWitness[victim] = time + 2
        } else if t.event == .joined || t.event == .founded {
            guard case let .group(g)? = t.subject, groups[g]?.kind == .village else { continue }
        }
        let sound: Float = t.event == .blast ? 14 : 6; var n = 0, saw: [BodyID] = []
        people.near(p, sound) { b in if b.id != t.who, b.id != t.other, isAlive(b.id) { saw.append(b.id); n += 1 }; return n < 12 }
        for id in saw { run(t.event, .seen(t.event), id, t.event == .hurt ? t.who : t.other ?? t.who, t); if let o = t.other ?? t.who, Self.remembered.contains(t.event) { remember(id, Memory(event: t.event, other: o, name: souls[o]?.name ?? "", year: years, weight: 0.5 + abs(regard(id, t.who ?? o)))) } } } }
    private func run(_ e: Event, _ way: Rule.When, _ id: BodyID, _ other: BodyID?, _ t: Tiding) { guard souls[id] != nil, let rules = build(id)?.on[e] else { return }; for (key, r) in rules where r.when == way { follow(r, Moment(me: id, other: other, at: t.at ?? place(id), key: key, reactingToHurt: e == .hurt)) } }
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
    private func pulse() { let slot = Int(steps % 30); for id in rota[slot] { guard isAlive(id), !held.contains(id), var s = souls[id] else { continue }
        var over: [StatusID] = []; for (k, until) in s.statuses where until <= time { over.append(k) }
        if !over.isEmpty { for k in over.sorted() { souls[id]?.statuses[k] = nil; renew(id); if let e = Lore.find(.status, k) { let m = Moment(me: id, other: nil, at: place(id), key: e.key); for t in e.ending { act(t, m) } } }; guard isAlive(id) else { continue }; s = souls[id]! }
        if let back = s.turnsBack, back <= time, let was = s.was { turn(id, into: was) }
        guard let b = build(id), let being = people.being(id) else { continue }; let p = SIMD2(being.place.x, being.place.y)
        // Five successive visits to a rota row cover one month. Only listeners pay for delivery.
        if b.on[.month] != nil, UInt64(id.index / 30) % 5 == steps / 30 % 5 { run(.month, .to(.month), id, nil, Tiding(.month, id, at: p)) }
        for (key, status, r) in b.always {
            // An earlier rule can cure the condition; its remaining effects must not fire.
            if let status, builds[id] !== b, !has(status: status, id) { continue }
            follow(r, Moment(me: id, other: nil, at: p, key: key))
        }
        if let i = land.index(p), !being.isIndoors, !b.tags.contains(.flying) { if s.lastTile != i { souls[id]?.lastTile = i }; let t = land[i]
            if t.biome != .none { ground(Self.biomeRules[Int(t.biome.rawValue)], id, p) }; if t.cover != .none { ground(Self.coverRules[Int(t.cover.rawValue)], id, p) } } } }
    private func ground(_ rules: [(String, Rule)], _ id: BodyID, _ p: SIMD2<Float>) { for (key, rule) in rules { follow(rule, Moment(me: id, other: nil, at: p, key: key)) } }

    func holds(_ c: Rule.If, _ m: Moment) -> Bool { switch c {
        case let .me(t): has(m.me, tag: t); case let .other(t): m.other.map { has($0, tag: t) } ?? false; case let .trait(t): has(m.me, t); case let .status(s): has(status: s, m.me)
        case let .need(n, x): (souls[m.me]?[n] ?? 1) < x; case let .ground(f, x): (m.at.flatMap(land.index).map { level(f, at: $0) } ?? 0) > x; case let .biome(b): m.at.flatMap(land.index).map { land[$0].biome == b } ?? false
        case let .law(l): isLaw(l); case let .age(a): age == a; case .night: isNight; case .indoors: people.being(m.me)?.isIndoors ?? false
        case let .stat(s, x): stats(m.me)[s] > x; case let .mood(below: x): (souls[m.me]?.mood ?? 0) < x; case let .healthBelow(x): (people.being(m.me)?.health ?? 1) < x; case .likesOther: m.other.map { regard(m.me, $0) > 0.2 } ?? false; case .hatesOther: m.other.map { regard(m.me, $0) < -0.2 } ?? false
        case let .sameGroup(k): m.other.map { souls[m.me]?[k] != 0 && souls[m.me]?[k] == souls[$0]?[k] } ?? false; case let .belongs(k): (souls[m.me]?[k] ?? 0) != 0; case let .chance(x): dice.roll() < x; case let .not(x): !holds(x, m) } }
    func act(_ t: Rule.Then, _ m: Moment) { let id = m.me; switch t {
        case let .need(n, x): if souls[id] != nil { souls[id]![n] += x }
        case let .health(x, w): if x < 0 { let damage = w == .sickness ? -x * (1.35 - 1.15 * resistance(id)) : -x; harm(id, damage, w, by: m.other, isReaction: m.reactingToHurt) } else if isAlive(id) { mend(id, x) }
        case let .afflict(s, x): afflict(id, s, for: Double(x)); case let .cure(s): cure(id, s); case let .gain(x): gain(id, x); case let .lose(x): lose(id, x)
        case let .ground(f, x, r): if let p = m.at { for i in land.under(p, Brush(radius: r)) { if f == .blood { part(GoreDomain.self).addBlood(self, i, x) } else { land.edit(i) { $0[f] += x; $0.isTouched = true } } } }
        case let .biome(b, r): if let p = m.at { for i in land.under(p, Brush(radius: r)) where !land[i].isBuilt && !land[i].soil.isSea { land.edit(i) { $0.biome = b; $0.isTouched = true } } }
        case let .mood(x, why): cheer(id, x, why); case let .feel(x): if let o = m.other { feel(id, for: o, x) }
        case let .turn(s, x): turn(id, into: s, forSeconds: Double(x), by: m.other); case let .spawn(s): if let p = m.at { create(s, at: p) }
        case let .drop(g, n): if let v = souls[id]?[.village], groups[v] != nil { groups[v]!.goods[g, default: 0] += n }
        case let .tell(e): tell(Tiding(e, id, by: m.other, at: m.at)); case let .renown(n): souls[id]?.renown += n; case let .money(n): if let x = souls[id]?.money { souls[id]!.money = max(0, x + n) }
        case let .other(x): if let o = m.other, souls[o] != nil { act(x, Moment(me: o, other: id, at: place(o) ?? m.at, key: m.key, reactingToHurt: m.reactingToHurt)) }
        case let .near(tag, r, x): if let p = m.at { var all: [BodyID] = []; people.near(p, r) { if $0.id != id, tag == nil || has($0.id, tag: tag!) { all.append($0.id) }; return all.count < 24 }; for o in all where souls[o] != nil { act(x, Moment(me: o, other: id, at: place(o), key: m.key, reactingToHurt: m.reactingToHurt)) } } } }

    // MARK: Minds
    /// About three times a second for each: go on with what it is at, or choose anew.
    private func think() { let n = Int(steps % 10); for slot in [n, n + 10, n + 20] { for id in rota[slot] { guard !dead.contains(id), !driven.contains(id), !held.contains(id), let s = souls[id], !s.isEgg else { continue }
        // Keep pursuit, danger and newly changed statuses responsive. Calm minds
        // without a task need not search the whole ladder three times a second.
        let turn = slot == Int(steps % 30)
        let calm = s.statuses.isEmpty && s[.safety] > 0.5 && s[.food] > 0.4 && s[.sleep] > 0.3 && s[.blood] > 0.6 && s[.current] > 0.4 && s[.warmth] > 0.3 && s.mood > -0.3
        if s.urge.isEmpty, !turn, calm, !s.rests.isEmpty { continue }
        if !s.urge.isEmpty { switch pursue(s.urge, id) { case .going: if turn, !calm || (UInt64(id.index / 30) + steps / 30) % 2 == 0, let u = choose(id, above: Lore.urge[s.urge]?.layer) { begin(u, id) }; continue
            case .done, .failed: if souls[id] != nil { souls[id]!.rests[s.urge] = time + Double(Lore.urge[s.urge]?.rest ?? 5) }; souls[id]?.urge = ""; if !turn, calm { people.order(id, nil); continue } } }
        if let u = choose(id, above: nil) { begin(u, id) } else { people.order(id, nil) } } } }
    private func pursue(_ urge: UrgeID, _ id: BodyID) -> Pursuit {
        let start = profileMind == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        defer { profileMind?("pursue." + urge, DispatchTime.now().uptimeNanoseconds - start) }
        return pursuing[urge]?.pursue(urge, id, self) ?? .failed
    }
    private func begin(_ u: Urge, _ id: BodyID) { souls[id]?.urge = u.id; souls[id]?.task = u.name; if pursue(u.id, id) != .going { if souls[id] != nil { souls[id]!.rests[u.id] = time + Double(u.rest) }; souls[id]?.urge = "" } else { note("urge." + u.id) } }

    private static let ladder: [[Wish]] = Urge.Layer.allCases.reversed().map { l in Lore.urges.filter { $0.layer == l }.map { Wish($0, $0.weight) } }
    private func ladder(_ b: Build) -> [[Wish]] { if let l = b.ladder { return l }; let l = Self.ladder.map { $0.compactMap { x -> Wish? in guard let w = b.urges[x.urge.id] else { return x.urge.isCommon ? x : nil }; return w > 0 ? Wish(x.urge, x.weight * w) : nil } }.filter { !$0.isEmpty }; b.ladder = l; return l }
    /// The most pressing layer with something to do wins; within it chance decides by weight. `above`: only what is more pressing than that.
    private func choose(_ id: BodyID, above: Urge.Layer?) -> Urge? { let start = profileMind == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        defer { profileMind?("choose", DispatchTime.now().uptimeNanoseconds - start) }
        guard let b = build(id), let s = souls[id] else { return nil }
        func fitsWish(_ c: Rule.If) -> Bool {
            switch c {
            case let .me(t): b.tags.contains(t)
            case let .trait(t): s.traits.contains(t)
            case let .status(t): (s.statuses[t] ?? -.infinity) > time
            case let .need(n, x): s[n] < x
            case let .mood(x): s.mood < x
            case let .belongs(k): s[k] != 0
            case let .not(inner): !fitsWish(inner)
            default: holds(c, Moment(me: id, other: nil, at: place(id), key: ""))
            }
        }
        for layer in ladder(b) { if let a = above, layer[0].urge.layer.rawValue <= a.rawValue { return nil }
            eligible.removeAll(keepingCapacity: true); var sum: Float = 0
            for w in layer where allRunning || laws[w.law] != false { if !s.hushed.isEmpty, s.hushed.contains(w.urge.id) { continue }; if !s.rests.isEmpty, let r = s.rests[w.urge.id], r > time { continue }; var fits = true; for c in w.urge.ifs where !fitsWish(c) { fits = false; break }; if fits { eligible.append(w); sum += w.weight } }
            guard !eligible.isEmpty else { continue }; var x = dice.roll() * sum; let won = eligible.first { x -= $0.weight; return x < 0 } ?? eligible.last!
            var first: Wish?, second: Wish?, third: Wish?
            func ahead(_ w: Wish, _ old: Wish?) -> Bool {
                guard let old else { return true }
                return w.weight == old.weight ? w.urge.id < old.urge.id : w.weight > old.weight
            }
            for w in eligible where w !== won {
                if ahead(w, first) { third = second; second = first; first = w }
                else if ahead(w, second) { third = second; second = w }
                else if ahead(w, third) { third = w }
            }
            if first != nil || !s.nearly.isEmpty {
                var next: [String] = []; next.reserveCapacity(3)
                if let first { next.append(first.urge.id) }; if let second { next.append(second.urge.id) }; if let third { next.append(third.urge.id) }
                souls[id]?.nearly = next
            }
            return won.urge }
        return nil }
}
