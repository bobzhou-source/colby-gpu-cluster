import simd
import VoxelEngine
import WorldSim

/// Combat runs three times a second; other pursuits keep calendar time.
extension HorrorDomain {
    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let p = r.place(id), r.souls[id] != nil else { return .failed }; switch urge {
        case "horror.dead": return nightShift(id, p, r)
        case "horror.watch": return defendCourt(id, p, r)
        case "horror.stalk": return stalk(id, p, isWild: false, r)
        case "horror.frenzy": return stalk(id, p, isWild: true, r)
        case "horror.shelter": return shelter(id, p, r)
        case "horror.lurk": return lurk(id, p, r)
        case "horror.sip": return sip(id, p, r)
        case "horror.held": let still = held(id, r); r.people.order(id, .stay); return still ? .going : .done
        case "horror.answer": guard let v = voices[id], let q = r.place(v), r.has(status: "calledout", id) else { voices[id] = nil; return .done }; r.people.order(id, .go(SIMD3(q, 0), run: false)); return .going
        case "horror.serve": return serve(id, r)
        case "horror.moon": return moon(id, p, r)
        case "horror.pack": guard let w = r.around(p, 40).first(where: { $0.id != id && r.souls[$0.id]?.species == "werewolf" && r.isAlive($0.id) }) else { return .failed }; r.people.order(id, .follow(w.id)); return w.far < 2 ? .done : .going
        case "horror.prowl": return prowl(id, p, r)
        case "horror.lure": return lure(id, p, r)
        case "horror.impersonate": return befriend(id, p, r)
        case "horror.hunt": guard r.has(status: "onthehunt", id) else { return .done }; return hunt(id, p, r)
        case "horror.rite": return chant(id, p, r)
        case "horror.home": return homeward(id, p, r)
        case "horror.guard": return standGuard(id, p, r)
        case "horror.search": return search(id, p, r)
        case "horror.seek": return seek(id, p, r)
        case "horror.exile": return exile(id, p, r)
        case "horror.confide": return confide(id, p, r)
        case "horror.lockin": return lockIn(id, p, r)
        default: return .failed } }

    // MARK: Tools of the trade
    /// Goes for the best of those in sight and does `touch` when there. `score`: the lower the better, nil: not that one.
    func chase(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm, sight: Float, reach: Float = 1.1, patience: Int = 75, run: Bool = true, score: (BodyID) -> Float?, touch: (BodyID) -> Pursuit) -> Pursuit {
        if let v = aim[id], !r.isAlive(v) || r.people.being(v)?.isIndoors == true || r.far(id, v) > sight * 1.6 || score(v) == nil { aim[id] = nil }
        if aim[id] == nil { var best: (Float, BodyID)?; for (o, d) in r.around(p, sight) where o != id && r.isAlive(o) { if let n = score(o), best == nil || (n + d, o) < best! { best = (n + d, o) } }; aim[id] = best?.1; spot[id] = nil; tries[id] = 0 }
        guard let v = aim[id] else { return .failed }; if r.far(id, v) > reach { tries[id, default: 0] += 1; if tries[id]! > patience * Int(Realm.framesPerTick) { aim[id] = nil; return .failed }; if let q = r.place(v) { go(id, q, run: run, r) }; return .going }; return touch(v) }
    /// One blow a second. A second, independent attack order used to kill the prey
    /// between blows, so the hunter never ate or knew the hunt was over.
    @discardableResult func strike(_ id: BodyID, _ v: BodyID, _ times: Float, _ cause: Wound, _ r: Realm) -> Bool { r.people.order(id, .stay); beats[id, default: 0] += 1; guard beats[id]! % 3 == 1 else { return false }; r.harm(v, r.stats(id)[.damage] * times, cause, by: id); if cause == .bite, r.isAlive(v) { r.tell(Tiding(.bitten, v, by: id, at: r.place(v), amount: 0.05, cause: .bite)) }; return !r.isAlive(v) }
    func rest(_ id: BodyID, _ seconds: Double, _ r: Realm) -> Pursuit { calm[id] = r.time + seconds; aim[id] = nil; tries[id] = nil; return .done }
    /// Grown people who are out and are no friends of the night.
    func isPrey(_ v: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[v], s.isGrown, let b = r.build(v) else { return false }; return b.tags.contains(.person) && !b.tags.meets([.undead, .monster]) && veins[v] == nil }
    func company(_ v: BodyID, _ r: Realm) -> Int { guard let q = r.place(v) else { return 0 }; var n = 0
        r.people.near(q, 3.5) { b in
            if b.id != v, !b.isDead, r.isAlive(b.id), r.has(b.id, tag: .person) { n += 1 }
            return n < 8
        }
        return n }
    private func go(_ id: BodyID, _ q: SIMD2<Float>, run: Bool = false, _ r: Realm) { r.people.order(id, .go(SIMD3(q, 0), run: run)) }

    /// A cost in walking distance. An empty stomach discounts danger; experience
    /// makes wounds, witnesses and losing tomorrow's supper matter more.
    private struct Appetite {
        var people: Float = 0, livestock: Float = 0, privacy: Float = 0, weakness: Float = 0, winter: Float = 0, prudence: Float = 0
        static let goat = Appetite(livestock: 12, privacy: 1)
        static let insect = Appetite()
        static let wolf = Appetite(people: 2, livestock: 1, weakness: 2)
        static let ghoul = Appetite(privacy: 3, weakness: 8)
        static let wendigo = Appetite(people: -5, winter: 6)
        static let sorcerer = Appetite(privacy: 2, weakness: 6)
    }
    private func scent(_ id: BodyID, _ v: BodyID, _ taste: Appetite, _ r: Realm) -> Float? {
        guard let prey = r.souls[v], let hunter = r.souls[id] else { return nil }
        let human = r.has(v, tag: .person), sleeping = prey.statuses["asleep"] != nil
        var cost = human ? taste.people : 0
        if taste.livestock != 0, ["hen", "sheep", "cow", "goat", "buffalo", "alpaca", "rabbit"].contains(prey.species) { cost -= taste.livestock }
        if taste.winter != 0 { cost -= taste.winter * (2 - prey[.warmth] - prey[.food] + (prey.traits.contains("cannibal") ? 1 : 0)) }
        if taste.weakness != 0 { cost -= taste.weakness * (1 - (r.people.being(v)?.health ?? 1)) }
        if taste.privacy > 0 {
            let hunger = veins[id] == nil ? hunter[.food] : hunter[.blood]
            if aim[id] != v { cost += taste.privacy * (0.5 + hunger) * Float(company(v, r)) }
            if sleeping { cost -= taste.privacy }; if prey.traits.contains("hunter") { cost += 3 * taste.privacy }
        }
        if taste.prudence > 0 {
            let known = bites[v]?.by == id, hurt = (r.people.being(v)?.health ?? 0) < 0.65
            if aim[id] != v, hurt || (known || taste.prudence >= 1) && prey.statuses["pale"] != nil { return nil }
            if human {
                let town = prey[.village], supply = town == 0 ? people(r) : r.members[town]?.count ?? 0
                if supply < 6 { cost += 24 * taste.prudence }
                if supply <= 2 && taste.prudence >= 1 { return nil }
                if town != hunter[.village] || hunter.feelings[v] == nil && hunter.friend != v { cost -= 4 }
                if hunter.lover == v { cost += 30 }; if prey.statuses["enthralled"] != nil { cost -= 9 }
                if known { cost += 4 * taste.prudence }
                if (suspects[id] ?? 0) >= 1 || (dread[town] ?? 0) >= 2 { return nil }
            }
        }
        return cost
    }
    // A court has to live off its own valley. The villagers who are pale,
    // still children or already at court cannot feed a new mouth.
    func canFeedCourt(_ victim: BodyID, by sire: BodyID, _ r: Realm) -> Bool {
        guard let town = r.souls[victim]?[.village], town != 0 else { return people(r) > (veins.count + 1) * 3 }
        var mouths = 1, hosts = 0
        for id in r.members[town] ?? [] where id != victim && r.isAlive(id) {
            if veins[id] != nil { mouths += 1 }
            else if r.souls[id]?.isGrown == true && !r.has(status: "pale", id) && hasBlood(id, r) { hosts += 1 }
        }
        if r.souls[sire]?[.village] != town { mouths += 1 }
        return hosts >= 3 * mouths
    }
    private func contest(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Bool {
        guard veins.count > 1, let s = r.souls[id], s[.village] != 0 else { return false }
        for (other, _) in r.around(p, 5, most: 16) where other != id && veins[other] != nil && r.isAlive(other) {
            guard let rival = r.souls[other], rival[.village] != s[.village], (s[.circle] == 0 || s[.circle] != rival[.circle]), r.owner(at: p) == s[.village] else { continue }
            if (r.regard(id, other)) >= 0 { r.record("\(r.say(id)) warned \(r.say(other)) away from the village.", 0xA3161C, at: p, in: .horrors, of: .being(id)) }
            r.feel(id, for: other, -0.5); r.feel(other, for: id, -0.5); r.afflict(other, "afraid", for: 4)
            return true
        }
        return false
    }

    // MARK: Blood
    private func hasBlood(_ v: BodyID, _ r: Realm) -> Bool { guard !r.held.contains(v), let b = r.build(v), let i = r.place(v).flatMap(r.land.index) else { return false }; return b.tags.contains(.living) && !b.tags.meets([.undead, .garlic, .holy, .plant, .mechanical, .machine, .stone, .tiny]) && veins[v] == nil && r.souls[v]!.isGrown && r.land[i].biome != .clovehill && r.souls[v]!.species != "werewolf" }
    private func stalk(_ id: BodyID, _ p: SIMD2<Float>, isWild: Bool, _ r: Realm) -> Pursuit { guard let vein = veins[id], let s = r.souls[id] else { return .failed }
        let young = r.years - vein.made < 5, desperate = s[.blood] < 0.12 || (isWild && young)
        let cruel = desperate || r.isBloodMoon || r.has(id, tag: .cruel)
        let taste = Appetite(people: -12, privacy: cruel ? 0 : 5, prudence: cruel ? 0 : young ? 0.65 : 1)
        if s[.blood] >= 0.97, !cruel { if let v = aim[id] { return sated(id, v, r) }; return .done }; if buried.remove(id) != nil { r.people.hide(id, false) }
        // A neighbour opens the door, and that is all it takes.
        if aim[id] == nil, !desperate, contest(id, p, r) { return .done }
        if aim[id] == nil, !cruel, let guest = invited(id, r), let cost = scent(id, guest, taste, r), cost < 0 { return drink(id, guest, cruel: false, indoors: true, r) }
        let found = chase(id, p, r, sight: 18) { v in guard hasBlood(v, r), !reserved(v, byAnotherThan: id, r) else { return nil }; if r.has(v, tag: .wolfish), !isWild { return nil }
            return scent(id, v, taste, r)
        } touch: { drink(id, $0, cruel: cruel, indoors: false, r) }
        if found == .failed { if r.take(.blood, 1, from: s[.village]) { r.souls[id]![.blood] += 0.5; r.cheer(id, -0.02, "From a bottle. How modern."); return .done }; if isWild, let v = r.around(p, 8).first(where: { $0.id != id && hasBlood($0.id, r) }) { aim[id] = v.id; return .going } }
        else if found == .going, let v = aim[id] { let d = r.far(id, v); if d < 6, s.species != "vampire", s.species != "bat" { r.turn(id, into: "vampire", forSeconds: 14); suspect(id, 0.12, at: p, r) } else if d > 11, s.species != "bat", let bat = Lore.species["bat"], r.hasRoom(for: bat), r.dice.roll() < 0.05 { r.turn(id, into: "bat", forSeconds: 6) } }
        return found }
    /// Someone who likes it, alone at home, in the same place.
    private func invited(_ id: BodyID, _ r: Realm) -> BodyID? { guard r.dice.roll() < 0.1 else { return nil }; for (o, f) in r.souls[id]!.feelings.filter({ $0.value > 0.1 }).sorted(by: { $0.key < $1.key }) where f > 0.1 { if r.isAlive(o), (r.souls[o]!.feelings[id] ?? 0) > 0.2, hasBlood(o, r), r.people.being(o)?.isIndoors == true, r.far(id, o) < 4 { return o } }; return nil }
    private func drink(_ id: BodyID, _ v: BodyID, cruel: Bool, indoors: Bool, _ r: Realm) -> Pursuit { if !indoors { r.afflict(v, "held", for: 2); r.people.order(id, .drink(v)) }; let health = max(1, r.stats(v)[.health]); let left = (r.people.being(v)?.health ?? 0) * health
        let unseen = indoors || r.has(status: "asleep", v) || r.has(status: "enthralled", v)
        // A measured sip is one injury, not ten separate punches and ten grudges.
        // Leave enough blood to recover; a witness, not the victim's pulse, identifies the culprit.
        if !cruel {
            let portion = min(1 - (r.souls[id]?[.blood] ?? 1), max(0, left / health - 0.65) * (0.08 / 0.03))
            guard portion > 0 else { r.cure(v, "held"); aim[id] = nil; return .failed }
            if !indoors { suspect(id, portion * 0.4, at: r.place(id)!, r) }
            r.harm(v, health * portion * (0.03 / 0.08), .drained, by: unseen ? nil : id)
            r.souls[id]?[.blood] += portion; r.mend(id, 2)
            return sated(id, v, unseen: unseen, r)
        }
        if !indoors { r.changes.show(.drink, id, r, other: v) }
        beats[id, default: 0] += 1; r.souls[id]![.blood] += 0.08; r.mend(id, 2); suspect(id, 0.25, at: r.place(id)!, r)
        // A sip leaves it standing, more or less. Only the starved, the cruel and the red moon go to the end.
        if r.souls[id]![.blood] < 0.97 || r.dice.roll() < 0.9 { r.harm(v, health * 0.03, .drained, by: id); if !r.isAlive(v) { r.record("\(r.say(v)) died after \(r.souls[id]!.called) drank the last of their blood.", 0xA3161C, at: r.place(v), in: .horrors, of: .being(v)); return done(id, v, r) }; return .going }
        return sated(id, v, unseen: unseen, r) }
    private func sated(_ id: BodyID, _ v: BodyID, unseen: Bool = false, _ r: Realm) -> Pursuit {
        if veins[id]?.meals == 0 { r.record("\(r.say(id)) drank \(r.souls[v]?.called ?? "a victim")’s blood but spared their life.", 0xA3161C, at: r.place(v), in: .horrors, of: .being(id)) }
        r.remember(id, Memory(event: .drained, other: v, name: r.say(v), year: r.years, weight: 0.65)); bitten(v, by: id, r); r.part(GoreDomain.self).spill(r, at: r.place(v)!, 0.12, r.part(GoreDomain.self).juice(v, r)); return done(id, v, unseen: unseen, r) }
    /// A sleeper cannot say who it was. The fright comes in the morning, with the mirror.
    private func done(_ id: BodyID, _ v: BodyID, unseen: Bool = false, _ r: Realm) -> Pursuit { r.tell(Tiding(.drained, v, by: unseen ? nil : id, at: r.place(v))); if unseen { r.mend(id, 12); r.cheer(id, 0.3, "Lovely. Did not even snore.") } else { frighten(r.souls[v]![.village], 0.35, at: r.place(v)!, r) }; r.cure(v, "held"); r.afflict(id, "bloodied", for: 12); aim[id] = nil; r.people.order(id, nil); return .done }
    private func held(_ id: BodyID, _ r: Realm) -> Bool { ["held", "staked", "stillness", "petrified", "basketed", "snared"].contains { r.has(status: $0, id) } }
    /// Down into a cellar, or simply down.
    private func shelter(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { if r.isNight || isOvercast(r) || !r.has(id, "vampirism") || held(id, r) || r.has(status: "frozen", id) || r.has(status: "stunned", id) { if buried.remove(id) != nil { r.people.hide(id, false) }; r.people.order(id, nil); return .done }; if buried.contains(id) { r.souls[id]![.sleep] += 0.02; r.people.order(id, .sleep); return .going }; if r.people.being(id)?.isIndoors == true { r.people.order(id, .stay); r.souls[id]![.sleep] += 0.02; return .going }
        if let h = r.structures[r.souls[id]!.home], simd_distance(h.middle, p) < 16, r.has(status: "smouldering", id) == false || simd_distance(h.middle, p) < 5 { if simd_distance(h.middle, p) > simd_length(h.high - h.low) / 2 + 0.7 { go(id, h.middle, run: true, r); return .going } } else { r.people.order(id, .stay); tries[id, default: 0] += 1; if tries[id]! < 9 { return .going } }
        tries[id] = nil; r.people.hide(id, true); buried.insert(id); r.cure(id, "smouldering"); return .going }
    private func sip(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { guard r.diet(id).contains(.blood) else { return .failed }; let k = r.souls[id]!.species, isSmall = r.has(id, tag: .tiny)
        return chase(id, p, r, sight: 14) { v in guard hasBlood(v, r), r.souls[v]!.species != k, r.has(status: "stillness", v) == false else { return nil }; if k == "chupacabra", r.has(v, tag: .person) || r.has(v, tag: .monster) { return nil }
            if k == "leech", r.place(v).flatMap(r.land.index).map({ r.land[$0].water > 20 || r.land[$0].biome == .reedmarsh }) != true { return nil }
            return scent(id, v, k == "chupacabra" ? .goat : .insect, r)
        } touch: { v in r.people.order(id, .drink(v)); beats[id, default: 0] += 1; if !isSmall { r.afflict(v, "held", for: 1.5) }; r.harm(v, isSmall ? 0.6 : r.stats(v)[.health] * 0.05, .drained, by: id); r.souls[id]![.blood] += isSmall ? 0.12 : 0.07; guard r.souls[id]![.blood] >= 0.95 || !r.isAlive(v) else { return .going }; r.tell(Tiding(.drained, v, by: id, at: r.place(v))); if isSmall { if r.dice.roll() < 0.3 { r.afflict(v, "pale", for: 25) } } else { r.afflict(v, "pale", for: 80); if !r.isAlive(v) { frighten(r.owner(at: p), 0.5, at: p, r) } }; aim[id] = nil; return .done } }
    /// Fetches, carries, bares the neck.
    private func serve(_ id: BodyID, _ r: Realm) -> Pursuit { guard let lord = bites[id]?.by, r.isAlive(lord), veins[lord] != nil, r.far(id, lord) < 45 else { r.cure(id, "enthralled"); return .done }; if r.far(id, lord) > 2 { r.people.order(id, .follow(lord)); return .going }; r.souls[lord]!.money += min(2, r.souls[id]!.money); r.souls[id]!.money -= min(2, r.souls[id]!.money); return .done }

    // MARK: Full moon
    private func moon(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { guard r.souls[id]?.species == "werewolf" else { return .done }; if !r.isBloodMoon, (calm[id] ?? 0) > r.time, (work[id] ?? 0) >= 2 { return .failed }; let s = r.souls[id]!
        return chase(id, p, r, sight: 16) { v in if veins[v] != nil && (s.lover != v || r.isBloodMoon) { return -20 }; guard let b = r.build(v), b.tags.contains(.living), !b.tags.contains(.wolfish), !b.tags.contains(.tiny), r.souls[v]!.isGrown, !r.has(v, "lycanthropy") else { return nil }; if s.lover == v, !r.isBloodMoon { return nil }; return scent(id, v, .wolf, r)
        } touch: { v in guard strike(id, v, 1, .bite, r) else { return .going }; if r.isNight { r.people.order(id, .feed(v)) }; r.remember(id, Memory(event: .killed, other: v, name: r.say(v), year: r.years, weight: 0.8)); aim[id] = nil; work[id, default: 0] += 1; if work[id]! >= 2 { calm[id] = r.time + 100 }; return .done } }

    // MARK: The others
    /// How long each has had enough after a deed. This is what keeps the world alive.
    private static let pause: [String: Double] = ["wendigo": 26, "ghoul": 30, "shapeshifter": 40, "hoppingVampire": 45, "foxSpirit": 60, "headlessRider": 70, "fleshGolem": 40, "lich": 45, "scarecrow": 60, "hag": 30, "yeti": 40, "kraken": 45, "gorgon": 30, "mothman": 30, "krampus": 8, "wraith": 5, "plagueDoctor": 25]
    private func prowl(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { let s = r.souls[id]!, k = s.species; guard r.time > (calm[id] ?? 0) else { return .failed }; guard let pause = Self.pause[k] else { return .failed }; if buried.remove(id) != nil { r.people.hide(id, false) }
        func far() -> Pursuit { rest(id, pause, r) }; let here = r.land.index(p).map { r.land[$0] } ?? Tile()
        /// Kills it, then rests.
        func prey(_ sight: Float, _ times: Float = 1, _ c: Wound = .claw, _ ok: @escaping (BodyID) -> Float?, then: @escaping (BodyID) -> Void = { _ in }) -> Pursuit { chase(id, p, r, sight: sight, score: ok) { v in guard strike(id, v, times, c, r) else { return .going }; then(v); return far() } }
        let anybody: (BodyID) -> Float? = { self.isPrey($0, r) ? 0 : nil }
        switch k {
        case "wendigo": return prey(16, 1, .claw, { v in guard self.isPrey(v, r) || r.has(v, tag: .beast) && r.has(v, tag: .living), !r.has(v, tag: .monster), let i = r.place(v).flatMap(r.land.index), r.land[i].heat < 25, r.land[i].fire == 0 else { return nil }; return self.scent(id, v, .wendigo, r) }) { v in r.people.order(id, .feed(v)); r.souls[id]![.food] += 0.4; r.souls[id]!.level += 1; r.renew(id); r.tell(Tiding(.ate, id, by: v, at: p, amount: 1, word: "raw")) }
        case "ghoul": if let quarrel = fightOverBody(id, p, r) { return quarrel }; let g = r.part(GoreDomain.self); if let x = g.nearest(p, within: 25, { $0.meat > 0 && $0.rot > 0.05 && $0.body.map { !r.held.contains($0) } == true }) { if simd_distance(x.at, p) > 0.9 { go(id, x.at, r); return .going }; beats[id, default: 0] += 1; if let b = x.body { r.people.order(id, .feed(b)) }; if beats[id]! % 3 == 0 { r.souls[id]![.food] += 0.25; r.tell(Tiding(.ate, id, by: x.body, at: p, word: "carrion")); if !g.devour(x.id, 0.25, r) { return far() } }; return .going }
            // Not while somebody sits there with a lantern.
            if r.isNight, let n = g.grave(near: p, within: 25, r), let q = r.structures[n]?.middle, !r.around(q, 8, most: 16).contains(where: { r.has(status: "sentry", $0.id) }) { if simd_distance(q, p) > 0.9 { go(id, q, r); return .going }; tries[id, default: 0] += 1; r.people.order(id, .stay); if tries[id]! < 15 { return .going }; let v = g.graves[n]?.village ?? 0; g.rob(n, by: id, r); frighten(v, 1, at: q, r); if v != 0 { folk.robbed[v] = q }; r.souls[id]![.food] = 1; return far() }
            return r.isNight && s[.food] < 0.4 ? prey(9, 1, .bite, { self.isPrey($0, r) && (r.has(status: "asleep", $0) || r.has(status: "pale", $0) || self.company($0, r) == 0) ? self.scent(id, $0, .ghoul, r) : nil }) : .failed
        case "shapeshifter": return chase(id, p, r, sight: 18, run: false) { v in self.isPrey(v, r) && self.company(v, r) == 0 && !r.has(v, tag: .glass) && !r.souls[v]!.isFavourite ? 0 : nil } touch: { v in
            r.afflict(v, "held", for: 2); self.tries[id, default: 0] += 1
            if self.tries[id]! < 6 { r.changes.show(.struggle, v, r, other: id); return .going }
            self.takeFace(id, v, r); return .done }
        case "hoppingVampire": guard r.isNight else { return .failed }
            // It cannot pass spilt grain without counting it.
            if here.cover == .field, r.dice.roll() < 0.9 { r.people.order(id, .stay); return .going }
            for (o, _) in r.around(p, 5, most: 8) where isPrey(o, r) && r.stats(o)[.wits] >= 7 && r.dice.roll() < 0.3 { r.afflict(o, "stillness", for: 4) }
            return chase(id, p, r, sight: 14) { v in guard self.isPrey(v, r), !r.has(status: "stillness", v), !r.has(v, tag: .garlic) else { return nil }; return 0 } touch: { v in let q = r.place(v)!; defer { self.spot[id] = q }; if let was = self.spot[id], simd_distance(was, q) < 0.01, !r.has(status: "held", v) { self.tries[id, default: 0] += 1; if self.tries[id]! > 9 { r.cheer(v, 0.1, "I did not breathe for a whole minute."); return far() } }
                self.beats[id, default: 0] += 1; if self.beats[id]! % 3 == 1 { r.harm(v, 7, .drained, by: id); r.souls[v]![.sleep] -= 0.1; r.mend(id, 5) }; if !r.isAlive(v) || (r.people.being(v)?.health ?? 0) < 0.45 && r.dice.roll() < 0.4 { r.tell(Tiding(.drained, v, by: id, at: q)); r.afflict(v, "pale", for: 80); return far() }; return .going }
        case "foxSpirit": if s.level >= 9 { r.record("The fox spirit grew her ninth tail and left through the clouds.", 0xF29BC0, at: p, in: .horrors); r.erase(id); return .done }
            return chase(id, p, r, sight: 30, run: false) { v in guard self.isPrey(v, r), !r.has(v, tag: .loud) else { return nil }; return r.has(status: "charmed", v) ? -30 : r.has(v, tag: .royal) || ["king", "leader"].contains(r.souls[v]!.office) ? -20 : r.has(v, tag: .wealthy) ? -8 : 0 } touch: { v in
                if !r.has(status: "charmed", v) { if r.stats(v)[.will] > 9 { r.feel(v, for: id, -0.5); return far() }; r.afflict(v, "charmed", for: 120); r.feel(v, for: id, 0.8); r.tell(Tiding(.befriended, v, by: id, at: p)); return self.rest(id, 35, r) }
                guard r.isNight, self.company(v, r) == 0 else { return self.rest(id, 10, r) }; if !self.strike(id, v, 3, .bite, r) { return .going }; r.souls[id]!.level += 1; r.renew(id); r.souls[id]![.food] = 1; r.record("The fox spirit took \(r.souls[v]?.called ?? "a victim")’s heart and grew a tail.", 0xF29BC0, at: p, in: .horrors, of: .being(id)); return far() }
        case "headlessRider": guard r.isNight, !r.isFullMoon else { return .failed }; return prey(24, 1.5, .claw, { v in guard self.isPrey(v, r), !r.has(v, tag: .wealthy), let i = r.place(v).flatMap(r.land.index), r.land[i].water < 60 else { return nil }; return r.has(v, tag: .bright) ? 8 : 0 }) { v in r.part(GoreDomain.self).cut(v, .head, by: id, r); r.souls[id]!.level += 1; if r.souls[id]!.level >= 4 { r.record("The headless rider took \(r.souls[v]?.called ?? "a victim")’s head and rode away.", 0xF29A38, at: p, in: .horrors); r.erase(id) } }
        case "fleshGolem": let g = r.part(GoreDomain.self); if let x = g.nearest(p, within: 14, { $0.meat > 0.2 && $0.body != nil }) { if simd_distance(x.at, p) > 1.2 { go(id, x.at, r); return .going }; g.clear(x.id, r); r.souls[id]!.level = min(9, s.level + 1); r.renew(id); r.mend(id, 60); return .done }; if s.level <= 0 { r.harm(id, 20, .age) }; return prey(10, 0.8, .crush, { self.isPrey($0, r) || r.has($0, tag: .beast) && r.has($0, tag: .living) && !r.has($0, tag: .monster) ? 0 : nil }) { _ in r.souls[id]!.level -= 1 }
        case "lich":
            let mine = r.around(p, 12).filter { risen[$0.id]?.master == id && r.isAlive($0.id) }.count, g = r.part(GoreDomain.self); if mine < 5 { if let x = g.nearest(p, within: 14, { $0.isPerson }), let b = x.body { if simd_distance(x.at, p) > 4 { go(id, x.at, r); return .going }; if g.raise(b, into: "skeleton", by: id, r) { return rest(id, 12, r) } } else if let n = g.grave(near: p, within: 14, r), let q = r.structures[n]?.middle, Lore.species["skeleton"] != nil { if simd_distance(q, p) > 4 { go(id, q, r); return .going }; let x = g.rob(n, by: id, r); if let v = x?.village, v != 0 { frighten(v, 1, at: q, r); folk.robbed[v] = q }; if let guardID = r.create("skeleton", at: q, shape: { $0.name = x?.name ?? "" }) { bind(guardID, to: id, at: q, r) }; return rest(id, 20, r) } }
            return chase(id, p, r, sight: 13, reach: 6) { self.isPrey($0, r) ? self.scent(id, $0, .sorcerer, r) : nil } touch: { v in r.people.order(id, .stay); self.beats[id, default: 0] += 1; if self.beats[id]! % 6 == 1 { r.send(.bolt, by: id, at: v, effect: .curse) }; return r.isAlive(v) ? .going : far() }
        case "scarecrow": guard r.isNight else { return .failed }; return prey(14, 1, .crush, { v in guard self.isPrey(v, r) else { return nil }; let i = r.place(v).flatMap(r.land.index); return r.has(v, tag: .thief) ? -6 : i.map { r.land[$0].cover == .field } == true ? -3 : 4 })
        case "hag": return chase(id, p, r, sight: 7, reach: 4) { self.isPrey($0, r) ? self.scent(id, $0, .sorcerer, r) : nil } touch: { v in if r.has(v, tag: .kind) || r.has(v, "generous") || r.dice.roll() < 0.2 { let was = self.heal(v, r, by: id); if let n = self.suspects[id] { self.suspects[id] = n > 0.5 ? n - 0.5 : nil }; r.cure(v, "sick"); r.cheer(v, 0.1, was ? "It tasted of socks, and it worked." : "She gave me an onion. Why?"); r.feel(id, for: v, 0.3) } else if r.dice.roll() < 0.5, Lore.species["frog"] != nil, !r.souls[v]!.isFavourite { self.suspects[id, default: 0] += 1.5; self.frighten(r.souls[v]![.village], 0.5, at: p, r); r.turn(v, into: "frog", forSeconds: 25, by: id) } else { self.suspects[id, default: 0] += 1.5; self.frighten(r.souls[v]![.village], 0.5, at: p, r); r.afflict(v, "cursed", for: 60); r.souls[v]![.sleep] -= 0.4; r.cheer(v, -0.15, "She told me what I would dream, and I did.") }; r.souls[id]![.food] += 0.5; return far() }
        case "yeti": if here.heat > 25 { let cold = r.land.under(p, Brush(radius: 9)).min { (r.land[$0].heat, $0) < (r.land[$1].heat, $1) }; if let c = cold { go(id, r.land.middle(c), run: true, r) }; return .going }; let v = r.owner(at: p); if s[.food] < 0.5, v != 0, r.take(.meat, 2, from: v) || r.take(.fruit, 2, from: v) { r.souls[id]![.food] = 1; frighten(v, 0.4, at: p, r); r.record("A yeti stole food from \(r.groups[v]?.name ?? "the village"). It wiped its feet.", 0xBFE9F2, at: p, in: .horrors, of: .being(id), as: .first("yeti.stole"), also: v); return far() }
            if s[.food] < 0.4 { return prey(16, 1, .crush, { r.has($0, tag: .beast) && r.has($0, tag: .living) && !r.has($0, tag: .monster) ? 0 : nil }) { _ in r.souls[id]![.food] = 1 } }
            return chase(id, p, r, sight: 9, reach: 7) { self.isPrey($0, r) ? 0 : nil } touch: { v in r.send(.snowball, by: id, at: v, effect: .snow); return far() }
        case "kraken": let sea = r.around(p, 30).filter { o in r.isAlive(o.id) && o.id != id && self.isAfloat(o.id, r) && !r.has(o.id, tag: .monster) && r.souls[o.id]!.isGrown }; guard let v = sea.first else { return .failed }; if v.far > 4 { if let q = r.place(v.id), let i = r.land.index(q), r.land[i].soil.isSea { r.people.place(id, at: SIMD3(q - simd_normalize(q - p) * 2.5, -0.2)) }; return .going }
            aim[id] = v.id; if strike(id, v.id, 1, .crush, r) { r.souls[id]![.food] = 1; r.record("A kraken crushed \(r.souls[v.id]?.called ?? "a swimmer") in its tentacles.", 0x4FB3D9, at: p, in: .horrors, of: .being(id)); return far() }; if (r.people.being(id)?.health ?? 1) < 0.5 { return far() }; return .going
        case "gorgon": return chase(id, p, r, sight: 12, reach: 3) { v in self.isPrey(v, r) && !r.has(status: "petrified", v) && !r.has(v, tag: .glass) ? 0 : nil } touch: { v in r.afflict(v, "petrified", for: 40); r.souls[id]![.company] += 0.4; r.tell(Tiding(.converted, v, by: id, at: r.place(v), word: "stone")); self.frighten(r.souls[v]![.village], 0.8, at: p, r); return far() }
        case "mothman": guard r.isNight else { return .failed }; if s[.food] > 0.35, let fire = r.land.under(p, Brush(radius: 10)).filter({ r.land[$0].fire > 40 }).min(by: { simd_distance(r.land.middle($0), p) < simd_distance(r.land.middle($1), p) }) { go(id, r.land.middle(fire), run: true, r); return .going }
            return chase(id, p, r, sight: 26, reach: 2.5, run: false) { v in r.has(v, tag: .person) ? (r.has(v, tag: .bright) ? -15 : 0) : nil } touch: { v in for (o, _) in r.around(p, 7, most: 12) where r.has(o, tag: .person) { r.afflict(o, "omened", for: 60) }; let dream = min(0.2, r.souls[v]![.sleep]); r.souls[v]![.sleep] -= dream; r.souls[id]![.food] += dream * 3; _ = r.take(.cloth, 1, from: r.souls[v]![.village]); return far() }
        case "krampus": return chase(id, p, r, sight: 45, patience: 150) { v in self.isPrey(v, r) && self.naughty(v, r) && !r.has(status: "basketed", v) && !r.has(v, tag: .sweet) ? 0 : nil } touch: { v in let coins = r.souls[v]!.money; r.souls[v]!.money = 0; if let poor = r.around(p, 15).filter({ $0.id != v && r.isAlive($0.id) && r.has($0.id, tag: .person) }).min(by: { (r.souls[$0.id]!.money, $0.id) < (r.souls[$1.id]!.money, $1.id) }) { r.souls[poor.id]!.money += coins; r.cheer(poor.id, 0.3, "Somebody left money in my boots.") }; if r.take(.meat, 1, from: r.souls[v]![.village]) { r.part(BodyDomain.self).eat(id, .meat, r) }; r.afflict(v, "basketed", for: 20); r.record("Krampus stuffed \(r.say(v)) into his basket.", 0xE2582E, at: p, in: .horrors, of: .being(v), as: .first("krampus.basket")); return far() }
        case "wraith": guard let g = grudges[id] else { return prey(12, 1, .frost, { r.has($0, tag: .cruel) ? -3 : nil }) }; guard r.isAlive(g) else { return .done }; if r.far(id, g) > 1.2 { if let q = r.place(g) { go(id, q, run: true, r) }; if r.far(id, g) > 25, let q = r.place(g) { r.people.place(id, at: SIMD3(p + (q - p) * 0.3, 0.3)) }; return .going }; r.souls[g]![.sleep] -= 0.05; r.cheer(g, -0.02, "It says my name in a voice I know."); _ = strike(id, g, 0.8, .frost, r); return .going
        case "plagueDoctor": return chase(id, p, r, sight: 20, run: false) { v in self.isPrey(v, r) ? (r.has(status: "sick", v) || r.has(status: "infected", v) ? -15 : 0) : nil } touch: { v in r.people.order(id, .stay); self.tries[id, default: 0] += 1; if self.tries[id]! < 7 { return .going }; if r.has(status: "sick", v), r.dice.roll() < 0.4 { r.cure(v, "sick"); r.tell(Tiding(.healed, v, by: id, at: p)); r.cheer(v, 0.05, "It worked. Neither of us can say why.") } else { r.harm(v, 12, .sickness, by: id); r.afflict(v, "sick", for: 90); if let i = r.land.index(p) { r.land.edit(i) { $0.taint = UInt8(min(255, Int($0.taint) + 40)) } }; r.cheer(v, -0.2, "He wrote something down and smiled.") }; return far() }
        default: return prey(12, 1, .claw, anybody) } }
    private func isAfloat(_ id: BodyID, _ r: Realm) -> Bool { guard let i = r.place(id).flatMap(r.land.index) else { return false }; if r.land[i].soil.isSea { return true }; var n = false; r.land.around(i) { if r.land[$0].soil.isSea { n = true } }; return n }
    /// It hides its life somewhere near and tells nobody.
    func box(at p: SIMD2<Float>, _ r: Realm) -> Ref { let q = p + SIMD2(r.dice.roll() - 0.5, r.dice.roll() - 0.5) * 24, i = r.land.index(q).flatMap { r.land[$0].soil.isSea ? nil : $0 } ?? r.land.index(p) ?? 0, n = r.ref(); var x = Item(id: n, kind: "soulcase", slot: .amulet, name: "Soul case", material: "gold", holder: .ground(i)); x.made = r.years; x.isEverlasting = true; x.worth = Things.worth(x); r.items[n] = x; return n }
    /// Moves into a life: name, job, house and all who knew it.
    private func takeFace(_ id: BodyID, _ v: BodyID, _ r: Realm) { guard let s = r.souls[v], let face = r.people.being(v), let own = r.people.being(id) else { return }
        // Borrow the dress, not the powers or ownership of the things that made it.
        let weapon = s.items[.weapon].flatMap { r.items[$0] }, armour = (s.items[.armour] ?? s.items[.helmet]).flatMap { r.items[$0] }
        let mask = Mask(name: s.name.isEmpty ? "the neighbour" : s.name, until: r.time + 260, ownLook: own.look,
                        weapon: weapon?.kind, armour: armour != nil, material: (weapon ?? armour)?.material,
                        guise: s.species, stature: r.stats(v)[.size])
        let p = SIMD2(face.place.x, face.place.y), led = r.groups.values.filter { $0.leader == v }.map(\.id).sorted()
        vanished(v, by: id, s, at: p, r)
        r.changes.lost(face, r)
        r.erase(v); r.souls[id]![.food] = 1; r.turn(id, into: s.species); r.gain(id, "borrowedface"); r.people.place(id, at: face.place)
        r.people.turn(id, into: face.kind, look: face.look)
        r.souls[id]!.name = s.name; r.souls[id]!.sex = s.sex; r.souls[id]!.job = s.job; r.souls[id]!.home = s.home; r.souls[id]!.office = s.office; r.souls[id]!.lover = s.lover; r.souls[id]!.friend = s.friend; r.souls[id]!.money = s.money; r.souls[id]!.renown = s.renown; for k in GroupKind.allCases where s[k] != 0 { r.join(id, k, s[k]) }; for g in led { r.groups[g]!.leader = id }
        for (o, x) in r.souls where o != id { if x.lover == v { r.souls[o]!.lover = id }; if x.friend == v { r.souls[o]!.friend = id }; if let f = x.feelings[v] { r.souls[o]!.feelings[id] = f; r.souls[o]!.feelings[v] = nil } }
        masks[id] = mask; r.renew(id); frighten(s[.village], 0.2, at: p, r) }
    private func befriend(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { chase(id, p, r, sight: 12, run: false) { self.isPrey($0, r) ? 0 : nil } touch: { v in r.people.order(id, .stay); r.tell(Tiding(.talked, id, by: v, at: p)); r.souls[id]![.sleep] += 0.2; self.aim[id] = nil; return .done } }
    /// In the voice of somebody the victim loves, from where the fire does not reach.
    private func lure(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { guard r.time > (calm[id] ?? 0), let v = r.around(p, 28).first(where: { o in canHear(o.id, r) && o.far > 5 }) else { return .failed }; let s = r.souls[v.id]!; voices[v.id] = id; r.afflict(v.id, "calledout", for: 14); let who = [s.lover, s.friend].compactMap { $0 }.first { r.souls[$0] != nil }.map(r.say); r.cheer(v.id, -0.05, who.map { "\($0) is calling from the trees." } ?? "Somebody is calling me from the trees."); r.people.order(id, .stay); return .done }
    private func canHear(_ v: BodyID, _ r: Realm) -> Bool { isPrey(v, r) && r.isAlive(v) && !r.has(v, "strongminded") && !r.has(status: "calledout", v) && r.place(v).flatMap(r.land.index).map { r.land[$0].heat < 35 } == true }
    /// By day: still, or under, or among the turnips.
    private func lurk(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { if isOvercast(r) || r.isNight { return .failed }; let k = r.souls[id]!.species; if (k == "ghoul" || k == "mothman") && r.souls[id]![.food] < 0.2 { return .failed }
        if k == "scarecrow" { let i = r.land.index(p); if let i, r.land[i].cover != .field, let f = r.land.under(p, Brush(radius: 12)).first(where: { r.land[$0].cover == .field }) { go(id, r.land.middle(f), r); return .going }; r.people.order(id, .stay); return .going }
        if buried.contains(id) { return .going }; r.people.order(id, .stay); tries[id, default: 0] += 1; if tries[id]! < 6 { return .going }; tries[id] = nil; r.people.hide(id, true); buried.insert(id); return .going }

    // MARK: With lantern and stake
    /// A hunter goes by what somebody has done, or by what it cannot help doing. A mosquito is a matter for a slipper.
    func isWanted(_ v: BodyID, _ r: Realm) -> Bool { guard let k = r.souls[v]?.species, !Self.vermin.contains(k), !r.has(status: "tethered", v) else { return false }; return (suspects[v] ?? 0) >= 1.5 || !Self.gentle.contains(k) && r.has(v, tag: .monster) }
    private func hunt(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { let v = r.souls[id]![.village]; if (r.people.being(id)?.health ?? 1) < 0.3 { r.cure(id, "onthehunt"); return .done }
        if let out = finish(id, p, v, r) { return out }
        // By day whoever sleeps under the floor.
        if !r.isNight, let bed = buried.filter({ (suspects[$0] ?? 0) >= 1 || r.has($0, tag: .monster) }).map({ ($0, r.far(id, $0)) }).filter({ $0.1 < 40 }).min(by: { ($0.1, $0.0) < ($1.1, $1.0) }), let q = r.place(bed.0) { if bed.1 > 1.2 { go(id, q, r); return .going }; tries[id, default: 0] += 1; r.people.order(id, .stay); if tries[id]! < 7 { return .going }; tries[id] = nil; buried.remove(bed.0); r.people.hide(bed.0, false); r.lastBlow[bed.0] = (by: id, cause: .claw); if r.has(id, tag: .wood) || r.dice.roll() < 0.5 { r.afflict(bed.0, "staked", for: 8) }; r.harm(bed.0, r.stats(id)[.damage] * 2, .claw, by: id); aim[id] = bed.0; return .going }
        let found = chase(id, p, r, sight: 26, reach: 1.3, patience: 120) { isWanted($0, r) && r.souls[id]!.lover != $0 && r.regard(id, $0) <= 0.5 ? -6 * Float(risen[$0]?.stage ?? 0) : nil } touch: { m in if strike(id, m, 1.3, .claw, r) { r.tell(Tiding(.hunted, m, by: id, at: p)); return .done }; return .going }
        if found != .failed { return found }
        guard let at = scene[v] ?? scene[0], simd_distance(at, p) < 45 else { return .failed }; if simd_distance(at, p) > 2.5 { go(id, at, r); return .going }; snare(at: p, by: id, r); return .failed }
    private func chant(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit { guard let q = rite, r.isNight, r.has(status: "gathering", id) else { r.cure(id, "gathering"); return .done }; if simd_distance(p, q) > 2 { go(id, q, r); return .going }; r.people.order(id, .stay); let all = r.around(q, 2.6, most: 9).filter { r.has(status: "gathering", $0.id) }; guard all.count >= 2, all.map(\.id).min() == id else { return .going }; tries[id, default: 0] += 1; if tries[id]! < 24 { return .going }; tries[id] = nil; rite = nil
        let g = r.part(GoreDomain.self), i = r.land.index(q) ?? 0, fed = g.smell(i) > 0.1; g.addBlood(r, i, -1); r.land.edit(i) { $0.magic = 255 }; for o in all { r.tell(Tiding(.rite, o.id, by: o.id, at: q, word: "blood moon")); r.cure(o.id, "gathering") }
        if fed { let what = ["imp", "demon", "ghoul"].first { Lore.species[$0] != nil } ?? "ghoul"; for _ in 0..<2 { r.create(what, at: q) }; r.record("\(all.count) worshippers called for \(Words.species(what).lowercased())s under the blood moon.", 0xA3161C, at: q, in: .beliefs, of: .being(id))
            // One of them had a wish of its own.
            if r.isLaw("horror.spread"), veins.count < courtSize(r), let one = all.map(\.id).first(where: { canTurn($0, r) && naughty($0, r) }) { makeVampire(one, by: nil, r, because: "\(r.say(one)) asked the red moon for a very long life. The red moon said yes.") } } else { for o in all { r.afflict(o.id, "inspired", for: 60) }; r.record("The blood moon ritual inspired \(all.count) singers.", 0xA3161C, at: q, in: .beliefs) }; return .done }
}
