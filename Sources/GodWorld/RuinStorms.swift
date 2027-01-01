import Foundation
import simd
import VoxelEngine
import WorldSim

// What the years bring: the schedule of disasters, storms and quakes, and the visitors who come with them. Plus the toys that travel.

/// `size`: 0.6 ... 6. It carries what it picked up.
struct Whirl: Codable { var id: Ref, at: SIMD2<Float>, way: Float, size: Float, left: Float, water: Float = 0, solder = 0, stroke = 0 }
/// Something that works on an area for a while: "quake", "heatwave". `isGentle`: strips and frightens, moves no ground.
struct Trouble: Codable { var kind: String, at: SIMD2<Float>, radius, left: Float, isGentle: Bool, stroke = 0 }
struct Sleigh: Codable { var at: SIMD2<Float>, way: Float, next: Double, picture: InstanceID = 0, stroke = 0 }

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
            guard w > 0, r.isLaw(c.isNatural ? "ruin.natural" : "ruin.other"), people >= c.people, v >= c.villages, max(r.land.width, r.land.depth) >= c.side, c.guest.isEmpty || kinds[c.guest, default: 0] < c.limit, NestKind.all[c.id] == nil || kept.nests.count < 2 && !kept.nests.values.contains(where: { $0.kind == c.id }) else { return nil }; return (c.id, w) }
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
        case "quake": kept.troubles.append(Trouble(kind: id, at: p, radius: isNatural ? 7 : 10, left: 6, isGentle: isNatural, stroke: stroke))
        case "heatwave": kept.troubles.append(Trouble(kind: id, at: p, radius: isNatural ? 7 : 10, left: 20, isGentle: isNatural, stroke: stroke))
        case "meteor", "reader":
            let small = isNatural || id == "reader", delta = simd_min(SIMD2<Float>(repeating: 6), p - r.land.origin)
            drop(small ? "pebble" : "meteor", at: SIMD3(p - delta, floor(p, r) + 18), velocity: SIMD3(delta, -18), by: who, r)
        case "whirl": kept.whirls.append(Whirl(id: r.ref(), at: p, way: r.dice.roll() * 6.28, size: isNatural ? 1.6 : 2.6, left: isNatural ? 25 : 45, stroke: stroke))
        case "slumber", "gourd", "tangle": if settle(id, at: p, r) == nil { var done = false; for _ in 0..<12 where !done { done = settle(id, at: p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 12, r) != nil }; if !done { return false } }
        case "madthoughts": let near = everybody(p, 12, r).filter { r.has($0.id, tag: .person) && !r.has($0.id, "strongminded") && !r.has(status: "blessed", $0.id) }; for (k, b) in near.enumerated() where k % 5 == 0 && k < 60 { r.afflict(b.id, "mad", for: 60); flash(b.place + [0, 0, 1], 0.8, 0xD762CE, .glow, lasts: 1.8) }
        default: break }
        // Its entry says who comes along and what it does to the ground and to those who see it begin.
        for rule in e.rules { if rule.when == .by(.disaster) {
                let m = Moment(me: who ?? Self.nobody, other: nil, at: p, key: e.key)
                guard rule.ifs.allSatisfy({ r.holds($0, m) }) else { continue }
                r.note(e.key)
                for t in rule.thens { switch t {
                case let .spawn(kind):
                    let a = r.dice.roll() * 6.28, q = p + SIMD2(cos(a), sin(a)) * r.dice.roll() * 2.5
                    if r.create(kind, at: q) == nil { r.create(kind, at: p) }
                case .ground where bare(r): continue
                default: r.act(t, m)
                } } }
            else if rule.when == .to(.disaster) { for b in everybody(p, 8, r).prefix(40) { r.follow(rule, Moment(me: b.id, other: who, at: SIMD2(b.place.x, b.place.y), key: e.key)) } } }
        kept.drawn[id, default: 0] += 1; if kept.seen.last != id { kept.seen.append(id); if kept.seen.count > 12 { kept.seen.removeFirst() } }
        r.tell(Tiding(.disaster, by: who, at: p, word: id))
        let event: String = switch id {
        case "quake": "An earthquake shook the ground"
        case "heatwave": "A heatwave began"
        case "meteor", "reader": "A meteor fell"
        case "whirl": "A tornado touched down"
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
        default: if Calamity.all.contains(where: { $0.id == word }) { call(word, at: p, isNatural: true, r) } } }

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
        if r.age == .deepFreeze || r.age == .yellowSign { for id in r.rota[Int(r.frames / 30 % 30)] { if r.isAlive(id), let s = r.souls[id], !s.isGrown, r.has(id, tag: .person), let p = r.place(id), let i = r.land.index(p), r.land[i].frost > 120, r.dice.roll() < 0.2, let e = Lore.find(.disaster, "coldchild") { for rule in e.rules where rule.when == .to(.frozen) { r.follow(rule, Moment(me: id, other: nil, at: p, key: e.key)) } } } }
        if r.isLaw("ruin.rats"), Int(r.time) % 5 == 0, r.years - kept.ratKing > 6 { let rats = r.rota.joined().filter { r.isAlive($0) && r.souls[$0]?.species == "rat" }; if rats.count >= 14 { for _ in 0..<4 { if let one = r.dice.pick(rats), crown(one, r) { break } } } } }
    @discardableResult func crown(_ one: BodyID, _ r: Realm) -> Bool { guard r.isAlive(one), let p = r.place(one), everybody(p, 5, r).filter({ r.souls[$0.id]?.species == "rat" }).count >= 8, let e = Lore.find(.disaster, "ratking") else { return false }
        kept.ratKing = r.years; r.gain(one, "giantblood"); r.afflict(one, "crowned", for: 0); r.souls[one]?.name = "His Majesty, Several Rats"; for rule in e.rules { for b in everybody(p, 7, r) where b.id != one { r.follow(rule, Moment(me: b.id, other: one, at: p, key: e.key)) } }
        kept.drawn["ratking", default: 0] += 1; r.tell(Tiding(.disaster, one, at: p, word: "ratking")); r.record("\(e.name)\(near(r, p)). \(e.line)", 0xE88A3A, at: p, in: .disasters, of: .being(one)); return true }
    /// Burnt ground under a long noon stands up.
    func ember(_ i: Int, _ r: Realm) { guard r.souls.reduce(0, { $0 + (r.isAlive($1.key) && $1.value.species == "fireElemental" ? 1 : 0) }) < 3, let e = Lore.find(.disaster, "cinders") else { return }; r.land.edit(i) { $0.char = 20 }; for rule in e.rules { r.follow(rule, Moment(me: Self.nobody, other: nil, at: r.land.middle(i), key: e.key)) } }
    /// An angry fighter who kills in the overclocked age may not come back from it.
    func rage(_ t: Tiding, _ r: Realm) { guard r.age == .overclock, r.isLaw("ruin.other"), let k = t.other, r.has(status: "angry", k), r.has(k, tag: .person), r.souls[k]?.isFavourite == false, !r.has(status: "blessed", k), r.souls[k]?[.army] != 0 || ["soldier", "guard", "captain"].contains(r.souls[k]?.job ?? ""), let e = Lore.find(.disaster, "innerfire") else { return }
        for rule in e.rules { r.follow(rule, Moment(me: k, other: t.who, at: t.at, key: e.key)) } }

    // MARK: Quakes and heat
    func shake(_ r: Realm) { guard !kept.troubles.isEmpty else { return }; let dt: Float = 1 / 30
        for k in kept.troubles.indices { kept.troubles[k].left -= dt; let t = kept.troubles[k]
            switch t.kind {
            case "bolt", "greatbolt": if t.left <= 0 { bolt(t.at, isGreat: t.kind == "greatbolt", r) }
            case "quake": for _ in 0..<Int(t.radius) { let a = r.dice.roll() * 6.28, q = t.at + SIMD2(cos(a), sin(a)) * t.radius * r.dice.roll().squareRoot(); guard let i = r.land.index(q), !bare(r) else { continue }; let up: Int8 = Dice.hash(UInt64(i / 7), UInt64(t.at.x.bitPattern)) % 2 == 0 ? 1 : -1, roll = r.dice.roll()
                    r.land.edit(i) { if roll < 0.2 { $0.growth = .none; $0.stage = 0; $0.isTouched = true }; if $0.cover == .road, roll < 0.1 { $0.cover = .none; $0.depth = 0 }; if !t.isGentle, roll < 0.12, !$0.isBuilt, !$0.cover.isWall { $0.rise = max(-3, min(12, $0.rise + up)); $0.isTouched = true } }; if roll < 0.02, r.land[i].cover.isCharge { light(i, after: 0, r) } }
                if r.frames % 15 == 0 { for b in everybody(t.at, t.radius, r) { r.afflict(b.id, "confused", for: 5); r.souls[b.id]?[.safety] -= 0.1; if !t.isGentle, r.dice.roll() < 0.15 { r.harm(b.id, 8, .crush, push: SIMD3(0, 0, 2)) } }
                    for s in r.structures.values.sorted(by: { $0.id < $1.id }) where inside(s, t.at) < t.radius { r.batter(s.id, t.isGentle ? 0.004 : 0.03) } }
            default: if r.frames % 30 == 0, !bare(r) { let all = r.land.under(t.at, Brush(radius: Int(t.radius))); for i in all { r.land.edit(i) { if $0.heat < 70 { $0.heat = min(70, $0.heat + 9) }; $0.water -= min($0.water, 6) } }
                    for _ in 0..<2 { if let i = r.dice.pick(all), r.land[i].growth != .none, r.land[i].water < 20, r.land[i].frost < 20 { r.land.edit(i) { $0.fire = max($0.fire, 110) } } } } } }
        kept.troubles.removeAll { $0.left <= 0 } }

    // MARK: The whirl
    /// Fields rule it: magic calms it, taint feeds it, the open sea swells it, hills wear it down.
    func blow(_ r: Realm) { guard !kept.whirls.isEmpty else { return }; let dt: Float = 1 / 30
        for k in kept.whirls.indices { var w = kept.whirls[k]; w.left -= dt; w.way += (r.dice.roll() - 0.5) * 0.35; var pace: Float = 1.6
            if let i = r.land.index(w.at) { let t = r.land[i]; if t.magic > 60 { w.size *= 0.992 }; if t.taint > 60 { w.size *= 1.004 }; if t.soil.isSea { w.size *= 1.002 }; if t.soil == .mountain || t.soil == .summit { w.size *= 0.99 }; if t.frost > 80 { pace = 0.8 } }
            w.size = min(6, w.size); let to = w.at + SIMD2(cos(w.way), sin(w.way)) * pace * dt; if r.land.index(to) == nil { w.way += .pi } else { w.at = to }
            if (r.frames + UInt64(w.id)) % 6 == 0 { suck(&w, r) }; kept.whirls[k] = w }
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
        show(&kept.sleighs[k].picture, "ruin.sleigh", SIMD3(s.at, floor(s.at, r) + 9), yaw: s.way > 0 ? 0 : 8, r); if r.time >= s.next { kept.sleighs[k].next = r.time + Realm.duration(0.5 + Double(r.dice.roll())); drop("present", at: SIMD3(s.at, floor(s.at, r) + 8.5), velocity: SIMD3(s.way * 2, 0, 0), r) } } }
    func crash(_ k: Int, _ r: Realm) { let s = kept.sleighs.remove(at: k); if s.picture != 0 { r.news.scene.append(.remove(s.picture)) }; detonate("parcel", at: s.at, r); r.create("giftbot", at: s.at); r.record("The sleigh crashed\(near(r, s.at)) and a parcel exploded.", 0xE88A3A, at: s.at, in: .disasters) }
}
