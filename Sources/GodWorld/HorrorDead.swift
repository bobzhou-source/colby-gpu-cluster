import Foundation
import simd
import VoxelEngine
import WorldSim

extension HorrorDomain {
    static let lesser: Set<String> = ["zombie", "runner", "glitched", "skeleton", "mummy", "ghoul"]
    static let eaters: Set<String> = ["zombie", "runner", "glitched"]
    static let stages = ["Mindless", "Wary", "Cunning", "Thinking"]
    static let lessons = ["Straight through the fire.", "Has learnt about fire.", "Has learnt about doors.", "Remembers a name. The others listen."]

    // The post and the oath outlast a save. Experience, kills and practice belong to the soul.
    struct Risen: Codable {
        var post: SIMD2<Float>, since: Double, oldKills = 0, stage = 0
        var master, leader, foe: BodyID?
        var noise, turn: SIMD2<Float>?
        var bell: Ref?, lastSeen: SIMD2<Float>?, tasted: Int?
        var wounded = false
    }
    func rise(_ id: BodyID, _ p: SIMD2<Float>, by other: BodyID?, was s: Soul, _ r: Realm) {
        risen[id] = Risen(post: p, since: r.years, oldKills: s.kills)
        if s.office == "captain" { r.part(BodyDomain.self).teach(id, .warfare, r) }
        if let other { bind(id, to: other, at: p, r) }
        if let k = r.souls[id]?.species, Self.eaters.contains(k) { r.souls[id]![.food] = 0.3 }
    }
    func bind(_ id: BodyID, to lord: BodyID, at p: SIMD2<Float>, _ r: Realm) {
        guard lord != id, r.isAlive(lord) else { return }
        risen[id, default: Risen(post: p, since: r.years)].master = lord
        risen[id]?.leader = nil; risen[id]?.foe = nil
        r.feel(id, for: lord, 1); r.cheer(id, 0, "I know that voice. I must stand by it.")
    }
    /// How many stand by this voice, wherever they are.
    func band(of lord: BodyID) -> Int { risen.values.reduce(0) { $0 + ($1.master == lord ? 1 : 0) } }
    /// Somebody the chronicle has a line for: with a name, or one you touched or marked, or at the head of something.
    private func isSomebody(_ id: BodyID, _ r: Realm) -> Bool {
        guard let s = r.souls[id] else { return false }
        return !s.name.isEmpty || s.isFavourite || s.isTouched || GroupKind.allCases.contains { r.groups[s[$0]]?.leader == id }
    }
    func tidyDead(_ r: Realm) {
        for id in risen.keys.sorted() where !r.isAlive(id) || !Self.lesser.contains(r.souls[id]!.species) { risen[id] = nil }
        for id in alarms.keys.sorted() where !r.isAlive(id) || !r.has(status: "nightwatch", id) { alarms[id] = nil }
    }
    func news(_ t: Tiding, _ r: Realm) {
        switch t.event {
        case .died:
            guard let id = t.who else { return }; risen[id] = nil
            var count = 0
            for x in risen.keys.filter({ risen[$0]?.master == id }).sorted() {
                risen[x]?.master = nil; risen[x]?.foe = nil; if risen[x] != nil { risen[x]!.post = r.place(x) ?? .zero }; count += 1
                r.cheer(x, 0.3, "The voice has stopped. Where shall I go?")
            }
            if count > 0, isSomebody(id, r) { r.record("With \(r.say(id)) gone, \(count == 1 ? "one of the dead is" : "\(count) of the dead are") free.", 0xBFD8FF, at: t.at, in: .horrors) }
        case .hurt:
            guard let id = t.who, t.amount > 0, r.isAlive(id) else { return }
            if var d = risen[id] {
                // Two who stand by the same voice do not fall out over an elbow.
                if let by = t.other, by != d.master, by != id, d.master == nil || risen[by]?.master != d.master { d.foe = by }
                if t.amount > 0.06, t.cause != .hunger { d.wounded = true }
                risen[id] = d
            }
            if let by = t.other, let p = t.at, r.isAlive(by), r.has(id, tag: .mage) {
                r.people.near(p, 9) { b in if self.risen[b.id]?.master == id && by != b.id && self.risen[by]?.master != id { self.risen[b.id]?.foe = by }; return true }
            }
        case .hunted:
            guard let hunter = t.other, let victim = t.who, let s = r.souls[victim], let p = r.place(victim),
                  let kind = r.souls[hunter]?.species, Self.eaters.contains(kind) else { return }
            let village = s[.village] == 0 ? r.owner(at: p) : s[.village]
            guard village != 0 || !veins.isEmpty else { return }
            for (x, _) in r.around(p, 6) where r.isAlive(x) {
                guard let neighbour = r.souls[x] else { continue }
                if veins[x] != nil, r.isNight, alarms[x] == nil { courtWatch(x, neighbour, r) }
                guard village != 0 else { continue }
                if neighbour.species == "dog", !r.has(status: "angry", x) {
                    r.part(LifeDomain.self).grudge(x, hunter, r)
                } else if neighbour[.village] == village, !isNightKin(x, r),
                          !r.has(status: "hushedhouse", x), !neighbour.traits.contains("brave"),
                          r.stats(x)[.wits] >= 5 || dread(of: village) > 1 {
                    r.afflict(x, "hushedhouse", for: Realm.month * 2)
                    r.cure(x, "singing"); r.cheer(x, -0.05, "Shh. They follow the noise.")
                }
            }
        case .blast, .struck, .battle, .feasted, .built:
            if let p = t.at { call(at: p, within: t.event == .blast ? 30 : 14, r) }
        case .killed:
            if let by = t.other, let p = t.at, (risen[by]?.stage ?? 0) >= 2 { call(at: p, within: 16, r) }
        default: break
        }
    }
    func ringBell(_ n: Ref, at p: SIMD2<Float>, _ r: Realm) {
        guard !risen.isEmpty else { return }
        for (id, _) in r.around(p, 16) {
            guard let d = risen[id], d.stage < 2, d.master == nil, let s = r.souls[id],
                  Self.eaters.contains(s.species), d.stage == 0 || s[.food] < 0.65 else { continue }
            risen[id]?.bell = n; aim[id] = nil
            r.cheer(id, 0, "The dinner bell.")
        }
    }
    private func call(at p: SIMD2<Float>, within radius: Float, _ r: Realm) {
        r.people.near(p, radius) { b in
            if let d = self.risen[b.id], let s = r.souls[b.id], Self.eaters.contains(s.species), d.stage == 0 || s[.food] < 0.65 { self.risen[b.id]?.noise = p }
            return true
        }
    }
    func keepWatch(_ id: BodyID, _ s: Soul, _ r: Realm) {
        guard let p = r.place(id) else { return }
        var d = risen[id] ?? Risen(post: p, since: s.born)
        if let lord = d.master, !r.isAlive(lord) { d.master = nil }
        if d.master == nil, s.species != "mummy", s.species != "ghoul", many("lich", r) > 0,
           let lord = r.around(p, 9).first(where: { r.souls[$0.id]?.species == "lich" && r.isAlive($0.id) })?.id {
            risen[id] = d; bind(id, to: lord, at: p, r); d = risen[id]!
        }
        if d.wounded, (r.people.being(id)?.health ?? 0) > 0.5 { d.wounded = false; r.part(BodyDomain.self).teach(id, .wits, r) }
        let years = max(0, r.years - d.since), kills = max(0, s.kills - d.oldKills)
        let practice = min(4, Double(s.skills.w + s.skills.y * 0.5) + Double(s.level - 1) / 3 + Double(s.experience) / 50)
        let lessons = sqrt(years) + sqrt(Double(kills) * 2) + practice + Double(r.stats(id)[.wits] - 5) / 5
        let stage = s.traits.contains("dim") ? 0 : years >= 5 && kills >= 6 && lessons >= 8 ? 3 : years >= 2 && kills >= 2 && lessons >= 5 ? 2 : lessons >= 2.8 && (years >= 1 || kills > 0) ? 1 : 0
        if stage > d.stage {
            if isSomebody(id, r) { r.record("\(r.say(id)) is \(Self.stages[stage].lowercased()). \(Self.lessons[stage])", 0x9BD45A, at: p, in: .horrors, of: .being(id), as: .first("dead.\(stage)")) }
            r.tell(Tiding(.learned, id, at: p, word: Self.stages[stage])); r.cheer(id, 0.2, Self.lessons[stage])
            if stage == 3, s.items[.weapon] == nil, let i = r.land.index(p), let tool = r.items.keys.sorted().first(where: { k in
                guard let item = r.items[k], item.slot == .weapon, case let .ground(tile) = item.holder else { return false }; return tile == i
            }) { r.give(tool, to: id) }
        }
        if Self.eaters.contains(s.species) {
            if stage == 0, s.statuses["mindless"] == nil { r.afflict(id, "mindless", for: 0) }
            if stage > 0, s.statuses["mindless"] != nil { r.cure(id, "mindless") }
        }
        d.stage = stage; risen[id] = d
    }
    func deadLines(_ id: BodyID, _ s: Soul, _ r: Realm) -> [Page.Line] {
        guard veins[id] != nil || r.has(id, tag: .undead) else { return [] }
        let d = risen[id], stage = d?.stage ?? (veins[id] != nil || s.species == "lich" || s.species == "vampire" ? 3 : r.has(id, tag: .spirit) ? 2 : 0)
        var lines = [Page.Line("Wits", Self.stages[stage]), Page.Line("Now", s.task)]
        if let d {
            lines.append(Page.Line("Since rising", "\(Int(r.years - d.since)) years, \(s.kills - d.oldKills) kills"))
            lines.append(Page.Line("Lessons", s.traits.contains("dim") ? "Still pushes doors marked pull." : Self.lessons[stage]))
            if let lord = d.master ?? d.leader, r.isAlive(lord) { lines.append(Page.Line(d.master == nil ? "Following" : "Bound to", r.say(lord), link: .being(lord))) }
        }
        return lines
    }

    // A plank stops the body but not the racket. A stone wall stops the view as well.
    // Stop at the lip of a steep drop; there is no search for an alternative route.
    private func straight(_ p: SIMD2<Float>, _ q: SIMD2<Float>, sight: Bool, _ r: Realm) -> SIMD2<Float> {
        let delta = q - p, span = simd_length(delta)
        guard span > 0.01, let start = r.land.index(p) else { return q }
        let step = delta / span
        var last = p, previous = start
        for n in 1...Int(ceil(min(span, sight ? span : 2) * 4)) {
            let next = p + step * min(span, Float(n) / 4)
            guard let i = r.land.index(next) else { return last }
            if i != previous {
                let tile = r.land[i]
                if sight {
                    if tile.isBuilt || tile.isBarred && tile.cover != .wallGlass && tile.cover != .wallPlank { return last }
                } else if tile.isBarred || tile.isBuilt || tile.water > 110 || tile.soil.isSea || abs(Int(tile.rise) - Int(r.land[previous].rise)) > 3 { return last }
                previous = i
            }
            last = next
        }
        return q
    }
    private func shamble(_ id: BodyID, _ d: Risen, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        var prey, companion: BodyID?
        var best = Float.infinity, closest = Float.infinity
        // Blackout shortens sight, not the range of a nearby heartbeat.
        let heartbeat: Float = 6.5
        let radius = min(10, max(heartbeat, r.stats(id)[.sight]))
        let order = d.master.flatMap { aim[$0] ?? r.part(GiftsDomain.self).fights[$0]?.foe }
        let bell = d.bell.flatMap { r.structures[$0]?.middle }
        r.people.near(p, radius) { b in
            let v = b.id
            guard v != id, v != d.master, !b.isDead, !b.isIndoors, let x = r.souls[v] else { return true }
            let q = SIMD2(b.place.x, b.place.y), distance = simd_distance(q, p)
            if Self.eaters.contains(x.species) {
                if (distance, v) < (closest, companion ?? v) { closest = distance; companion = v }
                return true
            }
            guard self.meat(v, r) else { return true }
            let heard = r.has(v, tag: .loud) || v == order
            let blood = x.statuses["bleeding"] != nil, quiet = x.statuses["hushedhouse"] != nil
            let moving = simd_length_squared(b.velocity) > 0.04 || r.has(v, tag: .bright)
            if !heard && !blood {
                guard distance <= (quiet ? 2 : moving ? radius : heartbeat), distance <= 1.25 || !r.has(v, tag: .hidden),
                      self.straight(p, q, sight: true, r) == q else { return true }
            }
            let pull = distance - (v == order ? radius : distance <= 1.25 ? 2 : heard || blood ? 1 : 0)
            if (pull, v) < (best, prey ?? v) { best = pull; prey = v }
            return true
        }
        let following = companion.flatMap { risen[$0]?.stage == 3 ? $0 : nil }
        risen[id]?.leader = following
        if let bell, best > 2, simd_distance(p, bell) > 0.6 {
            walkDead(id, p, to: bell, r); r.souls[id]?.task = "Following the dinner bell"; return .going
        }
        // One mouthful. A living heartbeat at arm's length wins even over that.
        let gore = r.part(GoreDomain.self)
        if best > 2, let x = gore.nearest(p, within: prey == nil ? 4 : 1.1, {
            $0.rot < 0.35 && $0.meat > 0 && $0.body.map { self.meat($0, r) } == true
        }), let b = x.body, straight(p, x.at, sight: true, r) == x.at {
            if simd_distance(p, x.at) > 1.1 || straight(p, x.at, sight: false, r) != x.at {
                walkDead(id, p, to: x.at, r); r.souls[id]?.task = "Following fresh blood"; return .going
            }
            if d.tasted != x.id || prey == nil {
                risen[id]?.tasted = x.id; aim[id] = b; feed(id, on: x, body: b, at: p, r); return .going
            }
        }
        if let prey, let q = r.place(prey) {
            if aim[id] != prey { r.tell(Tiding(.hunted, prey, by: id, at: p)) }
            aim[id] = prey; risen[id]?.noise = q; task(id, "Going for \(r.say(prey))", r)
            if simd_distance(p, q) <= 1.25, straight(p, q, sight: false, r) == q { strike(id, prey, 1, .bite, r) }
            else { walkDead(id, p, to: q, r) }
            return .going
        }
        aim[id] = nil
        if let q = d.noise, simd_distance(p, q) > 0.7 {
            let next = straight(p, q, sight: false, r)
            if simd_distance(p, next) > 0.1 { walkDead(id, p, to: q, r); r.souls[id]?.task = "Following a sound"; return .going }
        }
        risen[id]?.noise = nil
        if let companion, closest > 1.5, let q = r.place(companion) {
            walkDead(id, p, to: q, r); r.souls[id]?.task = "Following the shuffle"; return .going
        }
        return drift(id, p, r)
    }
    private func feed(_ id: BodyID, on x: GoreDomain.Remain, body: BodyID, at p: SIMD2<Float>, _ r: Realm) {
        task(id, "Eating \(r.say(body))", r); r.people.order(id, .feed(body))
        let bite = min(0.25, x.meat)
        if x.meat == 1, x.isPerson || r.stats(body)[.wits] > 7 { r.part(BodyDomain.self).teach(id, .wits, r) }
        r.part(GoreDomain.self).devour(x.id, bite, r); r.souls[id]?[.food] += bite * 0.8
        r.tell(Tiding(.ate, id, by: body, at: p, word: "carrion"))
    }
    // Test the short stretch the feet will actually cross. Keep a side until clear of the obstacle.
    private func walkDead(_ id: BodyID, _ p: SIMD2<Float>, to target: SIMD2<Float>, run: Bool = true, _ r: Realm) {
        if risen[id]?.stage == 0, let species = r.souls[id]?.species, Self.eaters.contains(species) {
            // .go asks the crowd for a path around a blockage. Steer instead:
            // the body still collides and slides, but never plans a detour.
            // Never cover more than the checked stretch in one ten-tick decision.
            let delta = straight(p, target, sight: false, r) - p
            let seconds = Float(Realm.seconds(10.0 / 30))
            let scale = max(1, simd_length(delta) / (run ? 2 : 0.5))
            r.people.order(id, .steer(delta / (scale * seconds)))
            return
        }
        var goal = risen[id]?.stage == 0 ? straight(p, target, sight: false, r) : target
        if let d = risen[id], d.stage > 0, simd_distance(p, target) > 0.1 {
            func clear(_ q: SIMD2<Float>) -> Bool {
                let span = simd_distance(p, q), step = (q - p) / max(span, 0.01)
                for n in 1...max(1, Int(ceil(min(span, 3) * 4))) {
                    guard let i = r.land.index(p + step * min(span, Float(n) / 4)) else { return false }; let t = r.land[i]
                    if t.fire > 0 || t.water > 80 || t.soil.isSea || t.isBarred || t.isBuilt || t.heat > 65 { return false }
                    if let start = r.land.index(p), abs(Int(t.rise) - Int(r.land[start].rise)) > 3 { return false }
                }
                return true
            }
            if let turn = d.turn, simd_distance(p, turn) > 0.3, clear(turn) { goal = turn }
            else {
                risen[id]?.turn = nil
                if !clear(target) {
                    let f = simd_normalize(target - p), side = SIMD2(-f.y, f.x)
                    let choices = [p + side * 1.6, p - side * 1.6, p - f]
                    guard let turn = choices.first(where: clear) else { r.people.order(id, .stay); return }
                    goal = turn; risen[id]?.turn = turn; r.souls[id]?.task = "Going round danger"
                }
            }
        }
        r.people.order(id, .go(SIMD3(goal, 0), run: run))
    }
    private func meat(_ id: BodyID, _ r: Realm) -> Bool {
        // A stone club or a plant-fibre coat does not change what is underneath.
        guard !r.held.contains(id), let s = r.souls[id], !s.isEgg, !s.traits.contains("vampirism"),
              let tags = Lore.find(.species, s.species)?.tags, !r.has(status: "petrified", id) else { return false }
        return tags.contains(.living) && !tags.meets([.machine, .mechanical, .stone, .plant, .spirit, .undead, .rotten]) && (tags.meets([.person, .beast, .meat, .fish]) || Lore.species[s.species]?.drops[.meat] != nil)
    }
    func fightOverBody(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit? {
        let ghoul = r.souls[id]?.species == "ghoul"
        guard let x = r.part(GoreDomain.self).nearest(p, within: 2, { $0.meat > 0 && $0.rot < 0.35 && $0.body.map { !r.held.contains($0) } == true }),
              let rival = r.around(x.at, 2).first(where: { other, _ in
                  guard let s = r.souls[other], r.isAlive(other) else { return false }
                  return ghoul ? Self.eaters.contains(s.species) && (risen[other]?.stage == 0 || s[.food] < 0.65) : s.species == "ghoul"
              })?.id else { return nil }
        if (r.souls[id]?.feelings[rival] ?? 0) >= 0 { r.feel(id, for: rival, -1); r.feel(rival, for: id, -1); r.record("\(r.say(id)) and \(r.souls[rival]?.called ?? "another ghoul") became enemies over a meal.", 0x9BD45A, at: p, in: .horrors) }
        return fight(id, p, rival, "Quarrelling over supper", r)
    }
    private func fight(_ id: BodyID, _ p: SIMD2<Float>, _ foe: BodyID, _ task: String, _ r: Realm) -> Pursuit {
        guard let q = r.place(foe) else { return .done }; r.souls[id]?.task = task
        if simd_distance(p, q) > 1.3 { walkDead(id, p, to: q, r) } else { strike(id, foe, 1, .claw, r) }; return .going
    }
    private func task(_ id: BodyID, _ words: String, _ r: Realm) { r.souls[id]?.task = words }
    func nightShift(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard let s = r.souls[id], Self.lesser.contains(s.species) else { return .done }
        if risen[id] == nil { keepWatch(id, s, r) }; guard let d = risen[id] else { return .failed }
        let eater = Self.eaters.contains(s.species), hungry = eater && s[.food] < 0.65
        if eater && d.stage == 0 { return shamble(id, d, p, r) }
        if let foe = d.foe, r.isAlive(foe), let q = r.place(foe), simd_distance(p, q) < 7 {
            if d.stage > 0 && (r.people.being(id)?.health ?? 1) < 0.3 || r.has(status: "afraid", id) {
                r.souls[id]?.task = "Retreating"; r.people.order(id, .flee(SIMD3(q, 0))); return .going
            }
            if !eater || meat(foe, r) && (d.master != nil || d.stage == 3) { return fight(id, p, foe, "Settling a score", r) }
        } else { risen[id]?.foe = nil }
        if let lord = d.master, r.isAlive(lord), let q = r.place(lord) {
            if simd_distance(p, q) > 2.5 { task(id, "Standing by \(r.say(lord))", r); walkDead(id, p, to: q, r); return .going }
            if let foe = aim[lord] ?? r.part(GiftsDomain.self).fights[lord]?.foe, foe != id, r.isAlive(foe), r.far(id, foe) < 6, risen[foe]?.master != lord { return fight(id, p, foe, "Guarding \(r.say(lord))", r) }
            if !hungry || s[.food] > 0.1 { r.people.order(id, .stay); task(id, "Guarding \(r.say(lord))", r); return .going }
        }
        if !eater {
            let home = r.structures[s.home]?.middle ?? d.post
            // By what it is, not by its entry in `risen`: whoever has only just got up has none yet, and one blow is enough for a feud.
            if let x = r.around(home, 4).first(where: { v, _ in v != id && r.isAlive(v) && (r.souls[v]?.species == "ghoul" || !r.has(v, tag: .undead) && r.has(v, tag: .thief)) }) { return fight(id, p, x.id, "Guarding the tomb", r) }
            if r.souls[id] != nil { r.souls[id]!.task = s.job.isEmpty ? "Keeping watch" : "Back on duty: \(s.job)" }
            if simd_distance(p, home) > 1.5 { walkDead(id, p, to: home, run: false, r) } else { r.people.order(id, .stay) }; return .going
        }
        guard hungry || (aim[id].map { !r.isAlive($0) } == true && s[.food] < 1) else { aim[id] = nil; risen[id]?.leader = nil; return drift(id, p, r) }
        if let dispute = fightOverBody(id, p, r) { return dispute }
        let gore = r.part(GoreDomain.self), sight = max(8, r.stats(id)[.sight] + 4)
        if let x = gore.nearest(p, within: sight, { $0.meat > 0 && $0.rot < 0.35 && $0.body.map { self.meat($0, r) } == true }), let b = x.body {
            aim[id] = b
            if simd_distance(p, x.at) > 1.1 { r.souls[id]?.task = "Following fresh blood"; walkDead(id, p, to: x.at, r); return .going }
            feed(id, on: x, body: b, at: p, r); return .going
        }
        if !hungry { aim[id] = nil; return drift(id, p, r) }
        if d.stage >= 2, !r.isNight, !isOvercast(r), s[.food] > 0.15 {
            r.people.order(id, .stay); r.souls[id]?.task = "Waiting for night"; aim[id] = nil; return .going
        }
        if let n = d.bell, let bell = r.structures[n]?.middle, d.stage < 2, simd_distance(p, bell) > 0.6 {
            walkDead(id, p, to: bell, r); r.souls[id]?.task = "Following the dinner bell"; return .going
        }
        let near = r.around(p, sight)
        if d.master == nil, let leader = near.first(where: { v, _ in
            guard let other = risen[v], other.stage == 3, other.master == nil, let k = r.souls[v]?.species else { return false }
            return Self.eaters.contains(k) && (d.stage < 3 || v < id) && r.isAlive(v)
        }) {
            risen[id]?.leader = leader.id
            if leader.far > 2, let q = r.place(leader.id) { walkDead(id, p, to: q, r); task(id, "Following \(r.say(leader.id))", r); return .going }
            if !r.isNight, !isOvercast(r), (r.souls[leader.id]?[.food] ?? 0) > 0.15 { task(id, "Waiting with \(r.say(leader.id))", r); r.people.order(id, .stay); return .going }
        } else { risen[id]?.leader = nil }
        var prey: BodyID?, cost = Float.infinity, hosts = 0
        for (v, distance) in near where v != id && v != d.master && r.isAlive(v) && meat(v, r) {
            guard let x = r.souls[v], let b = r.people.being(v), !b.isIndoors else { continue }
            if r.has(v, tag: .person) { if r.isLaw("life.peace") { continue }; hosts += 1 }
            var n = distance - x[.warmth] - (r.has(v, tag: .loud) ? 3 : 0) - (x.statuses["bleeding"] != nil ? 5 : 0)
            if x.statuses["hushedhouse"] != nil, distance > 3, x.statuses["bleeding"] == nil { continue }
            if d.stage > 0, r.has(v, tag: .bright) { n += sight; if s[.food] > 0.15 { continue } }
            if d.stage >= 2 { n += Float(company(v, r)) * 2 - (1 - b.health) * 6 }
            if d.stage == 3 && !r.has(v, tag: .person) { n -= 5 }
            if let leader = risen[id]?.leader, aim[leader] == v { n -= sight }
            if n < cost { cost = n; prey = v }
        }
        if d.stage == 3, hosts <= 2, let v = prey, r.has(v, tag: .person), s[.food] > 0.15 { prey = nil }

        if let prey, aim[id] != prey { r.tell(Tiding(.hunted, prey, by: id, at: p)) }
        aim[id] = prey
        if let prey, let q = r.place(prey) {
            risen[id]?.lastSeen = q; task(id, "Hunting \(r.say(prey))", r)
            if simd_distance(p, q) > 1.25 { walkDead(id, p, to: q, r) }
            else { strike(id, prey, 1, .bite, r) }
            return .going
        }
        if let q = d.lastSeen {
            if simd_distance(p, q) > 1 { walkDead(id, p, to: q, r); r.souls[id]?.task = "Searching the last hiding place"; return .going }
            risen[id]?.lastSeen = nil
        }
        if d.stage >= 2, tryDoor(id, p, r) { return .going }
        if let q = d.noise, simd_distance(p, q) > 1 { r.souls[id]?.task = "Following the noise"; walkDead(id, p, to: q, r); return .going }
        risen[id]?.noise = nil; return drift(id, p, r)
    }
    private func drift(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        if let q = spot[id], simd_distance(p, q) > 0.6 { walkDead(id, p, to: q, run: false, r); return .going }
        let q = p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 10
        spot[id] = r.land.index(q) == nil ? nil : q; r.souls[id]?.task = "Wandering"; r.people.order(id, .stay); return .going
    }
    private func tryDoor(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Bool {
        let towns = r.part(TownsDomain.self)
        guard let house = towns.occupants.keys.filter({ k in
            guard let x = r.structures[k], simd_distance(x.middle, p) < 7 else { return false }
            return towns.occupants[k]?.contains { r.isAlive($0) && meat($0, r) } == true
        }).min() else { return false }
        let door = towns.door(house, r)
        if simd_distance(door, p) > 1.2 { walkDead(id, p, to: door, r); r.souls[id]?.task = "Trying the back door"; return true }
        let inside = (towns.occupants[house] ?? []).sorted()
        if inside.count > 1 || inside.contains(where: { r.has($0, "hunter") || r.has($0, "brave") }) {
            r.souls[id]?.task = "Waiting outside a barred door"; r.people.order(id, .stay); return true
        }
        guard let victim = inside.first, !r.driven.contains(victim), !r.held.contains(victim) else { return false }
        towns.leave(victim, r); r.cure(victim, "asleep"); r.souls[victim]?.urge = ""
        r.cheer(victim, -0.2, "It turned the handle."); frighten(r.souls[victim]![.village], 1, at: door, r)
        return true
    }

    // A court shares both the watch and the cost of leaving tomorrow's donors alive.
    func reserved(_ v: BodyID, byAnotherThan id: BodyID, _ r: Realm) -> Bool {
        guard let g = r.souls[id]?[.circle], r.groups[g]?.text == "court" else { return false }
        return r.members[g]?.contains { $0 != id && aim[$0] == v && r.isAlive($0) } == true
    }
    func courtWatch(_ id: BodyID, _ s: Soul, _ r: Realm) {
        guard let p = r.place(id), r.groups[s[.circle]]?.text == "court", let court = r.members[s[.circle]] else { return }
        let near = r.around(p, 9)
        guard let foe = near.first(where: { v, _ in
            guard let other = r.souls[v], r.isAlive(v), other[.circle] != s[.circle] else { return false }
            return Self.eaters.contains(other.species) || other.species == "werewolf" ||
                (veins[v] != nil && other[.circle] != 0 && s[.blood] < 0.4 && r.regard(id, v) < 0)
        })?.id else { return }
        // A calf or a neighbour wearing garlic is still part of the larder. Do not
        // wait for somebody to be drinkable tonight before defending the ground.
        let home = r.groups[s[.circle]]!.middle
        guard simd_distance(p, home) < 9 || near.contains(where: { r.isAlive($0.id) && meat($0.id, r) }) else { return }
        for x in court where veins[x] != nil && r.isAlive(x) && r.far(x, id) < 18 {
            let warned = alarms[x] == foe
            alarms[x] = foe; r.afflict(x, "nightwatch", for: Realm.month)
            if r.has(status: "asleep", x) { r.cure(x, "asleep") }
            if !warned {
                r.feel(x, for: foe, -0.8); r.cheer(x, 0, "Something is after our supper.")
                r.tell(Tiding(.hunted, foe, by: x, at: p, word: "court"))
                // Break off feeding immediately if the intruder is already on top of us.
                if r.far(x, foe) <= 1.3, !r.driven.contains(x), !r.held.contains(x), let q = r.place(x) {
                    _ = defendCourt(x, q, r)
                }
            }
        }
    }
    func defendCourt(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.isNight, veins[id] != nil, let foe = alarms[id], r.isAlive(foe), r.far(id, foe) < 12,
              r.souls[id]?[.circle] != r.souls[foe]?[.circle], r.has(status: "nightwatch", id) else {
            alarms[id] = nil; r.cure(id, "nightwatch"); return .done
        }
        if let meal = aim.removeValue(forKey: id) { r.cure(meal, "held") }
        if let q = r.place(foe), simd_distance(p, q) <= 1.3 {
            r.people.order(id, .stay)
            if beats[id, default: 0] % 3 == 0 {
                let away = q - p
                r.people.launch(foe, SIMD3(away / max(0.1, simd_length(away)) * 3, 0.4))
            }
        }
        if r.far(id, foe) < 2, risen[foe]?.stage != 0 {
            r.afflict(foe, "afraid", for: Realm.month); risen[foe]?.foe = id
        }
        return fight(id, p, foe, "Protecting the larder", r)
    }
}
