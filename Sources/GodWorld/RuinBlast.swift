import Foundation
import simd
import VoxelEngine
import WorldSim

// Blasts, what falls from the sky and what lies in wait. Whoever wants a blast tells `Tiding(.blast)`; here it happens, one step later.

/// What a blast is like. Its marks on the ground and on whoever is hit are the rules of its entry.
struct Bomb: Sendable { var id: String, radius, harm: Float, dig: Int, push: Float
    /// 1...5: sixty points each against a wall's own at the middle of it, how deep it can dig below the plain, and what it does to houses.
    var strength: Int, force: Set<Tiding.Force> = [.harm, .ground], shape = Brush.Shape.round
    /// Armour is no help.
    var isBare = false
    static let all: [String: Bomb] = Dictionary(uniqueKeysWithValues: [
        Bomb(id: "popper", radius: 2, harm: 70, dig: 1, push: 2, strength: 1), Bomb(id: "thumper", radius: 4, harm: 220, dig: 2, push: 4, strength: 2), Bomb(id: "hermit", radius: 2.5, harm: 110, dig: 1, push: 3, strength: 2), Bomb(id: "shell", radius: 1.5, harm: 60, dig: 1, push: 2, strength: 1),
        Bomb(id: "shower", radius: 6, harm: 0, dig: 0, push: 0, strength: 1, force: [.fire]), Bomb(id: "eraser", radius: 4, harm: 0, dig: 6, push: 0, strength: 4, force: [.erase], shape: .square),
        Bomb(id: "button", radius: 11, harm: 700, dig: 4, push: 6, strength: 4, force: [.harm, .ground, .fire, .waste]), Bomb(id: "bigbutton", radius: 20, harm: 1500, dig: 8, push: 8, strength: 5, force: [.harm, .ground, .fire, .waste]),
        Bomb(id: "parcel", radius: 3, harm: 160, dig: 2, push: 3, strength: 2), Bomb(id: "clock", radius: 3, harm: 160, dig: 2, push: 3, strength: 2), Bomb(id: "squeaker", radius: 1.6, harm: 140, dig: 1, push: 3, strength: 1), Bomb(id: "bath", radius: 4, harm: 35, dig: 1, push: 5, strength: 1),
        Bomb(id: "marble", radius: 1.5, harm: 600, dig: 1, push: 3, strength: 3, isBare: true), Bomb(id: "meteor", radius: 5, harm: 260, dig: 3, push: 4, strength: 3, force: [.harm, .ground, .fire]), Bomb(id: "pebble", radius: 3, harm: 130, dig: 2, push: 3, strength: 2, force: [.harm, .ground, .fire])].map { ($0.id, $0) }) }
/// Something on its way down.
struct Faller: Codable { var what: String, at, velocity: SIMD3<Float>, by: BodyID?, bounces = 0, generation = 0, picture: InstanceID = 0, stroke = 0, deed: Int? = nil }
extension Faller {
    mutating func advance() -> SIMD2<Float> {
        let dt: Float = 1 / 30
        velocity.z -= what == "rocket" ? -4 * dt : what == "meteor" || what == "pebble" ? 0 : 9 * dt
        at += velocity * dt
        return SIMD2(at.x, at.y)
    }
    mutating func bounce() -> Bool {
        guard what == "marble", bounces < 3 else { return false }
        bounces += 1; velocity.z = 5 - Float(bounces); velocity *= SIMD3(0.8, 0.8, 1)
        return true
    }
}
/// A charge that goes off at that second.
struct Due: Codable { var tile: Int, at: Double }

extension RuinDomain {
    static let deepest: [Int8] = [0, 0, -1, -2, -3, -3]
    static func charge(_ c: Cover) -> String { switch c { case .parcel: "parcel"; case .clock: "clock"; case .squeaker: "squeaker"; case .bath: "bath"; default: "" } }

    /// The way to set one off: everything others may want to know of it goes along.
    func detonate(_ what: String, at p: SIMD2<Float>, by id: BodyID? = nil, _ r: Realm) { guard let b = Bomb.all[what] else { return }; var t = Tiding(.blast, by: id, at: p, amount: b.harm, radius: b.radius, word: what, cause: b.isBare ? .hand : .blast); t.force = b.force; r.tell(t) }
    func bomb(_ t: Tiding) -> Bomb { if t.word == "bang" { return Bomb(id: "", radius: 2, harm: 0, dig: 0, push: 2, strength: 1, force: [.harm]) }; if var b = Bomb.all[t.word] { if t.radius > 0 { b.radius = t.radius }; if t.amount > 0 { b.harm = t.amount }; return b }
        let radius = t.radius > 0 ? min(24, t.radius) : 2, harm = t.amount > 0 ? t.amount : 60; return Bomb(id: "", radius: radius, harm: harm, dig: t.force.contains(.ground) ? max(1, Int(radius / 2)) : 0, push: 1.5 + radius * 0.4, strength: min(5, 1 + Int(harm / 150)), force: t.force) }

    func explode(_ told: Tiding, _ r: Realm) { guard let p = told.at else { return }; var t = told
        // Whoever stepped on something set off what lies there.
        if t.word.isEmpty, t.radius == 0, let i = r.land.index(p), case let c = Self.charge(r.land[i].cover), !c.isEmpty { t.word = c; r.land.edit(i) { $0.cover = .none; $0.depth = 0 }; let known = t, deed = kept.laid?.removeValue(forKey: i)
            return r.inYourName(deed ?? t.deed) { explode(known, r) } }
        let b = bomb(t), e = Lore.find(.power, b.id) ?? Lore.find(.cover, b.id), tiles = r.land.under(p, Brush(radius: Int(b.radius.rounded(.up)), shape: b.shape)), z = floor(p, r); var walls = Set<Int>()
        func share(_ q: SIMD2<Float>) -> Float { b.shape == .square ? 1 : max(0, 1 - simd_distance(p, q) / (b.radius + 0.5)) }
        // Strong walls stand, and what is behind them is spared most of it.
        let points = Float(b.strength) * 60
        for i in tiles where r.land[i].cover.isWall && (r.land[i].cover == .wallLight || Float(r.land[i].depth) > points * share(r.land.middle(i))) { walls.insert(i) }
        let e0 = b.force.contains(.erase)
        if !b.force.isDisjoint(with: [.harm, .fire, .erase]) || b.push > 0 { let victims = everybody(p, b.shape == .square ? (b.radius + 0.5) * 1.415 : b.radius + 0.5, r, living: false)
            for x in victims { let q = SIMD2(x.place.x, x.place.y), d = q - p, far = simd_length(SIMD3(d, x.place.z - z)); if b.shape == .square, max(abs(d.x), abs(d.y)) > b.radius + 0.5 { continue }
                if e0 { r.erase(x.id); r.counts["erased", default: 0] += 1; continue }
                if !x.isDead, r.has(status: "shielded", x.id) { continue }
                var f = max(0, 1 - far / (b.radius + 0.5)); guard f > 0 else { continue }; if !walls.isEmpty, isBehind(walls, from: p, to: q, r) { f *= 0.25 }
                let way = far > 0.05 ? SIMD3(d / max(0.05, simd_length(d)), 0.7) : SIMD3(0, 0, 1), push = way * b.push * (0.4 + 0.6 * f) / max(0.5, x.isDead ? 1 : r.stats(x.id)[.mass])
                // Blood like that does no harm to anybody who has it, of this house or another, or the first death would take every such family along. They are thrown over and have a fright.
                var isOwn = false; if !x.isDead, case .group(let clan)? = t.subject, let own = r.souls[x.id]?[.clan] { isOwn = own == clan || r.part(StatesDomain.self).spill(own, r) != nil }
                if isOwn { r.afflict(x.id, "afraid", for: 5) }
                if !x.isDead, !isOwn, b.harm > 0, b.force.contains(.harm) {
                    r.harm(x.id, b.harm * f, b.isBare ? .hand : .blast, by: t.other ?? t.who.flatMap { $0 == x.id ? nil : $0 }, push: push)
                    if b.id == "parcel", let by = t.other, case .being(let target)? = t.subject, target != x.id,
                       let now = r.people.being(x.id), now.health < x.health {
                        r.sawThrow(now, by: by)
                    }
                } else if b.push > 0 { r.people.launch(x.id, push) }
                guard r.isAlive(x.id) else { continue }; if b.force.contains(.fire), f > 0.15 { r.afflict(x.id, "burning", for: Double(4 + 8 * f)) }
                if t.who != x.id, let rules = r.build(x.id)?.on[.blast] { for (key, rule) in rules where rule.when == .to(.blast) { r.follow(rule, Moment(me: x.id, other: t.other, at: q, key: key)) } }
                if let e { for rule in e.rules where rule.when == .to(.blast) { r.follow(rule, Moment(me: x.id, other: t.other, at: q, key: e.key)) } } } }
        // Houses and boats are the towns' own: they hear of it themselves.
        for s in r.structures.values.sorted(by: { $0.id < $1.id }) where Lore.find(.building, s.kind) == nil { let offset = p - simd_clamp(p, s.low, s.high), d = simd_length(offset); guard b.shape == .square ? max(abs(offset.x), abs(offset.y)) <= b.radius + 0.5 : d < b.radius else { continue }; let f = max(0, 1 - d / (b.radius + 0.5)), tough: Float = kept.nests[s.id] == nil ? 1 : 3
            if b.force.contains(.fire) { r.structures[s.id]!.fire = min(1, s.fire + f * 0.6) }; r.batter(s.id, e0 ? 2 : b.harm / 800 * Float(b.strength) * f / tough, by: t.other) }
        for c in r.clouds.values.sorted(by: { $0.id < $1.id }) { let d = SIMD2(c.at.x, c.at.y) - p, l = simd_length(d); if l > 0.1, l < b.radius * 2 { r.clouds[c.id]!.drift += d / l * b.push * 0.1 } }
        if b.strength >= 3 { kept.whirls.removeAll { simd_distance($0.at, p) < b.radius } }
        // Everything nearby that can go off does, the nearest first.
        for i in tiles where r.land[i].cover.isCharge { kept.due.append(Due(tile: i, at: r.time + Realm.duration(0.05 + Double(simd_distance(r.land.middle(i), p)) * 0.05))) }
        if !bare(r) { ground(b, e, p, tiles, share, r) } else if let e { r.note(e.key) }
        let tint: UInt32 = b.id == "bath" ? 0x5FC9D6 : e0 ? 0xF4F1E6 : 0; flash(SIMD3(p, z + 0.3), b.radius, tint, b.id == "bath" ? .spray : e0 ? .glow : .fire); flash(SIMD3(p, z), b.radius * 1.3, 0, .dust, lasts: 1.8); if b.force.contains(.waste) { flash(SIMD3(p, z + b.radius * 0.6), b.radius, 0xE88A3A, .smoke, lasts: 5) }
        // The city's own houses stand on ground of theirs: they catch fire.
        if b.strength >= 2, b.harm > 0 || b.force.contains(.fire), let i = tiles.first(where: { r.land[$0].isBuilt }) { r.news.cues.append(.fire(at: SIMD3(r.land.middle(i), z))) }
    }

    private func ground(_ b: Bomb, _ e: Entry?, _ p: SIMD2<Float>, _ tiles: [Int], _ share: (SIMD2<Float>) -> Float, _ r: Realm) {
        for i in tiles { let f = share(r.land.middle(i)), t = r.land[i]; guard f > 0 else { continue }; if t.cover == .wallLight { continue }; if t.cover.isWall, Float(t.depth) > Float(b.strength) * 60 * f { if !b.force.isDisjoint(with: [.harm, .ground]) { r.land.edit(i) { $0.depth -= UInt8(Float(b.strength) * 60 * f) } }; continue }
            let isGone = b.force.contains(.erase), dug = b.force.contains(.ground) || isGone ? Int((Float(b.dig) * f).rounded()) : 0
            r.land.edit(i) { if t.cover.isWall { $0.cover = .none; $0.depth = 0 }; if isGone { $0.cover = .none; $0.depth = 0; $0.biome = .none; $0.growth = .none; $0.water = 0; $0.blood = 0; $0.fire = 0 }
                if dug > 0, !$0.cover.isWall, !$0.cover.isCharge { $0.cover = .none; $0.depth = 0 }; if f > 0.25, b.harm > 0 { $0.growth = .none; $0.stage = 0 }
                if b.force.contains(.fire), !$0.soil.isSea, $0.water < 40, !$0.cover.isWall { $0.fire = UInt8(min(255, Float($0.fire) + 60 + 150 * f)) }
                if b.force.contains(.waste), f > 0.2, !$0.isBuilt, !$0.soil.isSea { if !$0.cover.isCharge { $0.cover = .etched; $0.depth = 1 }; $0.biome = .rustland; if Dice.hash(UInt64(i), 77) % 19 == 0 { $0.growth = .flower; $0.stage = 1; $0.strain = .nightGarden } }
                // How deep it may go below the plain; the land part makes soil and water of the new height.
                if dug > 0, !$0.isBuilt { $0.rise = min($0.rise, max(Self.deepest[b.strength], $0.rise - Int8(dug))) }; $0.isTouched = true } }
        guard let e else { for i in tiles { let f = share(r.land.middle(i)); r.land.edit(i) { $0[.char] += 0.5 * f; $0[.heat] += 0.3 * f } }; return }
        for rule in e.rules where rule.when == .by(.blast) { r.note(e.key); for then in rule.thens { if case let .ground(field, much, _) = then { for i in tiles { let f = share(r.land.middle(i)); if f > 0, !r.land[i].cover.isWall { r.land.edit(i) { $0[field] += much * (0.3 + 0.7 * f); $0.isTouched = true } } } } else { r.act(then, Moment(me: Self.nobody, other: nil, at: p, key: e.key)) } } } }

    /// Does a wall that stands lie between the two?
    func isBehind(_ walls: Set<Int>, from a: SIMD2<Float>, to b: SIMD2<Float>, _ r: Realm) -> Bool { let n = max(1, Int(simd_distance(a, b) * 2)); for k in 1...n { if let i = r.land.index(a + (b - a) * Float(k) / Float(n)), walls.contains(i) { return true } }; return false }
    /// The pieces run off on little legs; now and then one is a whole one again.
    private func scuttle(_ p: SIMD2<Float>, _ z: Float, generation old: Int, _ r: Realm) { guard old < 4 else { return }
        for k in 0..<5 { let a = Float(k) * 1.2566 + r.dice.roll(), again = r.dice.roll() < 0.08; drop(again ? "hermit" : "shell", at: SIMD3(p, z + 0.5), velocity: SIMD3(cos(a), sin(a), 0) * (2 + 2 * r.dice.roll()) + SIMD3(0, 0, 4), generation: old + 1, r) }
        if r.dice.roll() < 0.2 { r.create("crab", at: p) } }

    // MARK: Falling
    func drop(_ what: String, at p: SIMD3<Float>, velocity v: SIMD3<Float> = .zero, by id: BodyID? = nil, generation: Int = 0, _ r: Realm) { guard kept.falling.count < 200 else { return }; kept.falling.append(Faller(what: what, at: p, velocity: v, by: id, generation: generation, stroke: stroke, deed: r.deed)) }
    func fall(_ r: Realm) { guard !kept.falling.isEmpty else { return }; let all = kept.falling; kept.falling = []; var left: [Faller] = []
        for var f in all { let q = f.advance()
            func end() { if f.picture != 0 { r.news.scene.append(.remove(f.picture)) } }
            guard r.land.index(q) != nil else { end(); continue }
            if f.what == "rocket" { if f.at.z > floor(q, r) + 7 { end(); bloom(f.at, r); continue } }
            else if f.at.z <= floor(q, r), f.velocity.z < 0 { f.at.z = floor(q, r)
                let now = f, isBack = f.bounce(); if isBack { r.inYourName(f.deed) { detonate("marble", at: q, by: now.by, r) } } else { end(); r.inYourName(f.deed) { land(now, q, r) }; continue } }
            if f.what == "meteor" || f.what == "pebble" {
                let turn = UInt8(truncatingIfNeeded: Int(r.seconds * 6) * 16)
                show(&f.picture, "ruin.meteor", f.at, yaw: turn, scale: r.placeArt?.meteorScale(grand: f.what == "meteor") ?? 1, r)
            } else { show(&f.picture, "ruin." + f.what, f.at, r) }
            left.append(f) }
        left.append(contentsOf: kept.falling.prefix(max(0, 200 - left.count))); kept.falling = left }
    private func land(_ f: Faller, _ p: SIMD2<Float>, _ r: Realm) { switch f.what {
        case "marble": detonate("thumper", at: p, by: f.by, r)
        case "present": if r.dice.roll() < 0.33 { detonate("popper", at: p, r) } else { unwrap(p, r) }
        case "meteor", "pebble": detonate(f.what, at: p, by: f.by, r); crater(p, isGreat: f.what == "meteor", r)
        case "hermit": detonate("hermit", at: p, by: f.by, r); scuttle(p, f.at.z, generation: f.generation, r)
        default: detonate(f.what, at: p, by: f.by, r) } }
    /// What the smiths have been waiting for.
    private func crater(_ p: SIMD2<Float>, isGreat: Bool, _ r: Realm) { guard let i = r.land.index(p), !r.land[i].soil.isSea, !r.land[i].isBuilt else { return }; let low = SIMD2(p.x.rounded(.down), p.y.rounded(.down))
        var s = Structure(id: r.ref(), kind: "meteorstone", low: low, high: low + 1); s.goods = [.starmetal: isGreat ? 4 : 2]; r.structures[s.id] = s; ours.append(s.id)
        if !bare(r) { r.land.edit(i) { $0[.magic] += 0.6 }; r.editNeighbours(i) { n in if r.dice.roll() < 0.4, isPlaceable(n, r) { r.land.edit(n) { $0.growth = .moonstone; $0.stage = 2 } } } } }
    private func unwrap(_ p: SIMD2<Float>, _ r: Realm) { let who = everybody(p, 5, r).filter { r.has($0.id, tag: .person) }; guard let x = who.min(by: { simd_distance(SIMD2($0.place.x, $0.place.y), p) < simd_distance(SIMD2($1.place.x, $1.place.y), p) }) else { return }
        r.souls[x.id]?.money += 15; r.cheer(x.id, 0.4, "A present. For me. From above."); r.act(.drop(.sweets, 3), Moment(me: x.id, other: nil, at: p, key: "power.sleigh")); r.act(.drop(.cloth, 1), Moment(me: x.id, other: nil, at: p, key: "power.sleigh")); r.tell(Tiding(.gave, x.id, at: p)) }

    // MARK: Lying in wait
    func light(_ i: Int, after s: Double, _ r: Realm) { kept.due.append(Due(tile: i, at: r.time + Realm.duration(s))) }
    /// A charge looks about itself once a second.
    func watch(_ i: Int, _ t: Tile, _ r: Realm) { if t.fire > 12 || t.heat >= 60 { light(i, after: 0, r); return }
        switch t.cover { case .bath: if t.water > 20 { light(i, after: 0, r) }
        // Its depth is in real seconds, and two of them pass between two looks.
        case .clock: if t.depth <= 2 { light(i, after: 0, r) } else { r.land.edit(i) { $0.depth -= 2 } }
        default: break } }
    /// Lightning of our own sending: rites and storms.
    func bolt(_ p: SIMD2<Float>, isGreat: Bool, _ r: Realm) { r.part(SkyDomain.self).strike(p, isGreat ? 3 : 1, r) }
    func fuses(_ r: Realm) { guard !kept.due.isEmpty else { return }; let now = kept.due.filter { $0.at <= r.time }; guard !now.isEmpty else { return }; kept.due.removeAll { $0.at <= r.time }
        for i in Set(now.map(\.tile)).sorted() { goOff(i, r) } }
    private func goOff(_ i: Int, _ r: Realm) { let c = r.land[i].cover; guard c.isCharge else { return }; r.land.edit(i) { $0.cover = .none; $0.depth = 0 }; let deed = kept.laid?.removeValue(forKey: i); r.inYourName(deed) { goOff(i, c, r) } }
    private func goOff(_ i: Int, _ c: Cover, _ r: Realm) { let p = r.land.middle(i)
        switch c {
        case .wick: r.note("cover.wick"); if !bare(r) { r.land.edit(i) { $0[.char] += 0.3 } }; flash(SIMD3(p, floor(p, r) + 0.1), 0.3, 0xF3CF55, .glow, lasts: 0.4)
            r.editNeighbours(i) { n in let t = r.land[n]; if t.cover.isCharge { light(n, after: 0.12, r) } else if !bare(r), t.growth != .none, !t.soil.isSea, t.water < 40 { r.land.edit(n) { $0.fire = max($0.fire, 90) } } }
        case .rockets: r.note("cover.rockets"); for k in 0..<3 { let a = r.dice.roll() * 6.28; drop("rocket", at: SIMD3(p, floor(p, r) + 0.2), velocity: SIMD3(cos(a) * 0.6, sin(a) * 0.6, 3 + Float(k)), r) }; r.land.around(i) { n in if r.land[n].cover.isCharge { light(n, after: 0.3, r) } }
        default: detonate(Self.charge(c), at: p, r) } }
    /// Fireworks harm nobody.
    private func bloom(_ p: SIMD3<Float>, _ r: Realm) { flash(p, 2.2, [0xD1493F, 0xF3CF55, 0x9BD45A, 0x5FC9D6, 0xA35BC9, 0xE889B5][r.dice.below(6)], .glow, lasts: 1.4)
        if let e = Lore.find(.cover, "rockets") { for x in everybody(SIMD2(p.x, p.y), 10, r).prefix(30) { for rule in e.rules where rule.when == .to(.feasted) { r.follow(rule, Moment(me: x.id, other: nil, at: SIMD2(x.place.x, x.place.y), key: e.key)) } } } }

    /// Lightning, whoever sent it.
    func struck(_ p: SIMD2<Float>, _ r: Realm) { for i in r.land.under(p, Brush(radius: 1)) { let t = r.land[i]; if t.cover.isCharge { light(i, after: 0, r) } else if t.cover.isCreep, t.cover != .tracks, !bare(r) { r.land.edit(i) { $0.fire = max($0.fire, 160) } } }
        if !bare(r), let i = r.land.index(p), r.land[i].cover == .solder, r.land[i].depth > 1 {
            let land = r.part(LandDomain.self)
            var open: [Int] = []
            r.land.around(i) { j in let t = r.land[j]; if !t.isBuilt, !t.cover.isWall, !t.cover.isCharge, t.cover != .solder { open.append(j) } }
            if let j = r.dice.pick(open) {
                r.land.edit(i) { $0.depth -= 1 }; land.pour(.solder, j, 1, r)
                flash(SIMD3(p, floor(p, r)), 1.5, 0xFF9438, .spray)
            }
        }
        for w in kept.whirls where simd_distance(w.at, p) < w.size + 2 { split(w.id, r) }
        for k in kept.sleighs.indices.reversed() where simd_distance(kept.sleighs[k].at, p) < 3 { crash(k, r) }
        for (ref, n) in kept.nests.sorted(by: { $0.key < $1.key }) { guard let s = r.structures[ref], inside(s, p) < 1.5 else { continue }
            // Current is what the foundry lives on; the others only burn.
            if n.kind == "foundry" { kept.nests[ref]!.hatch = r.time; r.structures[ref]!.health = min(1, s.health + 0.2) } else { r.batter(ref, 0.12) } } }
}
