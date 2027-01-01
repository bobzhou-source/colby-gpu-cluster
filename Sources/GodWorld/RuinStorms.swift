import Foundation
import simd
import VoxelEngine
import WorldSim

// What the years bring: the schedule of disasters, storms and quakes, and the visitors who come with them. Plus the toys that travel.

/// `size`: 0.6 ... 6. It carries what it picked up.
struct Whirl: Codable { var id: Ref, at: SIMD2<Float>, way: Float, size: Float, left: Float, water: Float = 0, solder = 0, stroke = 0, deed: Int? = nil }
/// Something that works on an area for a while: "quake", "heatwave". `isGentle`: strips and frightens, moves no ground.
/// `began`: no two quakes at one spot break the ground along the same lines.
struct Trouble: Codable { var kind: String, at: SIMD2<Float>, radius, left: Float, isGentle: Bool, stroke = 0, deed: Int? = nil, began: Double? = nil }
struct Sleigh: Codable { var at: SIMD2<Float>, way: Float, next: Double, picture: InstanceID = 0, stroke = 0, deed: Int? = nil }
/// A disaster until the last of it is over: who was in it, what it cost and who helped. `isVisit`: somebody came, and is the disaster.
struct Woe: Codable { var what: String, at: SIMD2<Float>, radius: Float, began, last: Double, deed: Int?, stroke = 0, isVisit: Bool, guests, there: [BodyID]
    var place: String?, dead = 0, lost = 0, helpers: [BodyID: Int] = [:] }

/// When one may come. No ages: any of them.
struct Calamity: Sendable { var id: String, weight: Float = 1, ages: [Age: Float] = [:], isNatural = false, people = 0, villages = 0, side = 0, guest = "", limit = 0
    static let all: [Calamity] = [
        Calamity(id: "quake", weight: 1, isNatural: true), Calamity(id: "heatwave", ages: [.longNoon: 3, .overclock: 1], isNatural: true), Calamity(id: "meteor", weight: 0.8, isNatural: true), Calamity(id: "whirl", ages: [.greatRain: 3, .strayMagic: 1, .smog: 1], isNatural: true),
        Calamity(id: "bandits", ages: [.smog: 2, .blackout: 1], people: 20, villages: 1, guest: "bandit", limit: 4), Calamity(id: "slumber", ages: [.smog: 2, .strayMagic: 0.5], people: 10, guest: "manyeyes", limit: 2),
        Calamity(id: "dragon", ages: [.overclock: 1, .blackout: 1, .deepFreeze: 0.7], people: 30, side: 96, guest: "wyrm", limit: 1), Calamity(id: "hexer", ages: [.strayMagic: 1.5, .yellowSign: 1, .blackout: 0.5], people: 10, guest: "hexer", limit: 1),
        Calamity(id: "gourd", ages: [.longNoon: 1, .strayMagic: 1.5], people: 10, villages: 1, guest: "pumpkinling", limit: 1), Calamity(id: "interns", ages: [.blackout: 0.7, .overclock: 0.5], people: 40, villages: 1, guest: "intern", limit: 3),
        Calamity(id: "frost", ages: [.deepFreeze: 2], people: 10, guest: "frostling", limit: 5), Calamity(id: "madthoughts", ages: [.yellowSign: 3, .twinMoons: 1], people: 15, villages: 1),
        Calamity(id: "necromancer", ages: [.blackout: 2, .yellowSign: 1], people: 15, guest: "necromancer", limit: 1), Calamity(id: "snowmen", ages: [.deepFreeze: 2], people: 5, guest: "snowman", limit: 3),
        Calamity(id: "saucers", ages: [.twinMoons: 2], people: 20, guest: "saucer", limit: 1), Calamity(id: "embers", ages: [.overclock: 2, .yellowSign: 0.7], people: 15, guest: "emberling", limit: 4),
        Calamity(id: "tangle", ages: [.twinMoons: 1.5, .yellowSign: 0.5], people: 15, guest: "fleshbeast", limit: 2)] }

extension RuinDomain {
    // MARK: The schedule
    /// One is drawn about every year and a third, and half of the draws come to nothing; under a kind morning three of four.
    func draw(_ r: Realm) { kept.next = r.years + 1 + Double(r.dice.roll()) * 0.7; guard r.dice.roll() < (r.age == .morning ? 0.25 : 0.5) else { return }
        var people = 0, kinds: [String: Int] = [:]; for (id, s) in r.souls where r.isAlive(id) { kinds[s.species, default: 0] += 1; if Lore.species[s.species]?.isSapient == true { people += 1 } }; let v = villages(r).count
        let bag = Calamity.all.compactMap { c -> (String, Float)? in let w = c.ages.isEmpty ? c.weight : c.ages[r.age] ?? 0
            guard w > 0, r.isLaw(c.isNatural ? "ruin.natural" : "ruin.other"), people >= c.people, v >= c.villages, max(r.land.width, r.land.depth) >= c.side, c.guest.isEmpty || kinds[c.guest, default: 0] < c.limit, NestKind.all[c.id] == nil || !kept.nests.values.contains(where: { $0.kind == c.id }) else { return nil }; return (c.id, w) }
        guard let last = bag.last else { return }; var x = r.dice.roll() * bag.reduce(0) { $0 + $1.1 }; call((bag.first { x -= $0.1; return x < 0 } ?? last).0, isNatural: true, r) }

    /// Open country, and for nests and visitors none of the villages' own.
    func spot(_ r: Realm, isWild: Bool) -> SIMD2<Float>? { for step in 0..<30 { let i = r.dice.below(r.land.tiles.count); if isPlaceable(i, r), !isWild || step > 20 || r.land.owner[i] == 0, let q = r.people.footing(near: r.land.middle(i)) { return SIMD2(q.x, q.y) } }; return nil }
    /// Lets one happen, wherever it likes if no place is given. `isNatural`: the gentler kind the years bring.
    @discardableResult public func call(_ id: String, at place: SIMD2<Float>? = nil, by who: BodyID? = nil, isNatural: Bool = false, _ r: Realm) -> Bool { guard let e = Lore.find(.disaster, id) else { return false }; var at = place
        switch id {
        case "gourd": if at == nil { at = r.structures.values.filter { $0.health > 0 && $0.kind == "mill" }.min { $0.id < $1.id }?.middle ?? r.land.tiles.indices.first { r.land[$0].cover == .field }.map(r.land.middle) }
            // The windmill has made a decision.
            if let p = at, let mill = r.structures.values.lazy.filter({ $0.health > 0 && $0.kind == "mill" && self.inside($0, p) <= 0 }).min(by: { $0.id < $1.id }) {
                r.batter(mill.id, 2); r.part(TownsDomain.self).clear(mill.id, r)
            }
        case "interns", "necromancer": if at == nil {
            let mines = r.structures.values.filter { $0.kind == "mine" && $0.health > 0 && $0.done >= 1 }.sorted { $0.id < $1.id }
            if let mine = r.dice.pick(mines) { at = mine.middle }
        }
        case "madthoughts": if at == nil { guard let v = r.dice.pick(villages(r)) else { return false }; at = v.middle }
        default: break }
        guard let p = at ?? spot(r, isWild: !["quake", "heatwave", "meteor", "whirl"].contains(id)) else { return false }
        switch id {
        case "quake": kept.troubles.append(Trouble(kind: id, at: p, radius: isNatural ? 7 : 10, left: 6, isGentle: isNatural, stroke: stroke, deed: r.deed, began: r.time))
        case "heatwave": kept.troubles.append(Trouble(kind: id, at: p, radius: isNatural ? 7 : 10, left: 20, isGentle: isNatural, stroke: stroke, deed: r.deed))
        case "meteor", "reader":
            let small = isNatural || id == "reader", delta = simd_min(SIMD2<Float>(repeating: 6), p - r.land.origin)
            drop(small ? "pebble" : "meteor", at: SIMD3(p - delta, floor(p, r) + 18), velocity: SIMD3(delta, -18), by: who, r)
        case "whirl": kept.whirls.append(Whirl(id: r.ref(), at: p, way: r.dice.roll() * 6.28, size: isNatural ? 1.6 : 2.6, left: isNatural ? 25 : 45, stroke: stroke, deed: r.deed))
        case "slumber", "gourd", "tangle": if settle(id, at: p, r) == nil { var done = false; for _ in 0..<12 where !done { done = settle(id, at: p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 12, r) != nil }; if !done { return false } }
        case "madthoughts": let near = everybody(p, 12, r).filter { r.has($0.id, tag: .person) && !r.has($0.id, "strongminded") && !r.has(status: "blessed", $0.id) }; for (k, b) in near.enumerated() where k % 5 == 0 && k < 60 { r.afflict(b.id, "mad", for: 60); flash(b.place + [0, 0, 1], 0.8, 0xD762CE, .glow, lasts: 1.8) }
        default: break }
        var guests: [BodyID] = []
        // Its entry says who comes along and what it does to the ground and to those who see it begin.
        for rule in e.rules { if rule.when == .by(.disaster) {
                let m = Moment(me: who ?? Self.nobody, other: nil, at: p, key: e.key)
                guard rule.ifs.allSatisfy({ r.holds($0, m) }) else { continue }
                r.note(e.key)
                for t in rule.thens { switch t {
                case let .spawn(kind):
                    let a = r.dice.roll() * 6.28, q = p + SIMD2(cos(a), sin(a)) * r.dice.roll() * 2.5
                    if let guest = r.create(kind, at: q) ?? r.create(kind, at: p) { guests.append(guest) }
                case .ground where bare(r): continue
                default: r.act(t, m)
                } } }
            else if rule.when == .to(.disaster) { for b in everybody(p, 8, r).prefix(40) { r.follow(rule, Moment(me: b.id, other: who, at: SIMD2(b.place.x, b.place.y), key: e.key)) } } }
        kept.drawn[id, default: 0] += 1; if kept.seen.last != id { kept.seen.append(id); if kept.seen.count > 12 { kept.seen.removeFirst() } }
        r.tell(Tiding(.disaster, by: who, at: p, word: id)); open(id, p, guests, r)
        // What you call down is told as your own deed.
        if r.deed != nil { return true }
        let event: String = switch id {
        case "quake": isNatural ? "A small earthquake rattled the ground" : "A great earthquake tore the ground open"
        case "heatwave": "A heatwave began"
        case "meteor" where !isNatural: "A great meteor fell"
        case "meteor", "reader": "A small meteor fell"
        case "whirl": isNatural ? "A small tornado touched down" : "A great tornado touched down"
        case "bandits": "Ash bandits arrived through the smog"
        case "slumber": "Slumber moss spread its sleeping spell"
        case "dragon": "A dragon arrived from afar"
        case "hexer": "A wild mage appeared"
        case "gourd": "A giant gourd took root"
        case "interns": "Interns emerged from underground"
        case "frost": "Frostlings brought a cold snap"
        case "madthoughts": "Madness broke out"
        case "necromancer": "A necromancer arrived with a skeleton escort"
        case "snowmen": "Snowmen came to life"
        case "saucers": "Flying saucers arrived to survey the land"
        case "embers": "Emberlings scorched the ground"
        case "tangle": "The Tangle took root and flesh beasts emerged"
        case "cinders": "The scorched ground stirred with fire magic"
        case "innerfire": "A burst of wild magic threatened to turn the angry into emberlings"
        case "coldchild": "Frost magic threatened to turn the frozen into frostlings"
        default: e.name
        }
        r.record("\(event)\(near(r, p)).", 0xE88A3A, at: p, in: .disasters); return true }

    /// Rites of the faithful end here.
    func rite(_ word: String, _ p: SIMD2<Float>, _ r: Realm) { switch word {
        case "stormfront": for k in 0..<10 { r.part(SkyDomain.self).send("thundercloud", at: p + SIMD2(Float(k % 5) * 5 - 10, Float(k / 5) * 6 - 3), r, seconds: 40) }
        case "embers": for k in 0..<4 { r.part(SkyDomain.self).send("embercloud", at: p + SIMD2(Float(k % 2) * 6 - 3, Float(k / 2) * 6 - 3), r, seconds: 30) }
        case "thunderstorm": for k in 0..<10 { let a = r.dice.roll() * 6.28, q = p + SIMD2(cos(a), sin(a)) * r.dice.roll() * 8; kept.troubles.append(Trouble(kind: k == 0 ? "greatbolt" : "bolt", at: k == 0 ? p : q, radius: 0, left: Float(k) * 0.4, isGentle: true)) }
        case "meteor": for _ in 0..<4 { call("meteor", at: p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 12, isNatural: true, r) }
        // It was prayed for, and at somebody: no gentle one will do.
        default: if Calamity.all.contains(where: { $0.id == word }) { call(word, at: p, r) } } }

    // MARK: What is still on, and how it ended
    /// The middle of something near here that is not over yet and would hurt whoever goes there.
    func danger(near p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? {
        for t in kept.troubles where simd_distance(t.at, p) < t.radius + 3 { return t.at }
        for w in kept.whirls where simd_distance(w.at, p) < w.size + 5 { return w.at }
        for f in kept.falling where f.what != "present" && f.what != "rocket" { let q = SIMD2(f.at.x, f.at.y) + SIMD2(f.velocity.x, f.velocity.y) * max(0, f.at.z) / max(6, -f.velocity.z); if simd_distance(q, p) < 7 { return q } }
        return nil }
    /// What somebody who is frightened runs from: that, or what has only just been there, or whoever came with it, or a clock that ticks.
    func fright(near p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? { if let q = danger(near: p, r) { return q }
        for w in kept.woes ?? [] { if w.isVisit { for g in w.guests { if r.isAlive(g), let q = r.place(g), simd_distance(q, p) < 10 { return q } } } else if r.time - w.began < 5, simd_distance(w.at, p) < w.radius + 3 { return w.at } }
        return r.land.under(p, Brush(radius: 4)).first { r.land[$0].cover == .clock }.map(r.land.middle) }

    private func open(_ id: String, _ p: SIMD2<Float>, _ guests: [BodyID], _ r: Realm) { guard NestKind.all[id] == nil, !(kept.woes ?? []).contains(where: { $0.what == id && simd_distance($0.at, p) < 14 && r.time - $0.began < 5 }) else { return }
        let radius: Float = id == "madthoughts" ? 12 : id == "whirl" ? 6 : id == "meteor" || id == "reader" ? 7 : 10
        kept.woes = (kept.woes ?? []) + [Woe(what: id, at: p, radius: radius, began: r.time, last: r.time, deed: r.deed, stroke: stroke, isVisit: !guests.isEmpty, guests: guests, there: everybody(p, radius, r).filter { r.has($0.id, tag: .person) && !guests.contains($0.id) }.map(\.id))] }
    private func isPart(_ w: Woe, _ p: SIMD2<Float>, by id: BodyID?, _ r: Realm) -> Bool { if let id, w.guests.contains(id) { return true }
        return w.isVisit ? w.guests.contains { r.place($0).map { simd_distance($0, p) < 6 } ?? false } : simd_distance(w.at, p) < w.radius + 3 }
    private func count(_ k: Int, _ p: SIMD2<Float>, _ r: Realm) { kept.woes![k].last = r.time; if kept.woes![k].place == nil { kept.woes![k].place = near(r, p) } }
    /// A death, a house and a blow: whose doing were they?
    func toll(_ t: Tiding, _ r: Realm) { guard kept.woes?.isEmpty == false, let who = t.who, let p = t.at ?? r.place(who) else { return }
        for k in kept.woes!.indices { if kept.woes![k].guests.contains(who) { if let o = t.other, r.has(o, tag: .person) { kept.woes![k].helpers[o, default: 0] += 5 } }
            else if t.cause != .age, r.has(who, tag: .person), isPart(kept.woes![k], p, by: t.other, r) { kept.woes![k].dead += 1; count(k, p, r) } } }
    func lose(_ t: Tiding, _ r: Realm) { guard kept.woes?.isEmpty == false, let p = t.at, Lore.find(.building, t.word) != nil else { return }
        for k in kept.woes!.indices where isPart(kept.woes![k], p, by: t.who, r) { kept.woes![k].lost += 1; count(k, p, r) } }
    func suffer(_ t: Tiding, _ r: Realm) { guard let who = t.who, let by = t.other else { return }
        if !kept.nests.isEmpty, let nest = r.souls[by]?.maker, nest != 0 { notice(who, nest, r) }
        guard kept.woes?.isEmpty == false else { return }
        for k in kept.woes!.indices where kept.woes![k].guests.contains(by) && r.has(who, tag: .person) { kept.woes![k].last = r.time; if !kept.woes![k].there.contains(who) { kept.woes![k].there.append(who) } } }

    /// Once a second: is it over, and who is doing something about it?
    func attend(_ r: Realm) { guard let all = kept.woes, !all.isEmpty else { return }; var left: [Woe] = []
        for var w in all { var isOn = r.time - w.began < 3 || kept.troubles.contains { $0.kind == w.what && simd_distance($0.at, w.at) < 1 }
            if w.isVisit { w.guests.removeAll { !r.isAlive($0) }; isOn = isOn || !w.guests.isEmpty && r.time - w.last < Realm.year }
            else { var isMoving = false
                if w.what == "whirl", let x = kept.whirls.min(by: { simd_distance($0.at, w.at) < simd_distance($1.at, w.at) }), simd_distance(x.at, w.at) < 12 { w.at = x.at; isOn = true; isMoving = true }
                if w.what == "madthoughts" { isOn = isOn || w.there.contains { r.isAlive($0) && r.has(status: "mad", $0) } }
                isOn = isOn || r.structures.values.contains { $0.fire > 0 && $0.health > 0 && simd_distance($0.middle, w.at) < w.radius + 4 }
                for b in everybody(w.at, w.radius + 3, r) where r.has(b.id, tag: .person) { if isMoving, !w.there.contains(b.id) { w.there.append(b.id) }
                    if let s = r.souls[b.id], ["towns.quench", "gifts.nurse", "gifts.douse"].contains(s.urge), s.statuses["burning"] == nil { w.helpers[b.id, default: 0] += 1 } } }
            if isOn { left.append(w) } else { close(w, r) } }
        kept.woes = left.isEmpty ? nil : left }
    private static let visitors: [String: (name: String, isMany: Bool)] = ["bandits": ("ash bandits", true), "dragon": ("dragon", false), "hexer": ("wild mage", false), "interns": ("interns", true), "frost": ("frostlings", true), "necromancer": ("necromancer and his colleagues", true), "snowmen": ("snowmen", true), "saucers": ("saucers", true), "embers": ("emberlings", true)]
    /// The last line of it, and what those who were there take with them.
    private func close(_ w: Woe, _ r: Realm) { let lived = w.there.filter(r.isAlive); guard !lived.isEmpty || w.dead > 0 || w.lost > 0 else { return }
        let place = w.place ?? near(r, w.at), visitor = Self.visitors[w.what]
        let name: String = switch w.what { case "quake": "earthquake"; case "whirl": "tornado"; case "meteor", "reader": "meteor"; case "madthoughts": "madness"; default: visitor?.name ?? w.what }
        let start = (w.deed == nil ? "The " : "Your ") + name + place, within = (w.deed == nil ? "the " : "your ") + name + place
        let over: String = switch w.what { case "whirl": "\(start) has blown itself out"; case "meteor", "reader": "The dust after \(within) has settled"; case "madthoughts": "\(start) has passed"
            default: !w.isVisit ? "\(start) is over" : w.guests.isEmpty ? "\(start) \(visitor?.isMany == true ? "are" : "is") no more" : "Nobody is afraid of \(within) any longer" }
        let dead = w.dead == 1 ? "one person died" : "\(w.dead) people died", lost = w.lost == 1 ? "one building fell" : "\(w.lost) buildings fell"
        let cost = w.dead == 0 ? w.lost == 0 ? "everybody lived" : "nobody died, but \(lost)" : w.lost == 0 ? dead : "\(dead) and \(lost)"
        let helper = w.helpers.filter { r.isAlive($0.key) }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        r.record("\(over): \(cost).\(helper.map { " \(r.say($0)) \(w.isVisit ? "fought hardest" : "helped most")." } ?? "")", w.dead + w.lost == 0 ? 0x9BD45A : 0xE88A3A, at: w.at, in: w.dead + w.lost == 0 ? .places : .disasters, of: helper.map { .being($0) })
        if let helper { r.souls[helper]?.renown += 5 }
        // What you did they remember as yours already.
        let what = start + (w.dead == 0 ? w.lost == 0 ? ", and we all lived." : ": \(lost)." : ": \(dead), and I did not.")
        for id in lived { if w.deed == nil { r.remember(id, what, about: helper == id ? nil : helper, at: w.at, weight: min(1, 0.5 + Double(w.dead + w.lost) * 0.1)) }
            if let helper { r.feel(id, for: helper, 0.15) }; if w.dead == 0 { r.cheer(id, 0.05, "It is over, and we are all still here.") } } }

    // MARK: What nobody draws
    func indexStructures(_ r: Realm) { ours = r.structures.values.filter { kept.nests[$0.id] != nil || Self.desires.contains($0.kind) || $0.kind == "meteorstone" || $0.kind == "backup" }.map(\.id).sorted() }
    func silent(_ r: Realm) { indexStructures(r)
        for ref in ours where (r.structures[ref]?.health ?? 1) <= 0 && !r.told.contains(where: { $0.event == .ruined && $0.subject == .structure(ref) }) { fell(ref, by: nil, r) }
        // Bitrot has no respect for foundations. Visit each footprint once, not once per rotten tile.
        if rotSeen, !bare(r) {
            rotSeen = false
            for ref in r.structures.keys.sorted() {
                guard let s = r.structures[ref], s.health > 0 else { continue }
                if let i = r.land.index(s.middle), r.land[i].cover == .bitrot { r.batter(ref, 0.18) }
                else if s.high.x - s.low.x > 1, under(s, r).contains(where: { r.land[$0].cover == .bitrot }) { r.batter(ref, 0.03) }
            }
        }
        guard r.isLaw("ruin.other") else { return }
        if r.age == .deepFreeze || r.age == .yellowSign { for id in r.rota[Int(r.steps / 30 % 30)] { if r.isAlive(id), let s = r.souls[id], !s.isGrown, r.has(id, tag: .person), let p = r.place(id), let i = r.land.index(p), r.land[i].frost > 120, r.dice.roll() < 0.2, let e = Lore.find(.disaster, "coldchild") { for rule in e.rules where rule.when == .to(.frozen) { r.follow(rule, Moment(me: id, other: nil, at: p, key: e.key)) } } } }
        if r.isLaw("ruin.rats"), Int(r.time) % 5 == 0, r.years - kept.ratKing > 6 { let rats = r.rota.joined().filter { r.isAlive($0) && r.souls[$0]?.species == "rat" }; if rats.count >= 14 { for _ in 0..<4 { if let one = r.dice.pick(rats), crown(one, r) { break } } } } }
    @discardableResult func crown(_ one: BodyID, _ r: Realm) -> Bool { guard r.isAlive(one), let p = r.place(one), everybody(p, 5, r).filter({ r.souls[$0.id]?.species == "rat" }).count >= 8, let e = Lore.find(.disaster, "ratking") else { return false }
        kept.ratKing = r.years; r.gain(one, "giantblood"); r.afflict(one, "crowned", for: 0); r.souls[one]?.name = "His Majesty, Several Rats"; for rule in e.rules { for b in everybody(p, 7, r) where b.id != one { r.follow(rule, Moment(me: b.id, other: one, at: p, key: e.key)) } }
        kept.drawn["ratking", default: 0] += 1; r.tell(Tiding(.disaster, one, at: p, word: "ratking")); r.record("\(e.name)\(near(r, p)). \(e.line)", 0xE88A3A, at: p, in: .disasters, of: .being(one)); return true }
    func patch(_ i: Int, _ r: Realm) -> Int { i / r.land.width / 8 * (r.land.width / 8 + 1) + i % r.land.width / 8 }
    /// Burnt ground under a long noon stands up, once it has lain cold for a year. Out in the open: in a village somebody has swept it up.
    /// It takes all the black around it along, so one fire stands up once, and the trail it leaves is not the next one yet.
    func ember(_ i: Int, _ r: Realm) { guard let last = kept.burnt?[patch(i, r)], r.years - last >= 1, r.souls.reduce(0, { $0 + (r.isAlive($1.key) && $1.value.species == "fireElemental" ? 1 : 0) }) < 3, let e = Lore.find(.disaster, "cinders") else { return }
        for k in r.land.under(r.land.middle(i), Brush(radius: 8)) { kept.burnt?[patch(k, r)] = nil; if r.land[k].char > 20 { r.land.edit(k) { $0.char = 20 } } }
        for rule in e.rules { r.follow(rule, Moment(me: Self.nobody, other: nil, at: r.land.middle(i), key: e.key)) } }
    /// An angry fighter who kills in the overclocked age may not come back from it.
    func rage(_ t: Tiding, _ r: Realm) { guard r.age == .overclock, r.isLaw("ruin.other"), let k = t.other, r.has(status: "angry", k), r.has(k, tag: .person), r.souls[k]?.isFavourite == false, !r.has(status: "blessed", k), r.souls[k]?[.army] != 0 || ["soldier", "guard", "captain"].contains(r.souls[k]?.job ?? ""), let e = Lore.find(.disaster, "innerfire") else { return }
        for rule in e.rules { r.follow(rule, Moment(me: k, other: t.who, at: t.at, key: e.key)) } }

    // MARK: Quakes and heat
    func shake(_ r: Realm) { guard !kept.troubles.isEmpty else { return }; let dt: Float = 1 / 30
        for k in kept.troubles.indices { kept.troubles[k].left -= dt; let t = kept.troubles[k]; r.inYourName(t.deed) { shake(t, r) } }
        kept.troubles.removeAll { $0.left <= 0 } }
    private func shake(_ t: Trouble, _ r: Realm) {
            switch t.kind {
            case "bolt", "greatbolt": if t.left <= 0 { bolt(t.at, isGreat: t.kind == "greatbolt", r) }
            case "quake": for _ in 0..<Int(t.radius) { let a = r.dice.roll() * 6.28, q = t.at + SIMD2(cos(a), sin(a)) * t.radius * r.dice.roll().squareRoot(); guard let i = r.land.index(q), !bare(r) else { continue }; let up: Int8 = Dice.hash(UInt64(i / 7), UInt64(t.at.x.bitPattern) ^ (t.began ?? 0).bitPattern) % 2 == 0 ? 1 : -1, roll = r.dice.roll()
                    r.land.edit(i) { if roll < 0.2 { $0.growth = .none; $0.stage = 0; $0.isTouched = true }; if $0.cover == .road, roll < 0.1 { $0.cover = .none; $0.depth = 0 }; if !t.isGentle, roll < 0.12, !$0.isBuilt, !$0.cover.isWall { $0.rise = max(-3, min(12, $0.rise + up)); $0.isTouched = true } }; if roll < 0.02, r.land[i].cover.isCharge { light(i, after: 0, r) } }
                if r.frames % 15 == 0 { for b in everybody(t.at, t.radius, r) { r.afflict(b.id, "confused", for: 5); r.afflict(b.id, "afraid", for: 3); r.souls[b.id]?[.safety] -= 0.1; if !t.isGentle, r.dice.roll() < 0.15 { r.harm(b.id, 8, .crush, push: SIMD3(0, 0, 2)) } }
                    for s in r.structures.values.sorted(by: { $0.id < $1.id }) where inside(s, t.at) < t.radius { r.batter(s.id, t.isGentle ? 0.004 : 0.03) } }
            default: if r.frames % 30 == 0, !bare(r) { let all = r.land.under(t.at, Brush(radius: Int(t.radius))); for i in all { r.land.edit(i) { if $0.heat < 70 { $0.heat = min(70, $0.heat + 9) }; $0.water -= min($0.water, 6) } }
                    for _ in 0..<2 { if let i = r.dice.pick(all), r.land[i].growth != .none, r.land[i].water < 20, r.land[i].frost < 20 { r.land.edit(i) { $0.fire = max($0.fire, 110) } } } } } }

    // MARK: The whirl
    /// Fields rule it: magic calms it, taint feeds it, the open sea swells it, hills wear it down.
    func blow(_ r: Realm) { guard !kept.whirls.isEmpty else { return }; let dt: Float = 1 / 30
        for k in kept.whirls.indices { var w = kept.whirls[k]; w.left -= dt; w.way += (r.dice.roll() - 0.5) * 0.35; var pace: Float = 1.6
            if let i = r.land.index(w.at) { let t = r.land[i]; if t.magic > 60 { w.size *= 0.992 }; if t.taint > 60 { w.size *= 1.004 }; if t.soil.isSea { w.size *= 1.002 }; if t.soil == .mountain || t.soil == .summit { w.size *= 0.99 }; if t.frost > 80 { pace = 0.8 } }
            w.size = min(6, w.size); let to = w.at + SIMD2(cos(w.way), sin(w.way)) * pace * dt; if r.land.index(to) == nil { w.way += .pi } else { w.at = to }
            // Whoever sees it coming does not wait for it.
            if (r.frames + UInt64(w.id)) % 30 == 0 { for b in everybody(w.at, w.size + 5, r) { r.afflict(b.id, "afraid", for: 3) } }
            if (r.frames + UInt64(w.id)) % 6 == 0 { r.inYourName(w.deed) { suck(&w, r) } }; kept.whirls[k] = w }
        for w in kept.whirls where w.left <= 0 || w.size < 0.6 { // What went up comes down.
            let tiles = r.land.under(w.at, Brush(radius: Int(w.size) + 1)).filter { !r.land[$0].isBuilt }; if !tiles.isEmpty, w.water > 0 { let each = min(200, w.water / Float(tiles.count)); for i in tiles { r.land.edit(i) { $0.water = UInt8(min(255, Float($0.water) + each)) } } } }
        kept.whirls.removeAll { $0.left <= 0 || $0.size < 0.6 } }
    private func suck(_ w: inout Whirl, _ r: Realm) { r.note("disaster.whirl")
        if !bare(r) { for i in r.land.under(w.at, Brush(radius: max(0, Int((w.size * 0.6).rounded())))) { let t = r.land[i]; if t.isBuilt { continue }; var up: UInt8 = 0
            r.land.edit(i) { if $0.growth != .none, $0.growth.rawValue <= Growth.wheat.rawValue { $0.growth = .none; $0.stage = 0; $0.isTouched = true }; if !$0.soil.isSea { up = min($0.water, 40); $0.water -= up }; if $0.cover == .solder { w.solder += Int($0.depth); $0.cover = .none; $0.depth = 0 }; $0.char -= min($0.char, 20) }
            w.water = min(6000, w.water + Float(up))
            // Fire and molten metal fly on and come down elsewhere.
            if w.solder > 0 || t.fire > 60, r.dice.roll() < 0.4 { let a = r.dice.roll() * 6.28, far = w.at + SIMD2(cos(a), sin(a)) * w.size * (1.5 + 2 * r.dice.roll()); if let n = r.land.index(far), isPlaceable(n, r), !r.land[n].cover.isCharge { if w.solder > 0 { w.solder -= 1; r.part(LandDomain.self).pour(.solder, n, 1, r) } else { r.part(LandDomain.self).ignite(n, r) } } } } }
        for b in everybody(w.at, w.size + 1, r, living: false) { let d = SIMD2(b.place.x, b.place.y) - w.at, l = max(0.2, simd_length(d)), turn = SIMD2(-d.y, d.x) / l, pull = (w.size + 1 - l) / (w.size + 1), heavy = b.isDead ? 1 : max(0.5, r.stats(b.id)[.mass]); r.people.launch(b.id, SIMD3(turn * 4 * pull - d / l * pull, 3 * pull) * min(2, w.size / 2) / heavy)
            if !b.isDead { r.harm(b.id, 2.5 * w.size * pull, .crush); r.souls[b.id]?[.safety] -= 0.1 } }
        for s in r.structures.values.sorted(by: { $0.id < $1.id }) where inside(s, w.at) < w.size * 0.6 { r.batter(s.id, 0.008 * w.size) } }
    /// Lightning makes two of it, and two of a small one are nothing.
    func split(_ id: Ref, _ r: Realm) { guard let k = kept.whirls.firstIndex(where: { $0.id == id }) else { return }; let w = kept.whirls.remove(at: k); guard w.size >= 1.4 else { return }
        for s: Float in [-1, 1] { var x = w; x.id = r.ref(); x.size = w.size * 0.6; x.way += s * 1.2; x.at += SIMD2(cos(x.way), sin(x.way)); x.water /= 2; x.solder /= 2; if r.land.index(x.at) != nil { kept.whirls.append(x) } } }

    // MARK: The sleigh
    func fly(_ r: Realm) { guard !kept.sleighs.isEmpty else { return }; for k in kept.sleighs.indices.reversed() { kept.sleighs[k].at.x += kept.sleighs[k].way * 5 / 30; let s = kept.sleighs[k]
        guard r.land.index(s.at) != nil else { if s.picture != 0 { r.news.scene.append(.remove(s.picture)) }; kept.sleighs.remove(at: k); continue }
        show(&kept.sleighs[k].picture, "ruin.sleigh", SIMD3(s.at, floor(s.at, r) + 9), yaw: s.way > 0 ? 0 : 8, r); if r.time >= s.next { kept.sleighs[k].next = r.time + Realm.duration(0.5 + Double(r.dice.roll())); r.inYourName(s.deed) { drop("present", at: SIMD3(s.at, floor(s.at, r) + 8.5), velocity: SIMD3(s.way * 2, 0, 0), r) } } } }
    func crash(_ k: Int, _ r: Realm) { let s = kept.sleighs.remove(at: k); if s.picture != 0 { r.news.scene.append(.remove(s.picture)) }; r.inYourName(s.deed) { detonate("parcel", at: s.at, r) }; r.create("giftbot", at: s.at); r.record("The sleigh crashed\(near(r, s.at)) and a parcel exploded.", 0xE88A3A, at: s.at, in: .disasters) }
}
