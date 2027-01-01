import Foundation
import simd
import VoxelEngine
import WorldSim

/// What people do about the night once they have noticed it: home before dark, a lantern at the well, a search
/// for whoever is missing, a rope, a healer, another village. Everything here begins with something they saw.
extension HorrorDomain {
    /// Somebody whose face was taken. The body lies where it happened until somebody looks there.
    struct Lost: Codable { var name: String, species: String, at: SIMD2<Float>, family: Ref, village: Ref, by: BodyID?, kin: [BodyID], since: Double, born: Double, isSought = false }
    struct Folk: Codable {
        var lost: [Lost] = []
        /// What a werewolf has noticed about itself; from two on it knows.
        var aware: [BodyID: Int] = [:]
        /// Who looks for a cure, and for whom; and who has it in the pocket.
        var patients: [BodyID: BodyID] = [:], remedies = Set<BodyID>()
        /// The village that drove it out.
        var exiles: [BodyID: Ref] = [:]
        /// Where a sentry stands if not by the well, and whose graves have been opened.
        var posts: [BodyID: SIMD2<Float>] = [:], robbed: [Ref: SIMD2<Float>] = [:]
        /// Came back once already: nobody is paid twice for the same one.
        var again = Set<BodyID>()
        /// Months of terror on end.
        var grim: [Ref: Int] = [:]
        /// The last night that was prepared for.
        var evening = -1
    }
    /// A walk with a purpose. Losing it costs the way there.
    struct Errand { var urge: UrgeID, at: SIMD2<Float>, began: Double, who: BodyID?, isThere = false }

    // MARK: Small tools
    private func walk(_ id: BodyID, _ q: SIMD2<Float>, within: Float = 1.2, run: Bool = false, _ r: Realm) -> Bool {
        r.part(TownsDomain.self).walk(id, q, within: within, run: run, r)
    }
    /// Stands there for so long, from the moment it arrives.
    private func wait(_ id: BodyID, _ seconds: Double, _ r: Realm) -> Bool {
        r.people.order(id, .stay); guard let e = errands[id] else { return true }
        if !e.isThere { errands[id]!.isThere = true; errands[id]!.began = r.time; return false }
        return r.time - e.began >= seconds
    }
    private func begin(_ urge: UrgeID, _ id: BodyID, at q: SIMD2<Float>, who: BodyID? = nil, _ r: Realm) { errands[id] = Errand(urge: urge, at: q, began: r.time, who: who) }
    private func stop(_ id: BodyID, _ out: Pursuit) -> Pursuit { errands[id] = nil; return out }
    private func untilMorning(_ r: Realm) -> Double { let h = r.hour; return (h < 6 ? 6 - h : 30 - h) / 24 * Realm.day + 0.5 }
    private func plain(_ v: Ref, _ r: Realm) -> [BodyID] { (r.members[v] ?? []).filter { r.isAlive($0) && r.has($0, tag: .person) && !isNightKin($0, r) }.sorted() }
    /// Who loves it best and is not of the night.
    func fondest(of id: BodyID, _ r: Realm) -> BodyID? {
        guard let s = r.souls[id] else { return nil }
        var near = Set([s.lover, s.friend, s.mother, s.father].compactMap { $0 }); if s[.family] != 0 { near.formUnion(r.members[s[.family]] ?? []) }
        for (o, x) in s.feelings where x > 0.4 { near.insert(o) }
        var best: (much: Float, id: BodyID)?
        for o in near where o != id && r.isAlive(o) && r.has(o, tag: .person) && r.souls[o]!.isGrown && !isNightKin(o, r) && masks[o] == nil {
            let n = (r.souls[o]!.feelings[id] ?? 0) + (s.lover == o ? 0.5 : s[.family] != 0 && r.souls[o]![.family] == s[.family] ? 0.3 : 0)
            guard n > 0.15 else { continue }; if best == nil || n > best!.much || n == best!.much && o < best!.id { best = (n, o) }
        }
        return best?.id
    }
    /// Not somebody to tell a secret.
    private func isHarsh(_ id: BodyID, _ r: Realm) -> Bool { r.has(id, tag: .cruel) || r.has(id, tag: .thief) || !(r.souls[id]?.traits.isDisjoint(with: ["cruel", "liar", "greedy", "bloodthirsty", "coward"]) ?? true) }
    /// The nearest living village that is no part of the story.
    private func haven(from v: Ref, near p: SIMD2<Float>, _ r: Realm) -> Ref? {
        r.groups.values.filter { $0.kind == .village && $0.ended == nil && $0.id != v && dread(of: $0.id) < 1 && (r.members[$0.id]?.count ?? 0) >= 3 && simd_distance($0.middle, p) < 120 }
            .min { (simd_distance($0.middle, p), $0.id) < (simd_distance($1.middle, p), $1.id) }?.id
    }

    // MARK: The evening
    /// Once a day, while there is still light: a frightened village gets ready.
    func evening(_ r: Realm) {
        guard !r.isNight, (17..<20).contains(r.skyHour), folk.evening != r.nights else { return }
        folk.evening = r.nights; folk.posts = [:]; let night = r.nights + 1, morning = untilMorning(r)
        if r.age == .twinMoons || night % 4 == 3 || r.isLaw("horror.bloodmoon") && night % 12 == 0 {
            for id in folk.aware.keys.sorted() where folk.aware[id]! >= 2 && r.isAlive(id) && r.has(id, "lycanthropy") && r.souls[id]!.species != "werewolf" { r.afflict(id, "wary", for: morning) }
        }
        // A murder last night is still felt this evening, a noise last year is not.
        for v in dread.keys.sorted() where v != 0 && dread[v]! >= 0.5 {
            guard let town = r.groups[v], town.ended == nil else { continue }
            let all = plain(v, r).filter { !r.has(status: "onthehunt", $0) && !r.has(status: "gravebound", $0) && !r.has(status: "enthralled", $0) && r.place($0).map { simd_distance($0, town.middle) < 45 } == true }
            guard all.count > 1 else { continue }
            func worth(_ id: BodyID) -> Float { r.stats(id)[.damage] + (r.has(id, "brave") ? 20 : 0) + (r.has(id, "hunter") ? 30 : 0) }
            let fit = all.filter { r.souls[$0]!.isGrown && r.souls[$0]!.office != "king" && !r.has($0, "coward") && !r.has($0, "peaceful") && folk.patients[$0] == nil && (r.people.being($0)?.health ?? 0) > 0.6 }
            let watch: [BodyID] = all.count < 6 ? [] : fit.map { (worth($0), $0) }.sorted { ($1.0, $0.1) < ($0.0, $1.1) }.prefix(1 + min(2, all.count / 15)).map(\.1)
            for id in watch { r.afflict(id, "sentry", for: morning) }
            for id in all where !watch.contains(id) { r.afflict(id, "shuttered", for: morning) }
            if let first = watch.first {
                if town.numbers["night.watch"] == nil { r.groups[v]!.numbers["night.watch"] = r.years; r.record("\(town.name) posted a watch. Everybody else was home before dark, some for the first time.", 0xF3CF55, at: town.middle, in: .horrors, of: .group(v), as: .first("watch")) }
                if let q = folk.robbed[v] { folk.posts[first] = q
                    if town.numbers["night.graves"] == nil { r.groups[v]!.numbers["night.graves"] = r.years; r.record("\(r.say(first)) sat down between the graves of \(town.name) with a lantern and a large spade.", 0xF3CF55, at: q, in: .horrors, of: .being(first)) } }
            }
        }
    }
    /// Fetches whoever is dear and still outside, then home, and the bolt.
    func homeward(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.has(status: "shuttered", id), let s = r.souls[id], s[.food] > 0.15 else { return stop(id, .done) }
        let towns = r.part(TownsDomain.self)
        if towns.inside[id]?.urge == "horror.home" { r.people.order(id, .stay); if r.isNight { r.souls[id]![.sleep] += 0.012 }; return .going }
        if errands[id]?.urge != "horror.home" { begin("horror.home", id, at: p, r) }
        let late = r.time - errands[id]!.began
        if late < 10, s.isGrown, let o = outside(id, s, r), let q = r.place(o) { _ = walk(id, q, within: 2, r); r.souls[id]!.task = "Fetching \(r.say(o)) home"; return .going }
        let roof = s.home != 0 && towns.works(s.home, r) && r.structures[s.home]!.fire == 0 ? s.home : towns.towns[s[.village]].flatMap { towns.find("hall", $0, near: p, r) }
        guard let house = roof, late < 30 else {
            // No door of its own: close to the others, where the light is.
            guard let m = r.groups[s[.village]]?.middle else { return stop(id, .failed) }
            if simd_distance(m, p) > 3 { _ = walk(id, m, within: 2.5, r) } else { r.people.order(id, .stay); r.souls[id]![.company] += 0.005 }
            r.souls[id]!.task = "Staying near the light"; return .going
        }
        guard walk(id, towns.door(house, r), run: dread(of: s[.village]) >= 3, r) else { return .going }
        towns.enter(id, house, "horror.home", r); r.cheer(id, 0.03, "Bolted. And a chair against it."); return .going
    }
    private func outside(_ id: BodyID, _ s: Soul, _ r: Realm) -> BodyID? {
        var dear = [s.lover, s.friend].compactMap { $0 }; if s[.family] != 0 { dear += (r.members[s[.family]] ?? []).filter { r.souls[$0]?.isGrown == false } }
        return dear.filter { o in guard o != id, r.has(status: "shuttered", o), r.people.being(o)?.isIndoors == false else { return false }; let d = r.far(id, o); return d > 2.5 && d < 14 }.min()
    }
    /// From one corner to the next with a lantern, or beside the graves.
    func standGuard(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.has(status: "sentry", id), let s = r.souls[id], s[.food] > 0.12, let town = r.groups[s[.village]] else { return stop(id, .done) }
        if let m = r.around(p, 10, most: 24).first(where: { $0.id != id && r.isAlive($0.id) && isWanted($0.id, r) })?.id, let at = r.place(m) { return alarm(id, m, at, town, r) }
        let post = folk.posts[id]
        func corner() -> SIMD2<Float> { let a = r.dice.roll() * 2 * .pi; return (post ?? town.middle) + SIMD2(cos(a), sin(a)) * (post != nil ? 1.5 : 4 + r.dice.roll() * 5) }
        if errands[id]?.urge != "horror.guard" { begin("horror.guard", id, at: corner(), r) }
        let e = errands[id]!; if !e.isThere, r.time - e.began < 20, !walk(id, e.at, r) { return .going }
        if wait(id, 4, r) { begin("horror.guard", id, at: corner(), r) }; return .going
    }
    private func alarm(_ id: BodyID, _ m: BodyID, _ at: SIMD2<Float>, _ town: Group, _ r: Realm) -> Pursuit {
        scene[town.id] = at
        if aim[id] != m { aim[id] = m; frighten(town.id, 0.3, at: at, r); r.cheer(id, -0.1, "There was something by the well. I blew the whistle twice.")
            let out = plain(town.id, r).filter { r.has(status: "onthehunt", $0) && r.far(id, $0) < 40 }; for h in out { aim[h] = m; tries[h] = 0 }
            // Alone against something that will win: the whistle was the job. The rest can wait for daylight and company.
            if out.isEmpty, !isMatch(id, for: m, r) {
                r.record("\(r.say(id)) was on watch in \(town.name), saw \(r.say(m)), blew the whistle and did the rest of the watch from under the bed.", 0xF3CF55, at: at, in: .horrors, of: .being(id), as: .first("whistle.bed"))
                r.cure(id, "sentry"); r.afflict(id, "shuttered", for: untilMorning(r)); aim[id] = nil; return stop(id, .done) }
            if out.isEmpty, r.isLaw("horror.hunters") { r.record("\(r.say(id)) was on watch in \(town.name), saw \(r.say(m)) and blew the whistle.", 0xF3CF55, at: at, in: .horrors, of: .being(id), as: .first("whistle")); send(id, town.id, r); aim[id] = m; return stop(id, .done) } }
        // Keeps the light on it and the distance.
        if r.far(id, m) < 5 { _ = walk(id, town.middle, run: true, r) } else { r.people.order(id, .stay) }; return .going
    }

    /// Whether one person with a stake has a fair chance. The brave do not do the sum.
    private func isMatch(_ id: BodyID, for m: BodyID, _ r: Realm) -> Bool {
        if r.has(id, "brave") { return true }
        func might(_ x: BodyID) -> Float { let s = r.stats(x); return s[.health] * (r.people.being(x)?.health ?? 0) * s[.damage] }
        return might(id) * 1.5 >= might(m)
    }

    // MARK: A village that has had enough
    /// Once a month. Fear that stays becomes a question to whoever is in charge, and then a packed bag.
    func grumble(_ v: Ref, _ r: Realm) {
        guard v != 0, let town = r.groups[v], town.ended == nil, dread(of: v) >= 3 else { folk.grim[v] = nil; return }
        let n = (folk.grim[v] ?? 0) + 1; folk.grim[v] = n; let all = plain(v, r)
        if n >= 3, let boss = town.leader ?? r.groups[town.parent]?.leader, r.isAlive(boss), !all.contains(where: { r.has(status: "onthehunt", $0) }) {
            if n == 3 { r.record("\(town.name) asked what \(r.say(boss)) was doing about the nights. \(r.say(boss)) was looking into it.", 0xE8C79A, at: town.middle, in: .horrors, of: .being(boss)) }
            for o in all where o != boss { r.feel(o, for: boss, -0.1); if r.dice.roll() < 0.2 { r.cheer(o, -0.05, "And what does \(r.say(boss)) do about it? Lunch.") } }
            if n >= 6, r.souls[boss]!.office == "leader", all.filter({ $0 != boss && r.regard($0, boss) < 0 }).count * 2 > all.count {
                r.part(StatesDomain.self).office(boss, "", r); r.groups[v]!.leader = nil; r.cheer(boss, -0.3, "They want somebody with a bigger lantern.")
                r.record("\(town.name) wanted somebody else to worry about the nights. \(r.say(boss)) gave back the key.", 0xE8C79A, at: town.middle, in: .horrors, of: .being(boss)) }
        }
        // Half a year of this, and a household goes while it still can.
        guard n >= 6, n % 3 == 0, all.count >= 6, let first = all.first(where: { r.has($0, "coward") && r.souls[$0]!.office.isEmpty }) ?? r.dice.pick(all.filter { r.souls[$0]!.office.isEmpty && !r.has(status: "onthehunt", $0) }), let p = r.place(first), let to = haven(from: v, near: p, r) else { return }
        let home = r.souls[first]!.home, house = (r.members[v] ?? []).filter { $0 == first || home != 0 && r.souls[$0]?.home == home && r.souls[$0]?.office.isEmpty == true }.sorted(); guard house.count < all.count else { return }
        for o in house { r.join(o, .village, to); r.souls[o]!.home = 0; r.cheer(o, 0.05, "One bag each, and the good pan.") }
        r.record("\(r.say(first))\(house.count > 1 ? " and the whole household" : "") left \(town.name) for \(r.groups[to]!.name). The nights are shorter there, people say.", 0xE8C79A, at: p, in: .horrors, of: .being(first))
    }
    /// Once is bad luck. The second time somebody sits down and thinks.
    func learn(_ what: String, _ v: Ref?, near p: SIMD2<Float>, _ r: Realm, _ line: (String) -> String) {
        func lives(_ v: Ref) -> Bool { v != 0 && r.groups[v]?.kind == .village && r.groups[v]?.ended == nil }
        guard let here = v.flatMap({ lives($0) ? $0 : nil }) ?? scene.keys.filter({ lives($0) && simd_distance(scene[$0]!, p) < 45 }).min(), r.groups[here]!.numbers[what] == nil,
              let sage = plain(here, r).filter({ r.souls[$0]!.isGrown }).max(by: { (r.stats($0)[.wits], $1) < (r.stats($1)[.wits], $0) }) else { return }
        r.groups[here]!.numbers[what] = r.years; r.souls[sage]!.renown += 5; r.record(line(r.say(sage)), 0xF3CF55, at: p, in: .horrors, of: .being(sage))
    }
    func knows(_ v: Ref, _ what: String, _ r: Realm) -> Bool { r.groups[v]?.numbers[what] != nil }
    /// Where the small ticking box is now.
    func whereabouts(_ box: Ref, _ r: Realm) -> SIMD2<Float>? { guard let x = r.items[box], x.kind == "soulcase", x.wear > 0 else { return nil }; switch x.holder { case let .being(o): return r.place(o); case let .ground(i): return r.land.middle(i); case let .group(g): return r.groups[g]?.middle } }
    /// What the village has worked out, done: fire for whatever gets up again, a good ear for whatever ticks.
    func finish(_ id: BodyID, _ p: SIMD2<Float>, _ v: Ref, _ r: Realm) -> Pursuit? {
        let gore = r.part(GoreDomain.self)
        if knows(v, "night.fire", r), let x = gore.nearest(p, within: 14, { $0.species == "wendigo" && $0.body.map(r.isAlive) != true }) {
            if errands[id]?.urge != "horror.burn" { begin("horror.burn", id, at: x.at, r) }
            if !errands[id]!.isThere, !walk(id, x.at, r) { return .going }; r.souls[id]!.task = "Lighting a large fire"; guard wait(id, 3, r) else { return .going }
            returns.removeAll { $0.body != nil && $0.body == x.body }; r.souls[id]!.renown += 10; gore.burn(x, by: id, r)
            r.record("\(r.say(id)) burnt the wendigo, and stayed until there was nothing left to get up.", 0xF3CF55, at: x.at, in: .horrors, of: .being(id)); return stop(id, .done)
        }
        guard knows(v, "night.box", r), !r.around(p, 8, most: 16).contains(where: { $0.id != id && r.isAlive($0.id) && isWanted($0.id, r) }) else { return nil }
        return listen(id, p, r)
    }
    /// They know where it walked. They go over the ground there until something ticks.
    func listen(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit? {
        var nearest: (far: Float, box: Ref, at: SIMD2<Float>)?
        for b in Set(boxes.values).union(returns.filter { $0.species == "lich" }.map(\.box)).sorted() { if let q = whereabouts(b, r) { let d = simd_distance(q, p); if d < 70, nearest == nil || d < nearest!.far { nearest = (d, b, q) } } }
        guard let best = nearest else { return nil }
        if best.far < 6 {
            if errands[id]?.urge != "horror.box" || simd_distance(errands[id]!.at, best.at) > 1.5 { begin("horror.box", id, at: best.at, r) }
            if !errands[id]!.isThere, !walk(id, best.at, within: 1.5, r) { return .going }; r.souls[id]!.task = "Digging where it ticks"; guard wait(id, 4, r) else { return .going }
            r.heed(.item(best.box)); if case let .being(o)? = r.items[best.box]?.holder, let slot = r.items[best.box]?.slot { r.heed(.being(o)); r.souls[o]?.items[slot] = nil; r.renew(o) }
            r.items[best.box] = nil; returns.removeAll { $0.box == best.box }; r.souls[id]!.renown += 20; let v = r.souls[id]![.village]; dread[v] = dread[v].map { max(0, $0 - 2) }
            r.record("\(r.say(id)) heard something tick, dug up a small gold box and stepped on it.", 0xF3CF55, at: p, in: .horrors, of: .being(id)); return stop(id, .done)
        }
        if errands[id]?.urge != "horror.box" || errands[id]!.isThere || r.time - errands[id]!.began > 25 { let a = r.dice.roll() * 2 * .pi; begin("horror.box", id, at: best.at + SIMD2(cos(a), sin(a)) * r.dice.roll() * 10, r) }
        r.souls[id]!.task = "Listening for a small tick"; if walk(id, errands[id]!.at, r) { errands[id]!.isThere = true }; return .going
    }

    // MARK: Somebody is missing
    func vanished(_ v: BodyID, by id: BodyID, _ s: Soul, at p: SIMD2<Float>, _ r: Realm) {
        var kin = Set([s.lover, s.friend, s.mother, s.father].compactMap { $0 }); if s[.family] != 0 { kin.formUnion(r.members[s[.family]] ?? []) }
        for o in r.members[s[.village]] ?? [] where (r.souls[o]?.feelings[v] ?? 0) > 0.5 { kin.insert(o) }
        folk.lost.append(Lost(name: s.name, species: s.species, at: p, family: s[.family], village: s[.village], by: id, kin: kin.filter { $0 != v && $0 != id && r.isAlive($0) && r.souls[$0]!.isGrown }.sorted(), since: r.time, born: s.born))
    }
    /// Either somebody noticed the smile, or the mask came off and the question is where the real one is.
    func seekLost(_ k: Int, _ who: [BodyID], _ r: Realm) {
        let x = folk.lost[k]; for o in who where r.isAlive(o) && !r.has(status: "searching", o) { if !x.kin.contains(o) { folk.lost[k].kin.append(o) }; r.afflict(o, "searching", for: 90); r.cheer(o, -0.1, "Where is \(x.name.isEmpty ? "everybody" : x.name)?") }
        guard !x.isSought, let first = who.first else { return }; folk.lost[k].isSought = true
        let isHome = x.by.flatMap { masks[$0] } != nil; r.record("\(r.say(first)) went out to look for \(x.name)\(isHome ? ", who was at home at the time and waved" : "").", 0xBFD8FF, at: x.at, in: .horrors, of: .being(first))
    }
    func search(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.has(status: "searching", id), let x = folk.lost.first(where: { $0.kin.contains(id) }) else { r.cure(id, "searching"); return stop(id, .done) }
        if errands[id]?.urge != "horror.search" { tries[id] = 0; begin("horror.search", id, at: x.at, r); errands[id]!.at = ring(x.at, 9, r) }
        let e = errands[id]!; if !e.isThere, r.time - e.began < 30, !walk(id, e.at, r) { return .going }
        guard wait(id, 1.5, r) else { return .going }; tries[id, default: 0] += 1; begin("horror.search", id, at: ring(x.at, max(0.4, 9 - 2 * Float(tries[id]!)), r), r); return .going
    }
    private func ring(_ q: SIMD2<Float>, _ far: Float, _ r: Realm) -> SIMD2<Float> { let a = r.dice.roll() * 2 * .pi; return q + SIMD2(cos(a), sin(a)) * far }
    /// Once a second: has somebody looked behind the right tree?
    func finds(_ r: Realm) {
        for k in folk.lost.indices.reversed() { let x = folk.lost[k]; if r.time - x.since > 5 * Realm.year { folk.lost.remove(at: k); continue }
            guard let by = r.around(x.at, 2.2, most: 6).first(where: { $0.id != x.by && r.isAlive($0.id) && r.has($0.id, tag: .person) && !isNightKin($0.id, r) && (r.has(status: "searching", $0.id) || r.dice.roll() < 0.01) })?.id else { continue }
            folk.lost.remove(at: k); let isHome = x.by.flatMap { masks[$0] } != nil; r.record("\(r.say(by)) found \(x.name.isEmpty ? "somebody" : x.name) dead\(isHome ? ". At home \(x.name.isEmpty ? "the same somebody" : x.name) was just laying the table." : " behind the last tree anybody looked at.")", 0x9BD45A, at: x.at, in: .horrors, of: .being(by))
            frighten(x.village, 1, at: x.at, r); r.part(GoreDomain.self).leave(x, r)
            for o in x.kin where r.isAlive(o) { r.cure(o, "searching"); r.afflict(o, "mourning", for: Realm.month * 2); r.cheer(o, -0.5, "\(x.name.isEmpty ? "It" : x.name) was out there all that time.") }; r.cure(by, "searching")
            if let m = x.by, masks[m] != nil { masks[m]!.doubt = min(0.95, masks[m]!.doubt + 0.7) } }
    }

    // MARK: Found out
    /// The whole village knows. Out of office, out of the village, and somebody at home who does not care what they say.
    func expose(_ id: BodyID, _ s: Soul, _ r: Realm) {
        let v = s[.village]; guard let town = r.groups[v], let p = r.place(id) else { return }; let states = r.part(StatesDomain.self), dear = fondest(of: id, r)
        r.record("\(town.name) found out that \(r.say(id)) is a \(s.traits.contains("vampirism") ? "vampire" : "werewolf")\(s.office.isEmpty ? "" : ", and wants the hat back").", 0xA3161C, at: p, in: .horrors, of: .being(id)); frighten(v, 1.5, at: p, r)
        if s.office == "king", s[.kingdom] != 0, r.groups[s[.kingdom]]?.leader == id { states.abdicate(s[.kingdom], "was driven out by night", r) } else if !s.office.isEmpty { states.office(id, "", r) }
        for k in [GroupKind.army, .village, .kingdom] { r.join(id, k, 0) }; r.souls[id]!.home = 0; r.souls[id]!.job = ""; folk.exiles[id] = v; r.afflict(id, "driven", for: 2 * Realm.year); r.cheer(id, -0.4, "All those good mornings, and now this.")
        if let dear, !isHarsh(dear, r) { seekCure(dear, for: id, r); r.record("\(r.say(dear)) would not hear a word against \(r.say(id)) and went to find a cure.", 0xF3CF55, at: r.place(dear), in: .horrors, of: .being(dear)) }
    }
    /// By night to the next village that has not heard. Without one, far enough to be left alone.
    func exile(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.has(status: "driven", id), let s = r.souls[id], s[.village] == 0 else { r.cure(id, "driven"); return stop(id, .done) }; let from = folk.exiles[id] ?? 0
        if errands[id]?.urge != "horror.exile" { begin("horror.exile", id, at: haven(from: from, near: p, r).map { r.groups[$0]!.middle } ?? wilds(from, p, r), r) }
        let e = errands[id]!; guard walk(id, e.at, within: 5, r) else { return r.time - e.began > 60 ? stop(id, .failed) : .going }
        guard let to = haven(from: from, near: p, r), simd_distance(r.groups[to]!.middle, p) < 9 else { r.people.order(id, .stay); r.cheer(id, -0.03, "Nobody for miles. It is a nice view, nobody."); return stop(id, .done) }
        for k in ["driven", "unmasked"] { r.cure(id, k) }; suspects[id] = nil; folk.exiles[id] = nil; r.join(id, .village, to)
        r.record(s.traits.contains("vampirism") ? "A stranger came to \(r.groups[to]!.name) by night. Pale, polite, no luggage." : "A stranger came to \(r.groups[to]!.name) and asked first of all when the moon was full.", 0xA3161C, at: p, in: .horrors, of: .being(id)); return stop(id, .done)
    }
    private func wilds(_ v: Ref, _ p: SIMD2<Float>, _ r: Realm) -> SIMD2<Float> {
        guard let m = r.groups[v]?.middle else { return p }; let way = p - m, a = simd_length(way) < 0.1 ? 0 : atan2(way.y, way.x)
        for k in 0..<8 { let b = a + Float(k) * .pi / 4, q = m + SIMD2(cos(b), sin(b)) * 32; if let i = r.land.index(q), !r.land[i].soil.isSea, !r.land[i].isBuilt, r.land.owner[i] == 0 { return q } }; return p
    }

    // MARK: A cure
    private func isIll(_ id: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[id] else { return false }; return s.traits.contains("vampirism") || s.traits.contains("lycanthropy") || ["bitten", "enthralled", "moonfever", "hollow"].contains { r.has(status: $0, id) } }
    func seekCure(_ id: BodyID, for ill: BodyID, _ r: Realm) { guard r.isAlive(id), r.isAlive(ill), folk.patients[id] == nil else { return }; folk.patients[id] = ill; r.afflict(id, "seeking", for: 150) }
    private func giveUp(_ id: BodyID, _ r: Realm) { folk.patients[id] = nil; folk.remedies.remove(id); errands[id] = nil; r.cure(id, "seeking") }
    /// The hag, a healer, somebody wise. For two small marks any grandmother will do.
    private func helper(_ id: BodyID, for ill: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> BodyID? {
        let isDeep = r.has(ill, "vampirism") || r.has(ill, "lycanthropy"), v = r.souls[id]![.village]; var best: (cost: Float, id: BodyID)?
        func offer(_ o: BodyID, _ cost: Float) { if best == nil || cost < best!.cost || cost == best!.cost && o < best!.id { best = (cost, o) } }
        let near: [BodyID] = v != 0 ? r.members[v] ?? [] : r.around(p, 40).map(\.id)
        for o in near where r.isAlive(o) && r.has(o, tag: .person) && !isNightKin(o, r) && r.souls[o]!.isGrown { let s = r.souls[o]!
            if ["healer", "herbalist", "priest"].contains(s.job) || s.office == "priest" || s.species == "medic" || s.traits.contains("wise") || s.traits.contains("balmy") { offer(o, r.far(id, o)) } else if !isDeep { offer(o, 300 - Float(r.years - s.born)) } }
        if many("hag", r) > 0 { for (o, s) in r.souls where s.species == "hag" && r.isAlive(o) { let d = r.far(id, o); if d < 60 { offer(o, d + 8) } } }
        return best?.id
    }
    /// To whoever knows what to brew, and then with the cup to whoever needs it.
    func seek(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.has(status: "seeking", id), let ill = folk.patients[id], r.isAlive(ill), isIll(ill, r) else { giveUp(id, r); return .done }
        if folk.remedies.contains(id) { guard let q = r.place(ill) else { giveUp(id, r); return .failed }; r.souls[id]!.task = "Carrying a cup to \(r.say(ill))"; guard walk(id, q, within: 1.6, r) else { return .going }; r.people.order(id, .stay); bring(id, ill, r); return .done }
        if errands[id]?.urge != "horror.seek" { guard let h = helper(id, for: ill, p, r) else { r.cheer(id, -0.1, "Nobody here knows what helps."); return .failed }; begin("horror.seek", id, at: r.place(h) ?? p, who: h, r) }
        let e = errands[id]!; guard let h = e.who, r.isAlive(h), let q = r.place(h) else { return stop(id, .failed) }
        if h != id, !e.isThere, !walk(id, q, within: 1.6, r) { return r.time - e.began > 60 ? stop(id, .failed) : .going }
        guard wait(id, 5, r) else { return .going }; errands[id] = nil; let isHag = r.souls[h]!.species == "hag", isDeep = r.has(ill, "vampirism") || r.has(ill, "lycanthropy"), v = r.souls[h]![.village]
        guard isHag || r.take(.garlic, isDeep ? 2 : 1, from: v) || r.take(.herbs, isDeep ? 4 : 1, from: v) else { r.cheer(id, -0.1, "The jar was empty. We both looked into it."); return .failed }
        r.cheer(id, 0.1, isHag ? "She wanted a button and a secret for it." : "It smells of socks. That is how one knows it works.")
        if ill != id { folk.remedies.insert(id); return .going }
        let wasWolf = r.has(status: "moonfever", id) || r.has(id, "lycanthropy"); heal(id, r, by: h); giveUp(id, r)
        r.record(wasWolf ? "\(r.say(h)) brewed something awful. \(r.say(id)) drank it and no longer growls at spoons." : "\(r.say(h)) looked at the marks on \(r.say(id))’s neck and reached for the strong jar.", 0xF3CF55, at: p, in: .horrors, of: .being(id)); return .done
    }
    private func bring(_ id: BodyID, _ ill: BodyID, _ r: Realm) {
        let isDeep = r.has(ill, "vampirism") || r.has(ill, "lycanthropy"); giveUp(id, r)
        // Some have waited for this cup, and some like it better as it is.
        if veins[ill] != nil, r.has(ill, tag: .cruel) { r.feel(id, for: ill, -0.5); r.cheer(id, -0.4, "It laughed, and asked what I was having."); r.record("\(r.say(id)) brought \(r.say(ill)) a cure. \(r.say(ill)) poured it into the flowers.", 0xA3161C, at: r.place(ill), in: .horrors, of: .being(ill)); return }
        let old = folk.exiles[ill]; heal(ill, r, by: id); r.feel(ill, for: id, 0.4); guard isDeep else { return }
        if let old, r.souls[ill]?[.village] == old, let town = r.groups[old] { r.record("\(r.say(id)) found \(r.say(ill)) and brought a cup of something green. They walked home to \(town.name) together.", 0xF3CF55, at: r.place(ill), in: .horrors, of: .being(ill)) }
        else { r.record("\(r.say(id)) came home with a cup of something green. \(r.say(ill)) is \(r.say(ill)) again.", 0xF3CF55, at: r.place(ill), in: .horrors, of: .being(ill)) }
    }
    /// In the morning, in the mirror.
    func marks(_ r: Realm) {
        for id in bites.keys.sorted() { guard let b = bites[id], r.isAlive(id) else { continue }; let isServant = r.has(status: "enthralled", id)
            // Once the marks have gone, so has the count.
            if !isServant, !r.has(status: "bitten", id) { bites[id] = nil; continue }; guard b.seen != b.n, !isNightKin(id, r), r.has(id, tag: .person), let p = r.place(id) else { continue }; bites[id]!.seen = b.n; let v = r.souls[id]![.village]
            // Nobody believes it the first time, unless the village has reasons.
            guard b.n > 1 || isServant || dread(of: v) >= 1 || r.has(id, "suspicious") else { r.cheer(id, -0.03, "Two small marks. A very tidy mosquito."); continue }
            if b.n == 1 || b.n == 2 && dread(of: v) < 1 { r.record("\(r.say(id)) woke up with two small marks on the neck, and told everybody.", 0xA3161C, at: p, in: .horrors, of: .being(id)) }; frighten(v, 0.35, at: p, r)
            if isServant { if let dear = fondest(of: id, r) { r.cheer(dear, -0.1, "\(r.say(id)) says it is fine. Nobody is that fine."); seekCure(dear, for: id, r) } } else { seekCure(id, for: id, r) }
            if r.take(.garlic, 1, from: v) { let home = r.souls[id]!.home; for o in r.members[v] ?? [] where o == id || home != 0 && r.souls[o]?.home == home { r.afflict(o, "wreathed", for: Realm.year) } } }
    }

    // MARK: The one with the muddy shoes
    /// Mud on the floor, again. At some point it counts the nights.
    func wonder(_ id: BodyID, victims: Int, _ r: Realm) {
        let was = folk.aware[id] ?? 0, now = was + (victims > 0 ? 2 : 1); folk.aware[id] = now; guard was < 2, now >= 2 else { return }
        r.cheer(id, -0.3, "It was never the dog. It was me."); r.remember(id, "Worked out where the mud on the floor comes from", about: nil, at: r.place(id), weight: 0.9); r.afflict(id, "confiding", for: 60)
    }
    /// Tells whoever it trusts most. That is not always the right one.
    func confide(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.has(status: "confiding", id), r.souls[id]!.species != "werewolf" else { return stop(id, .done) }
        if errands[id]?.urge != "horror.confide" { guard let o = fondest(of: id, r), r.far(id, o) < 60 else { r.cure(id, "confiding"); seekCure(id, for: id, r); return .done }; begin("horror.confide", id, at: p, who: o, r) }
        let e = errands[id]!; guard let o = e.who, r.isAlive(o), let q = r.place(o) else { return stop(id, .failed) }
        if !e.isThere, !walk(id, q, within: 1.6, r) { return r.time - e.began > 40 ? stop(id, .failed) : .going }; guard wait(id, 4, r) else { return .going }
        r.cure(id, "confiding"); errands[id] = nil
        if isHarsh(o, r) { r.feel(o, for: id, -0.5); suspects[id] = max(suspects[id] ?? 0, 1.5); r.afflict(id, "unmasked", for: 240); r.record("\(r.say(id)) told \(r.say(o)) about the full moons. By noon the baker knew.", 0xBFD8FF, at: p, in: .horrors, of: .being(id)) }
        else { r.feel(id, for: o, 0.3); r.cheer(id, 0.25, "I told it, and it put the kettle on."); seekCure(o, for: id, r); r.record("\(r.say(id)) told \(r.say(o)) about the full moons. \(r.say(o)) put the kettle on and went to buy rope.", 0xBFD8FF, at: p, in: .horrors, of: .being(id)) }
        return .done
    }
    /// A house with nobody else in it, or a tree a long way out.
    func lockIn(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        if r.has(status: "tethered", id) { r.people.order(id, .stay); return .going }
        guard r.has(status: "wary", id), let s = r.souls[id], s.species != "werewolf" else { r.cure(id, "wary"); return stop(id, .done) }; let towns = r.part(TownsDomain.self)
        let isAlone = s.home != 0 && towns.works(s.home, r) && !(r.members[s[.village]] ?? []).contains { $0 != id && r.souls[$0]?.home == s.home }
        if errands[id]?.urge != "horror.lockin" { let m = r.groups[s[.village]]?.middle ?? p
            let tree = r.land.under(p, Brush(radius: 14)).filter { r.land[$0].growth == .tree && r.land[$0].stage > 80 && !r.land[$0].isBuilt }.max { (simd_distance(r.land.middle($0), m), $0) < (simd_distance(r.land.middle($1), m), $1) }
            begin("horror.lockin", id, at: isAlone ? towns.door(s.home, r) : tree.map(r.land.middle) ?? wilds(s[.village], p, r), r) }
        let e = errands[id]!; guard walk(id, e.at, within: 1.5, r) || r.time - e.began > 12 else { return .going }
        if isAlone, simd_distance(p, e.at) < 2 { towns.enter(id, s.home, "horror.lockin", r) }; r.people.order(id, .stay); r.afflict(id, "tethered", for: untilMorning(r) + 4); r.cheer(id, 0.05, "Three knots. I hope I am bad at knots as a wolf."); return .going
    }

    /// Once a month: what is over is forgotten.
    func settleFolk(_ r: Realm) {
        for id in folk.patients.keys.sorted() where !r.has(status: "seeking", id) { giveUp(id, r) }; for v in folk.robbed.keys where dread[v] == nil { folk.robbed[v] = nil }
        for id in folk.aware.keys where r.souls[id] != nil && !r.has(id, "lycanthropy") { folk.aware[id] = nil }; for id in folk.exiles.keys where !r.has(status: "driven", id) { folk.exiles[id] = nil }; folk.again = folk.again.filter { r.souls[$0] != nil }; errands = errands.filter { r.isAlive($0.key) }
    }
    func forgetFolk(_ id: BodyID) { folk.aware[id] = nil; folk.patients[id] = nil; folk.remedies.remove(id); folk.exiles[id] = nil; folk.posts[id] = nil; folk.again.remove(id); errands[id] = nil }
}
