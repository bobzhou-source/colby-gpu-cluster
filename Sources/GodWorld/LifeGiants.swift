import Foundation
import simd
import VoxelEngine
import WorldSim

/// What a giant is up to. Its body follows, slowly; whatever stands in the way follows sooner.
struct Beast: Codable { enum Mode: String, Codable { case roam, strafe, sleep, chase, leave }
    var mode = Mode.roam, until = 0.0, next = 0.0, shot = 0.0, since = 0.0, prey: BodyID?, away: [BodyID] = [], due: [Double] = [], at = SIMD2<Float>.zero, from = SIMD2<Float>.zero, hoard: Float = 0, breath: Float = 1, runs = 0, village: Ref = 0, naps = 0, wasDriven = false
    var walk: GiantWalk?
    var isAsleep: Bool { mode == .sleep }
    func told(_ r: Realm) -> [Page.Line] { var l = [Page.Line("Just now", ["roam": "walking", "strafe": "making a pass", "sleep": "asleep, tread lightly", "chase": "cross with somebody", "leave": "on its way out"][mode.rawValue]!)]; if hoard > 0 { l.append(Page.Line("Warmth gathered", "\(Int(hoard))")) }; if let p = prey, let s = r.souls[p] { l.append(Page.Line("Looking for", s.name, link: .being(p))) }; if let g = r.groups[village] { l.append(Page.Line("Interested in", g.name, link: .group(village))) }; if !away.isEmpty { l.append(Page.Line("Guests aboard", "\(away.count)")) }; return l } }

extension LifeDomain {
    static let giants: Set<String> = Set(Creature.giants.map(\.s.id)).subtracting(["handOfGod"]), walkers: Set<String> = ["antBlue", "antGreen", "antBlack", "antRed", "sandSpider", "worm", "handOfGod"]
    /// Whoever is new gets a plan of its own.
    func enrol(_ id: BodyID, _ s: Soul, _ r: Realm) { if Self.giants.contains(s.species) { if beasts[id] == nil { beasts[id] = Beast(since: r.time, at: r.place(id) ?? .zero, from: r.place(id) ?? .zero) } } else if Self.walkers.contains(s.species), walks[id] == nil { walks[id] = Walk(way: Int(id.index) % 4, left: s.species == "worm" ? 900 : s.species == "handOfGod" ? 160 : 420) } }

    // MARK: Moving

    /// Begin the creature's own last journey, including returning any passengers.
    func sendAway(_ id: BodyID, _ r: Realm) -> String? {
        guard let s = r.souls[id], Self.giants.contains(s.species), r.isAlive(id),
              let p = r.place(id), !r.driven.contains(id) else { return "Choose a free giant." }
        enrol(id, s, r)
        guard var b = beasts[id] else { return nil }
        let old = b
        r.onUndo { [weak self] r in self?.beasts[id] = old; r.people.order(id, nil) }
        b.prey = nil; b.mode = .leave; b.until = r.time + 40; b.at = out(p, r)
        switch s.species {
        case "golem": b.naps = 3; b.mode = .sleep; b.until = r.time
        case "deepOne": submerge(p, &b, r)
        case "giftbot": b.runs = 1
        default: break
        }
        beasts[id] = b; r.renew(id)
        return "On the way out."
    }

    func stir(_ r: Realm) { for id in beasts.keys.sorted() { guard var b = beasts[id] else { continue }; guard let s = r.souls[id], Self.giants.contains(s.species) else { release(&b, nil, r); beasts[id] = nil; r.renew(id); continue }; guard r.isAlive(id), let p = r.place(id) else { continue }
            if s.species != "saucer", !b.away.isEmpty { release(&b, p, r) }
            while let k = b.due.firstIndex(where: { $0 < r.time }) { release(&b, p, r, only: b.away[k]) }
            let mode = b.mode
            defer { if r.souls[id] != nil { beasts[id] = b; if mode != b.mode { r.renew(id) } } }
            if r.held.contains(id) || r.has(status: "ordered", id) || r.has(status: "follower", id) { continue }
            if r.driven.contains(id) { if s.species == "wyrm" || s.species == "greatWyrm" { b.runs = 0; b.village = 0; b.prey = nil }; b.wasDriven = true; b.mode = .roam; if s.species != "kaiju", r.time >= b.next { b.next = r.time + Realm.duration(0.5); crush(id, p, 2.2, 30, 0.08, r); if s.species == "giantCrab" { scorch(p, 2, 60, r) } }; continue }
            switch s.species { case "kaiju": kaiju(id, p, &b, r); case "golem": golem(id, p, &b, r); case "wyrm", "greatWyrm": dragon(id, s.species, p, &b, r); case "saucer": saucer(id, p, &b, r); case "giantCrab": crab(id, p, &b, r); case "giftbot": sledge(id, p, &b, r); case "deepOne": deep(id, p, &b, r); case "yellowKing": king(id, p, &b, r); default: break }
        } }
    /// Off, at the wish of whoever holds the reins.
    func command(_ r: Realm) { guard !r.drive.deeds.isEmpty else { return }; for id in r.driven {
            guard let p = r.place(id), let s = r.souls[id], Self.giants.contains(s.species), r.isAlive(id) else { continue }
            // A paused world may not have processed the birth yet.
            if beasts[id] == nil { enrol(id, s, r) }
            let kind = s.species, to = r.drive.aim
            for d in r.drive.deeds { switch d {
                case .strike: crush(id, p + direction(to - p) * 2, 2.5, 90, 0.4, r)
                case .shoot: if kind == "kaiju" { if var b = beasts[id] { charge(id, to, &b, r); beasts[id] = b } } else if kind == "giantCrab" { spit(id, to, r) } else if kind == "deepOne" || kind == "yellowKing" { madden(id, to, 4, 1, r) } else if kind == "golem" { mend(id, to, 4, r) } else if kind == "giftbot" { drop(to, r) } else { ray(id, to, kind == "saucer" ? 45 : 70, r) }
                case .shout: if kind == "kaiju" { var w = beasts[id]?.walk ?? GiantWalk(); w.roar = r.seconds + 0.6; beasts[id]?.walk = w; r.giantArt?.sound(at: p, roar: true) }; r.people.near(p, 12) { x in if x.id != id, !x.isDead { r.souls[x.id]?[.safety] = 0; r.afflict(x.id, "afraid", for: 5) }; return true }
                default: break } } } }
    private func direction(_ d: SIMD2<Float>) -> SIMD2<Float> { simd_length_squared(d) > 1e-8 ? simd_normalize(d) : [1, 0] }
    private func away(_ p: SIMD2<Float>, _ d: Float, _ r: Realm) -> SIMD2<Float> { for _ in 0..<8 { let q = about(p, d, r); if r.land.index(q) != nil { return q } }; return p }
    /// Walks there however it can; true once it has arrived. The big ones do not go round things.
    private func move(_ id: BodyID, _ p: SIMD2<Float>, _ to: SIMD2<Float>, run: Bool = false, near: Float = 1.6, _ r: Realm) -> Bool { if simd_distance(p, to) < near { return true }; if r.steps % 15 < 5 { let z = r.people.footing(near: to)?.z ?? r.people.being(id)?.place.z ?? 0; r.people.order(id, .go(SIMD3(to, z), run: run)) }; return false }
    /// Underfoot: people, trees, sheds.
    private func crush(_ id: BodyID, _ p: SIMD2<Float>, _ reach: Float, _ harm: Float, _ share: Float, _ r: Realm) { var under: [BodyID] = []; r.people.near(p, reach) { b in if b.id != id, !b.isDead, beasts[b.id] == nil, walks[b.id] == nil, liking(id, b.id, r) < 0.3 { under.append(b.id) }; return true }
        for x in under { if let q = r.place(x) { r.people.launch(x, SIMD3(direction(q - p) * 3, 2.5)) }; r.harm(x, harm, .crush, by: id) }; for s in r.structures.values.filter({ $0.health > 0 && simd_distance(simd_clamp(p, $0.low, $0.high), p) < reach }).sorted(by: { $0.id < $1.id }) { r.batter(s.id, share, by: id) }
        for i in r.land.under(p, Brush(radius: Int(reach / 2))) where r.land[i].growth.isPlant && r.land[i].growth != .grass { r.land.edit(i) { $0.growth = .none; $0.stage = 0; $0.cover = $0.cover == .none ? .tracks : $0.cover } } }
    func scorch(_ p: SIMD2<Float>, _ d: Int, _ fire: UInt8, _ r: Realm) { for i in r.land.under(p, Brush(radius: d)) where !r.land[i].soil.isSea { r.land.edit(i) { $0.fire = max($0.fire, $0.growth.isPlant || $0.isBuilt ? fire : fire / 3); $0.heat = min(92, max(0, $0.heat)) + 8 } } }
    /// A line of heat from its mouth to there.
    private func ray(_ id: BodyID, _ to: SIMD2<Float>, _ harm: Float, _ r: Realm, mouth: SIMD3<Float>? = nil) {
        guard let me = r.people.being(id), r.time >= ready[id] ?? 0 else { return }; ready[id] = r.time + Realm.duration(1.2)
        let z = r.people.footing(near: to)?.z ?? me.place.z
        r.send(.beam, by: id, at: nil, from: mouth ?? (me.place + [0, 0, 3]), to: SIMD3(to, z), radius: 1.8, effect: .ray(harm))
    }
    func splash(_ id: BodyID, _ p: SIMD2<Float>, _ reach: Float, _ harm: Float, _ cause: Wound, _ batter: Float, _ r: Realm) {
        var hit: [BodyID] = []
        r.people.near(p, reach) { b in if b.id != id, !b.isDead { hit.append(b.id) }; return true }
        for x in hit { r.harm(x, harm, cause, by: id); if cause == .burn { r.afflict(x, "burning", for: Realm.duration(5)) } }
        if batter > 0 { for s in r.structures.values.filter({ $0.health > 0 && simd_distance(simd_clamp(p, $0.low, $0.high), p) < reach }).sorted(by: { $0.id < $1.id }) { r.batter(s.id, batter, by: id) } }
    }
    /// The edge of the world nearest to it, or the sea.
    private func out(_ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float> { let c = r.land.middle(0), f = r.land.middle(r.land.tiles.count - 1), d = [p.x - c.x, f.x - p.x, p.y - c.y, f.y - p.y]; switch d.firstIndex(of: d.min()!)! { case 0: return SIMD2(c.x, p.y); case 1: return SIMD2(f.x, p.y); case 2: return SIMD2(p.x, c.y); default: return SIMD2(p.x, f.y) } }
    private func gone(_ id: BodyID, _ b: inout Beast, _ said: String, _ r: Realm) { release(&b, r.place(id), r); r.record(said, 0xC9D2DC, at: r.place(id), in: .disasters, of: .being(id)); beasts[id] = nil; r.erase(id) }
    private func isOff(_ id: BodyID, _ p: SIMD2<Float>, _ b: Beast, _ r: Realm) -> Bool { move(id, p, out(p, r), run: true, near: 2.5, r) || r.time > b.until }

    // MARK: Kaiju

    private func charge(_ id: BodyID, _ to: SIMD2<Float>, _ b: inout Beast, _ r: Realm) {
        guard b.walk?.began == nil, let me = r.people.being(id) else { return }
        var w = b.walk ?? GiantWalk(); w.began = r.seconds; w.fired = false
        w.target = SIMD3(to, r.people.footing(near: to)?.z ?? me.place.z); b.walk = w
        b.shot = r.time + Realm.duration(GiantPose.recovery)
    }

    func advanceGiants(_ r: Realm) {
        for id in r.large.sorted() {
            guard var b = beasts[id], let me = r.people.being(id), !me.isDead, let s = r.souls[id], GiantPose.usesRig(s.species) else { continue }
            let p = SIMD2(me.place.x, me.place.y), resting = b.isAsleep || r.held.contains(id) || me.isIndoors || me.posture == .sleeping || r.has(status: "asleep", id)
            var w = b.walk ?? GiantWalk()
            let delta = p - (w.last ?? p), distance = simd_length(delta), previous = w.walked
            w.last = p; w.moving = !resting && distance > 0.0001 && distance < 1
            if let gait = (r.people as? CrowdWorld)?.gait(of: id) {
                w.yaw = gait.yaw; w.walked = gait.phase * GiantPose.stride
                w.moving = w.moving && (me.posture == .walking || me.posture == .running || me.posture == .wading)
            } else if w.moving { w.yaw = atan2(delta.y, delta.x); w.walked += distance }
            let age = w.began.map { r.seconds - $0 } ?? -1
            if resting || age >= GiantPose.recovery { w.began = nil; w.target = nil }
            let fire = w.target != nil && !w.fired && age >= GiantPose.windup
            if fire { w.fired = true; w.roar = r.seconds + 0.6; r.giantArt?.sound(at: p, roar: true) }
            b.walk = w; beasts[id] = b
            guard me.kind == .kaiju else { continue }
            if fire, let q = w.target, let pose = pose(id, r) {
                ray(id, SIMD2(q.x, q.y), 70, r, mouth: r.giantArt?.mouth(pose) ?? me.place + [0, 0, BodyRoom(.kaiju).height * 0.8])
            }
            let half = GiantPose.stride / 2, landing = Int(w.walked / half)
            if w.moving, landing != Int(previous / half), let pose = pose(id, r) {
                let (foot, radius) = r.giantArt?.foot(pose, near: landing.isMultiple(of: 2)) ?? (p, BodyRoom(.kaiju).width)
                crush(id, foot, radius, 45, 0.12, r)
                for i in r.land.under(foot, Brush(radius: Int(radius))) where r.land[i].cover == .none && !r.land[i].soil.isSea && !r.land[i].isBuilt {
                    r.land.edit(i) { $0.cover = .tracks }
                }
                if landing.isMultiple(of: 2) { r.giantArt?.sound(at: foot, roar: false) }
            }
        }
    }

    /// After warmth, of which it finds most where people are.
    private func kaiju(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) { if r.time >= b.next { b.next = r.time + Realm.duration(0.5); var got: Float = 0
            for i in r.land.under(p, Brush(radius: 2)) { let t = r.land[i]; guard t.heat > 12 || t.fire > 0 || t.cover == .solder else { continue }; got += Float(max(0, t.heat)) / 60 + Float(t.fire) / 80 + (t.cover == .solder ? 1.5 : 0); r.land.edit(i) { $0.heat = min($0.heat, 0); $0.fire = 0; if $0.cover == .solder { $0.cover = .slag } } }
            if got > 0 { b.hoard += got; r.mend(id, got * 4) } }
        switch b.mode {
        case .sleep: r.people.order(id, .sleep); if let i = r.land.index(p), r.land[i].frost > 120 { b.until = min(b.until + 0.1, r.time + 60) }; if r.time > b.until { b.mode = b.naps >= 3 ? .leave : .roam; b.until = r.time + 60; b.hoard = 0 }
        case .leave: if let i = r.land.index(p), isWet(r.land[i]) { gone(id, &b, "The kaiju went back into the water, warm at last.", r) } else if isOff(id, p, b, r) { gone(id, &b, "The kaiju waded out of the world.", r) }
        case .chase: guard let x = b.prey, r.isAlive(x), let q = r.place(x), r.time < b.until, simd_distance(p, q) < 30 else { b.mode = .roam; b.prey = nil; return }
            if simd_distance(p, q) < 24, r.time >= b.shot { charge(id, q, &b, r) }
            if b.walk?.began != nil { r.people.order(id, .stay) } else { _ = move(id, p, q, near: 12, r) }
        default: if b.hoard > 45 || r.land.index(p).map({ r.land[$0].frost > 160 }) ?? false { b.mode = .sleep; b.until = r.time + Realm.year / 2; b.naps += 1; r.record("The kaiju is warm enough for now, and asleep.", 0xE0603A, at: p, in: .disasters, of: .being(id)); return }
            if r.time - b.since > Realm.year * 6 { b.mode = .leave; b.until = r.time + 60; return }
            if r.time > b.until || move(id, p, b.at, r) { b.until = r.time + 12; let hot = tile(near: p, 40, r, tries: 60) { Float(max(0, $0.heat)) / 60 + Float($0.fire) / 100 + ($0.cover == .solder ? 1 : 0) + ($0.isBuilt ? 0.25 : 0) }; b.at = hot.map { r.land.middle($0) } ?? villages(r).min { simd_distance($0.middle, p) < simd_distance($1.middle, p) }?.middle ?? away(p, 20, r); if hot == nil, r.dice.roll() < 0.3 { b.hoard += 8 } } } }

    // MARK: Golem

    private func mend(_ id: BodyID, _ p: SIMD2<Float>, _ d: Int, _ r: Realm) { for i in r.land.under(p, Brush(radius: d)) where !r.land[i].isBuilt { let t = r.land[i]; let creeps = t.cover == .tangle || t.cover == .slumber || t.cover == .vines || t.cover == .bitrot || t.cover == .etchant; guard creeps || t.fire > 0 || t.char > 0 || t.taint > 0 || t.growth.isPlant || (t.growth == .none && !t.soil.isSea) else { continue }
            r.land.edit(i) { if creeps { $0.cover = .none; $0.depth = 0 }; $0.fire = 0; $0.char = $0.char > 40 ? $0.char - 40 : 0; $0.taint = $0.taint > 40 ? $0.taint - 40 : 0; if $0.growth.isPlant { if $0.stage < 200 { $0.stage = UInt8(min(200, Int($0.stage) + 25)) } } else if $0.growth == .none, !$0.soil.isSea, r.dice.roll() < 0.08 { $0.biome = .mosswood; $0.strain = .mosswood; $0.growth = r.dice.roll() < 0.4 ? .tree : .bush; $0.stage = 20 } } } }
    private func golem(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) { if r.time >= b.next { b.next = r.time + Realm.duration(1); mend(id, p, b.isAsleep ? 5 : 3, r); var foe: BodyID?; r.people.near(p, 4) { x in if x.id != id, !x.isDead, liking(id, x.id, r) < -0.4 { foe = x.id; return false }; return true }; if let foe { r.harm(foe, 60, .crush, by: id) }
            // Nests that creep are weeds to it.
            for s in r.structures.values.filter({ $0.health > 0 && simd_distance($0.middle, p) < 5 && (Lore.find(.landmark, $0.kind)?.affects.contains("cover." + ($0.kind == "gourd" ? "vines" : $0.kind == "foundry" ? "tracks" : $0.kind)) ?? false) }).sorted(by: { $0.id < $1.id }) { r.batter(s.id, 0.06, by: id) } }
        switch b.mode {
        case .sleep: r.people.order(id, .sleep); if r.time > b.until { b.mode = .roam; b.until = 0; if b.naps >= 3 { for i in r.land.under(p, Brush(radius: 5)) where !r.land[i].isBuilt && !r.land[i].soil.isSea { r.land.edit(i) { $0.biome = .mosswood; $0.strain = .mosswood; $0.growth = .flower; $0.stage = 200 } }; r.land.edit(r.land.index(p) ?? 0) { $0.growth = .tree; $0.stage = 200 }; gone(id, &b, "The moss golem sat down and is a hill now.", r) } }
        case .chase: guard let x = b.prey, r.isAlive(x), let q = r.place(x), r.time < b.until else { b.mode = .roam; b.prey = nil; return }; if move(id, p, q, near: 3, r), r.time >= b.shot { b.shot = r.time + Realm.duration(1.5); crush(id, q, 1.8, 70, 0, r); r.harm(x, 40, .crush, by: id) }
        default: if r.time - b.since > Realm.year * 2 * Double(b.naps + 1) { b.mode = .sleep; b.naps += 1; b.until = r.time + Realm.year / 2; return }
            if let k = beasts.keys.sorted().first(where: { r.souls[$0]?.species == "kaiju" && far($0, p, r) < 40 }) { b.mode = .chase; b.prey = k; b.until = r.time + 40; return }
            if r.time > b.until || move(id, p, b.at, r) { b.until = r.time + 15; b.at = tile(near: p, 30, r, tries: 40) { $0.isBuilt || $0.soil.isSea ? 0 : $0[.char] + $0[.taint] + $0[.fire] + ($0.growth == .none ? 0.15 : 0) }.map { r.land.middle($0) } ?? away(p, 18, r) } } }

    // MARK: Dragon

    private func dragon(_ id: BodyID, _ kind: String, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) { let isGreat = kind == "greatWyrm"
        switch b.mode {
        case .sleep: r.people.order(id, .sleep); if r.time >= b.next { b.next = r.time + 1; r.mend(id, 12); for i in r.land.under(p, Brush(radius: 2)) where !r.land[i].soil.isSea { r.land.edit(i) { $0.heat = max($0.heat, 45); $0.frost = 0 } } }
            if r.time > b.until { b.breath = 1; b.mode = .roam; b.until = 0 }
        // Across the whole village, a line of fire below, and nobody can reach it while it lasts.
        case .strafe: b.breath -= 0.006; if r.time >= b.shot { b.shot = r.time + Realm.duration(0.35)
            if let me = r.people.being(id) { let q = p + direction(b.at - p) * 2
                r.send(.fireball, by: id, at: nil, from: me.place + [0, 0, 1], to: SIMD3(q, r.people.footing(near: q)?.z ?? 0), radius: 1.8, effect: .breath(isGreat))
            } }
            if move(id, p, b.at, run: true, r) || r.time > b.until { b.runs -= 1; b.mode = b.runs > 0 ? .chase : .roam; b.until = r.time + 3; if b.runs <= 0 { b.prey = nil; b.village = 0 } }
        // Between two passes it wheels, and can be hit.
        case .chase: guard r.time > b.until else { _ = move(id, p, b.at, r); return }; let m = r.groups[b.village].flatMap { $0.ended == nil ? $0.middle : nil } ?? b.prey.flatMap { r.isAlive($0) ? r.place($0) : nil }; guard let m else { b.mode = .roam; b.prey = nil; b.village = 0; b.runs = 0; return }; let d = direction(m - p); if simd_distance(p, m) > 26 { _ = move(id, p, m, run: true, near: 12, r); return }; b.mode = .strafe; b.at = m + d * 12 + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 8; b.until = r.time + 9
        case .leave: if isOff(id, p, b, r) { gone(id, &b, "The dragon left for warmer hills.", r) }
        default: b.breath -= isGreat ? 0.0012 : 0.0018; if b.breath <= 0 { if b.runs == 0 { b.runs = -1; b.until = r.time + 20; b.at = tile(near: p, 50, r, tries: 60) { $0.soil.isSea || $0.isBuilt ? 0 : Float(max(1, $0.heat)) / 60 }.map { r.land.middle($0) } ?? p }; if move(id, p, b.at, run: true, r) || r.time > b.until { crush(id, p, 3, 60, 0.3, r); for i in r.land.under(p, Brush(radius: 4)) where simd_distance(r.land.middle(i), p) > 2.5 && !r.land[i].soil.isSea { r.land.edit(i) { $0.fire = 160 } }; b.runs = 0; b.naps += 1; b.mode = .sleep; b.until = r.time + Realm.month * 5; r.tell(Tiding(.slept, id, at: p)) }; return }
            if !isGreat, b.hoard > 60, r.souls.values.allSatisfy({ $0.species != "greatWyrm" }) { b.hoard = 20; r.turn(id, into: "greatWyrm"); r.tell(Tiding(.evolved, id, at: p)); r.record("A dragon grew into a Great Dragon after amassing a hoard.", 0xF3CF55, at: p, in: .disasters, of: .being(id)); return }
            let food = r.souls[id]![.food]; func isMeal(_ x: BodyID, _ s: Soul) -> Bool { isBeast(s) && beasts[x] == nil && walks[x] == nil && !buried.contains(x) && (Creature.of[s.species]?.s.rank ?? 0) >= 3 && Creature.of[s.species]?.e.tags.contains(.living) ?? false }
            if food < 0.08 { b.mode = .leave; b.until = r.time + 40; r.record("The dragon found nothing left here worth swooping for. It is leaving, and it is cross.", 0xE0603A, at: p, in: .disasters, of: .being(id)); return }
            if r.time - b.since > Realm.year * (isGreat ? 20 : 8) { b.mode = .leave; b.until = r.time + 40; return }
            if r.time >= b.next { b.next = r.time + 1; for i in r.land.under(p, Brush(radius: 2)) where r.land[i].heat > 15 || r.land[i].fire > 0 || r.land[i].cover == .solder { b.hoard += 0.4; r.land.edit(i) { $0.heat = $0.heat > 15 ? $0.heat - 12 : $0.heat; $0.fire = 0; if $0.cover == .solder { $0.cover = .slag } } }
                // One cow, whole.
                if food < 0.7 || r.dice.roll() < 0.05, let x = nearest(id, 7, r, isMeal), let q = r.place(x) { ray(id, q, 200, r); if !r.isAlive(x) { b.hoard += 1; ate(id, 1, .meat, by: x, r) } } }
            if r.time > b.until || move(id, p, b.at, r) { b.until = r.time + 14; if food < 0.5, let x = nearest(id, 60, r, isMeal), let q = r.place(x) { b.at = q } else if let v = r.dice.pick(villages(r).filter { ($0.goods[.gold] ?? 0) + ($0.goods[.copper] ?? 0) > 0 }), r.dice.roll() < 0.35 { let k: Good = v.goods[.gold] ?? 0 > 0 ? .gold : .copper; b.at = v.middle; if simd_distance(p, v.middle) < 8 { let n = min(5, v.goods[k]!); r.groups[v.id]!.goods[k]! -= n; b.hoard += Float(n); r.tell(Tiding(.stole, v.leader, by: id, at: p, amount: Float(n), word: k.rawValue, subject: .group(v.id))) } } else { b.at = tile(near: p, 40, r, tries: 30) { Float(max(0, $0.heat)) / 60 + ($0.cover == .solder ? 1 : 0) }.map { r.land.middle($0) } ?? away(p, 25, r) } } } }

    // MARK: Saucer

    private func release(_ b: inout Beast, _ p: SIMD2<Float>?, _ r: Realm, only: BodyID? = nil) { for x in b.away where only == nil || only == x { r.held.remove(x); r.people.hide(x, false); if let p, r.isAlive(x) { let q = r.people.footing(near: about(p, 1.5, r)) ?? r.people.footing(near: p); if let q { r.people.place(x, at: q) }; r.afflict(x, "confused", for: 12); r.cheer(x, -0.1, "They had many questions about my knees."); r.tell(Tiding(.discovered, x, at: p, word: "saucer")) } }; if let only { if let k = b.away.firstIndex(of: only) { b.away.remove(at: k); b.due.remove(at: k) } } else { b.away = []; b.due = [] } }
    private func saucer(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) {
        switch b.mode {
        case .chase: guard let x = b.prey, r.isAlive(x), let q = r.place(x), r.time < b.until else { b.mode = .roam; b.prey = nil; return }; _ = move(id, p, q, run: true, near: 4, r); if simd_distance(p, q) < 9, r.time >= b.shot { b.shot = r.time + Realm.duration(1.5); ray(id, q, 45, r) }
        case .leave: if isOff(id, p, b, r) { gone(id, &b, "The flying saucer finished its survey and flew away.", r) }
        case .strafe: if r.time >= b.shot { b.shot = r.time + Realm.duration(1.6); if let s = r.structures.values.filter({ $0.health > 0 && simd_distance($0.middle, p) < 7 }).min(by: { (simd_distance($0.middle, p), $0.id) < (simd_distance($1.middle, p), $1.id) }) { ray(id, s.middle, 40, r) } else if let x = nearest(id, 6, r, { _, s in !isBeast(s) }), let q = r.place(x) { ray(id, q, 40, r) } }
            if r.time >= b.next { b.next = r.time + 3; abduct(id, p, &b, r) }
            if move(id, p, b.at, run: true, r) || r.time > b.until { b.runs -= 1; b.mode = .roam; b.until = 0; if b.runs <= 0 { b.village = 0; b.naps += 1 } }
        default: if b.runs > 0, let m = r.groups[b.village]?.middle { if simd_distance(p, m) > 16 { _ = move(id, p, m, run: true, r); return }; b.mode = .strafe; b.at = m + direction(m - p) * 12; b.until = r.time + 9; return }
            if b.naps >= 3 || r.time - b.since > Realm.year * 4 { b.mode = .leave; b.until = r.time + 40; return }; if r.time >= b.next { b.next = r.time + 5; abduct(id, p, &b, r) }
            if r.time > b.until || move(id, p, b.at, run: true, r) { b.until = r.time + 8; if r.dice.roll() < 0.4, let v = r.dice.pick(villages(r)) { b.village = v.id; b.runs = 3 + r.dice.below(3) } else { b.at = away(p, 30, r) } } } }
    private func abduct(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) { let had = b.away; guard had.count < 3, let x = nearest(id, 3, r, { [self] x, s in Creature.of[s.species]?.e.tags.contains(.living) ?? false && beasts[x] == nil && !r.held.contains(x) && !buried.contains(x) && !r.driven.contains(x) && !s.isEgg && s.species != "alien" }), let me = r.people.being(id), let q = r.people.being(x)?.place else { return }; show(.light, me.place + [0, 0, 4], q, 1.2, 0xAEE6C8, 2, r); b.away.append(x); b.due.append(r.time + 15 + Double(r.dice.roll()) * 25); r.held.insert(x); r.people.hide(x, true); r.tell(Tiding(.captured, x, by: id, at: p)) }

    // MARK: Crab, sledge

    private func spit(_ id: BodyID, _ to: SIMD2<Float>, _ r: Realm) {
        guard let me = r.people.being(id) else { return }
        for _ in 0..<3 { let q = about(to, 1.4, r), z = r.people.footing(near: q)?.z ?? 0
            r.send(.acid, by: id, at: nil, from: me.place + [0, 0, 2.5], to: SIMD3(q, z), radius: 1.1, effect: .spit)
        }
    }
    private func crab(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) {
        if b.mode != .leave {
            if b.wasDriven { r.harm(id, 1e6, .crush); return }; if r.time >= b.next { b.next = r.time + Realm.duration(0.5); crush(id, p, 2.2, 35, 0.08, r); scorch(p, 2, 60, r) }
            if let x = b.prey, r.isAlive(x), let q = r.place(x), r.time < b.until { if r.time >= b.shot { b.shot = r.time + Realm.duration(2); spit(id, q, r) }; _ = move(id, p, q, near: 4, r); return }; b.prey = nil
        }
        if b.mode == .leave || r.time - b.since > Realm.year * 3 {
            if r.land.index(p).map({ isWet(r.land[$0]) }) == true || b.mode == .leave && isOff(id, p, b, r) {
                gone(id, &b, "The giant crab went out with the tide.", r); return
            }
            if b.mode == .leave { return }
        }
        if r.time > b.until || move(id, p, b.at, r) { b.until = r.time + 10; b.at = tile(near: p, 25, r, tries: 40, beyond: 4) { isWet($0) ? 1 : $0.biome == .abyssShore ? 0.6 : 0 }.map { r.land.middle($0) } ?? away(p, 15, r) } }
    private func drop(_ p: SIMD2<Float>, _ r: Realm) { if let i = r.land.index(p), !r.land[i].soil.isSea, !r.land[i].isBuilt, r.land[i].cover == .none { r.land.edit(i) { $0.cover = .parcel; $0.depth = 1 } } }
    /// Straight across the sky and gone, unless lightning finds it.
    private func sledge(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) { if b.runs == 0 { b.runs = 1; let c = r.land.middle(0), f = r.land.middle(r.land.tiles.count - 1), mid = (c + f) / 2; b.at = simd_clamp(p + direction(mid - p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 6) * 400, c + 1, f - 1); b.until = r.time + 90 }; if r.time >= b.next { b.next = r.time + 1.4; drop(p, r); if let v = villages(r).first(where: { simd_distance($0.middle, p) < 10 }) { r.groups[v.id]!.goods[.sweets, default: 0] += 1; r.tell(Tiding(.gave, v.leader, by: id, at: p, amount: 1, word: "sweets")) } }; if move(id, p, b.at, run: true, near: 3, r) || r.time > b.until { gone(id, &b, "The sledge was seen leaving. Some of the presents tick.", r) } }

    // MARK: Out of the sea, out of the play

    private func submerge(_ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) {
        b.mode = .leave; b.until = r.time + 25
        b.at = tile(near: p, 40, r, tries: 60) { $0.soil == .deep ? 2 : isWet($0) ? 1 : 0 }.map { r.land.middle($0) } ?? p
    }

    private func madden(_ id: BodyID, _ p: SIMD2<Float>, _ reach: Float, _ chance: Float, _ r: Realm) { var all: [BodyID] = []; r.people.near(p, reach) { b in if b.id != id, !b.isDead, let s = r.souls[b.id], !isBeast(s), liking(id, b.id, r) < 0.4 { all.append(b.id) }; return true }; for x in all where r.dice.roll() < chance * (r.has(x, "strongminded") ? 0.1 : 1) { r.afflict(x, "mad", for: 25); r.feel(x, for: id, 0.3) } }
    private func deep(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) { if b.mode == .leave { if r.time > b.until || r.land.index(p).map({ r.land[$0].soil == .deep }) ?? true { gone(id, &b, "The Deep One went down again. The wells are quiet.", r) } else { _ = move(id, p, b.at, r) }; return }
        if r.time >= b.next { b.next = r.time + Realm.duration(2); madden(id, p, 14, 0.15, r); crush(id, p, 3, 40, 0.1, r); for i in r.land.under(p, Brush(radius: 7, shape: .spray), salt: r.steps) where !r.land[i].isBarred { r.land.edit(i) { $0.water = UInt8(min(200, Int($0.water) + 45)); $0.fire = 0; if !$0.soil.isSea, !$0.isBuilt, r.dice.roll() < 0.2 { $0.biome = .abyssShore; $0.growth = .none } } }
            if census["tidespawn"] ?? 0 < 12, r.dice.roll() < 0.4, let x = r.create("tidespawn", at: about(p, 4, r)) { r.tell(Tiding(.hatched, x, by: id, at: p)) }
            // Somebody hears their name from the water.
            if r.dice.roll() < 0.25, let x = nearest(id, 16, r, { _, s in !isBeast(s) }) { lures[x] = p; r.afflict(x, "lured", for: 8); go(x, p, r) }; if let i = r.land.index(p), r.land[i].blood > 0 { r.land.edit(i) { $0.blood = 0 }; b.hoard += 1 } }
        if r.time - b.since > Realm.year * 1.5 || (r.people.being(id)?.health ?? 1) < 0.25 { submerge(p, &b, r); return }
        if let x = b.prey, r.isAlive(x), let q = r.place(x), simd_distance(p, q) < 8, r.time >= b.shot { b.shot = r.time + Realm.duration(2); r.harm(x, 50, .crush, by: id); return }
        if r.time > b.until || move(id, p, b.at, r) { b.until = r.time + 14; b.at = tile(near: p, 22, r, tries: 40, beyond: 4) { isWet($0) ? 1 + $0[.blood] * 3 : 0 }.map { r.land.middle($0) } ?? p } }
    private func king(_ id: BodyID, _ p: SIMD2<Float>, _ b: inout Beast, _ r: Realm) { if b.mode == .leave { gone(id, &b, "At daybreak the Yellow King had left his seat.", r); return }; if r.isNight { b.runs = 1 } else if b.runs == 1, r.time - b.since > 20 { b.mode = .leave; return } else if r.time - b.since > Realm.year * 3 { b.mode = .leave; return }
        if r.time >= b.next { b.next = r.time + Realm.duration(2); madden(id, p, 9, 0.2, r); for i in r.land.under(p, Brush(radius: 2, shape: .spray), salt: r.steps) where !r.land[i].isBuilt && !r.land[i].soil.isSea { r.land.edit(i) { $0.biome = .carcosa } }; if census["courtier"] ?? 0 < 6, r.dice.roll() < 0.4 { r.create("courtier", at: about(p, 3, r)) } }
        // Whoever struck him takes a part in the play.
        if let x = b.prey { b.prey = nil; if r.isAlive(x), let s = r.souls[x], Creature.of[s.species]?.e.tags.contains(.person) ?? false, !r.has(x, "strongminded"), r.hasRoom(for: Lore.species["courtier"]!), r.dice.roll() < 0.5 { r.turn(x, into: "courtier", by: id); r.record("The Yellow King turned \(s.displayName) into a courtier.", 0xF3CF55, at: p, in: .horrors, of: .being(x)) } }
        if r.time > b.until || move(id, p, b.at, near: 3, r) { b.until = r.time + 20; b.at = villages(r).min { simd_distance($0.middle, p) < simd_distance($1.middle, p) }.map { simd_distance($0.middle, p) > 5 ? $0.middle : about($0.middle, 9, r) } ?? away(p, 15, r) } }

    // MARK: Struck, felled, called

    func struck(_ id: BodyID, _ by: BodyID, _ amount: Float, _ r: Realm) { guard var b = beasts[id], beasts[by] == nil || r.souls[id]?.species != "golem" else { return }; let kind = r.souls[id]?.species ?? ""; switch kind {
        case "wyrm", "greatWyrm": guard b.runs <= 0, b.mode != .strafe else { return }; b.prey = by; b.village = r.souls[by]?[.village] ?? 0; b.runs = 4 + r.dice.below(9); b.breath = max(b.breath, 0.8); b.mode = .chase; b.until = r.time; b.at = r.place(id) ?? b.at; r.record(r.groups[b.village].map { "A dragon flew after its attacker from \($0.name)." } ?? "A dragon began chasing \(r.souls[by]?.displayName ?? "its attacker").", 0xE0603A, at: r.place(by), in: .disasters, of: .being(id))
        case "saucer": if r.dice.roll() < 0.5 { b.prey = by; b.mode = .chase; b.until = r.time + 10 } else { b.mode = .roam; b.runs = 0; b.at = away(r.place(id) ?? .zero, 40, r); b.until = r.time + 7 }
        case "kaiju", "golem": b.prey = by; b.mode = .chase; b.until = r.time + 15
        case "giantCrab": b.prey = by; b.until = r.time + 10
        case "deepOne", "yellowKing": b.prey = by
        default: break }; if beasts[id]?.mode != b.mode { r.renew(id) }; beasts[id] = b }
    /// What a giant leaves behind. The bang is told, and whoever deals in bangs carries it out.
    func fell(_ id: BodyID, _ s: Soul, _ t: Tiding, _ r: Realm) { guard var b = beasts.removeValue(forKey: id) else { return }; let p = r.place(id) ?? b.at; release(&b, p, r); let name = Creature.of[s.species]?.e.name ?? ""; r.record("\(name) was slain." + (t.other.flatMap { r.souls[$0]?.name }.map { $0.isEmpty ? "" : " \($0) says it was easy." } ?? ""), 0xF3CF55, at: p, in: .disasters)
        func bang(_ harm: Float, _ reach: Float) { var x = Tiding(.blast, id, by: t.other, at: p, amount: harm); x.radius = reach; r.tell(x) }
        switch s.species { case "saucer": bang(120, 4); for i in r.land.under(p, Brush(radius: 2)) where !r.land[i].soil.isSea { r.land.edit(i) { $0.cover = $0.isBuilt ? $0.cover : .slag } }; for _ in 0...r.dice.below(3) { if let x = r.create("alien", at: about(p, 2, r)) { r.afflict(x, "stunned", for: 3) } }
        case "giantCrab": bang(160, 5); for _ in 0..<4 { r.create("crab", at: about(p, 3, r), shape: { $0.traits.insert("fireproof") }) }
        case "giftbot": bang(90, 4); for _ in 0..<6 { drop(about(p, 4, r), r) }
        case "kaiju": for i in r.land.under(p, Brush(radius: 4)) where !r.land[i].soil.isSea { r.land.edit(i) { $0.heat = 90; $0.fire = 60 } }
        case "wyrm", "greatWyrm": for i in r.land.under(p, Brush(radius: 2)) where r.land[i].isOpen { r.land.edit(i) { let isGold = b.hoard > 10 && r.dice.roll() < 0.3; $0.growth = isGold ? .gold : .bones; $0.stage = isGold ? 120 : 60 } }
        case "deepOne": for i in r.land.under(p, Brush(radius: 6)) { r.land.edit(i) { $0.water = max($0.water, 150) } }
        case "yellowKing": var all: [BodyID] = []; r.people.near(p, 25) { x in all.append(x.id); return true }; for x in all { r.cure(x, "mad") }
        default: break } }
    /// Brings one in from where its kind comes from.
    @discardableResult func summon(_ kind: String, _ r: Realm) -> BodyID? { let n = r.land.tiles.count; var at: Int?; for _ in 0..<80 { let i = r.dice.below(n), t = r.land[i], x = i % r.land.width, y = i / r.land.width, isEdge = x < 6 || y < 6 || x > r.land.width - 7 || y > r.land.depth - 7; let fits: Bool = switch kind { case "golem": t.biome == .mosswood; case "deepOne": t.biome == .abyssShore || t.soil == .shallows; case "yellowKing": t.biome == .carcosa || r.age == .yellowSign; default: isEdge }; if fits, !t.isBuilt { at = i; break } }
        guard let at, let id = r.create(kind, at: r.land.middle(at)) else { return nil }; enrol(id, r.souls[id]!, r); let p = r.place(id); r.tell(Tiding(.discovered, id, at: p, word: kind)); r.record(["kaiju": "A kaiju came ashore in search of warmth.", "golem": "A moss golem woke up and went for a walk.", "wyrm": "A dragon has come to see what is warm here.", "deepOne": "The Deep One surfaced. The wells began to talk.", "yellowKing": "The Yellow King arrived to hold court.", "saucer": "A flying saucer arrived to count the roofs."][kind] ?? "\(Creature.of[kind]!.e.name) is here.", 0xE0603A, at: p, in: .disasters, of: .being(id)); return id }
}
