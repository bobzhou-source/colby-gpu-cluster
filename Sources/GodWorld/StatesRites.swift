import Foundation
import simd
import VoxelEngine
import WorldSim

// Calling the sky down on a village: what drives somebody to it, who stands in the way, what it takes, and what the other side does next.
//
// Two kingdoms at war keep count in `numbers`, each about the other, until the peace:
// "blow.<o>": when they last hurt us. "called.<o>": when we last called something down on them.
// "score.<o>": how often they did it to us, less how often we did it to them. "asked.<o>": when we last asked them for terms.

// MARK: Before
extension StatesDomain {
    /// Rites that fall on everybody in a village, whoever they are.
    static let wrath: Set<String> = ["quake", "embers", "meteor", "storm", "thunder", "mad"]

    /// Hungry or a mere handful, and no match for the soldiers of `k`: nobody there to be afraid of.
    func isBroken(_ v: Ref, for k: Ref, _ r: Realm) -> Bool {
        let men = armyOf[v].flatMap { r.members[$0]?.count } ?? 0
        guard men == 0 || men < soldiers(k, r) else { return false }
        return r.groups[v]?.numbers["famine"] != nil || isCamp(v, r)
    }
    func isBeaten(_ o: Ref, by k: Ref, _ r: Realm) -> Bool {
        let all = villages(of: o, r)
        return !all.isEmpty && all.allSatisfy { isBroken($0, for: k, r) }
    }
    /// Everybody `k` is up against in this war is beaten already.
    func isPointless(_ w: Ref, for k: Ref, _ r: Realm) -> Bool {
        let foes = enemies(of: k, in: w, r)
        return !foes.isEmpty && foes.allSatisfy { isBeaten($0, by: k, r) }
    }
    /// Ready to make peace: the enemy is beaten, or it has been long, or bloody, or it is going badly.
    func isTired(_ k: Ref, of w: Ref, _ r: Realm) -> Bool {
        let x = r.groups[w]!, age = r.years - x.founded
        if x.text == "spite" || x.text == "whisper" { return false }
        if isPointless(w, for: k, r) { return true }
        guard age > 2.5 else { return false }
        if age > 7 || num(w, "dead0", r) + num(w, "dead1", r) > 12 { return true }
        return soldiers(k, r) * 2 < enemies(of: k, in: w, r).reduce(0) { $0 + soldiers($1, r) }
    }
    private func isBesieged(_ k: Ref, by o: Ref, _ r: Realm) -> Bool {
        villages(of: k, r).contains { num($0, "capture", r) > 0 && Ref(num($0, "captor", r)) == o }
    }

    /// What would drive this one to call the sky down on that village. Nil: nothing does.
    /// The same wrong is not answered twice: after a rite it takes a new blow to want another.
    func cause(_ id: BodyID, for u: Ref, _ r: Realm) -> (text: String, weight: Float)? {
        guard let k = r.souls[id]?[.kingdom], let o = r.groups[u]?.parent, o != 0, o != k, !isBroken(u, for: k, r) else { return nil }
        let mine = r.groups[k]?.numbers ?? [:], called = mine["called.\(o)"]
        func isNew(_ year: Double?) -> Bool { year.map { $0 > called ?? -.infinity } ?? false }
        if isBesieged(k, by: o, r), called == nil || isNew(mine["blow.\(o)"]) { return ("They are at the gate", 3) }
        // A kind hand reaches for this only with its back to the wall.
        if isKind(id, r) { return nil }
        if isNew(mine["grudge.killed our king.\(o)"]) { return ("They killed our king", 2) }
        if mine["score.\(o)"] ?? 0 > 0 { return ("They did it to us first", 2) }
        guard called == nil || isNew(mine["blow.\(o)"]) else { return nil }
        if soldiers(o, r) > soldiers(k, r) { return ("They have more spears than we do", 1) }
        if r.has(id, tag: .cruel) { return ("I wanted to see it", 1) }
        return nil
    }

    /// Who will not have it, in a sentence. With the enemy at the gate nobody asks.
    func objection(_ id: BodyID, to u: Ref, _ r: Realm) -> String? {
        guard let s = r.souls[id], let o = r.groups[u]?.parent, !isBesieged(s[.kingdom], by: o, r) else { return nil }
        let k = s[.kingdom], v = s[.village]
        if let priest = folk(v, r).first(where: { $0 != id && r.souls[$0]?.office == "priest" }), !r.has(priest, tag: .cruel) {
            let faith = r.souls[priest]![.religion], theirs = folk(u, r)
            if faith != 0, theirs.reduce(0, { $0 + (r.souls[$1]![.religion] == faith ? 1 : 0) }) * 2 > theirs.count {
                return "\(called(priest, r)) would not light the candles: they hum the same hum over there"
            }
            if num(k, "score.\(o)", r) < 0, isKind(priest, r) || r.regard(priest, id) < 0 {
                return "\(called(priest, r)) locked the candles away and sat on the box"
            }
        }
        if isShunned(id, r) { return "Nobody in \(title(v, r)) would hold a candle for it" }
        let table = r.groups[k]?.parent ?? 0
        if table != 0, let friend = kingdoms(of: table, r).first(where: { $0 != k && !r.isAtWar($0, o) && feeling($0, o, r) > 8 }) {
            return "\(title(friend, r)) has friends over there, and said so at the table"
        }
        return nil
    }
    /// More of the neighbours are against this one than for it.
    private func isShunned(_ id: BodyID, _ r: Realm) -> Bool {
        let others = adults(r.souls[id]?[.village] ?? 0, r).filter { $0 != id }
        return others.reduce(0) { $0 + (r.regard($1, id) < 0 ? 1 : 0) } * 2 > others.count
    }
    /// Those at home who share the faith and mean it. Nil: too few for a rite, most of them have nothing left to give.
    private func choir(_ id: BodyID, _ r: Realm) -> [BodyID]? {
        guard let s = r.souls[id], s[.religion] != 0 else { return nil }
        let all = folk(s[.village], r).filter { r.souls[$0]![.religion] == s[.religion] }, sure = all.filter { r.souls[$0]![.belief] >= 0.4 }
        return sure.count >= 3 && sure.count * 2 > all.count ? sure : nil
    }

    /// Where a rite of war would go, or why it will not.
    func mark(_ p: Plan, _ id: BodyID, _ foes: [Ref], forced: Bool, _ r: Realm) -> (why: String?, target: Subject?) {
        let s = r.souls[id]!, k = s[.kingdom], home = middle(s[.village], r)
        var all = foes.flatMap { villages(of: $0, r) }.sorted { (simd_distance(middle($0, r), home), $0) < (simd_distance(middle($1, r), home), $1) }
        if all.isEmpty { return ("Has no enemy to try it on", nil) }
        if p.id == "lies" {
            all = all.filter { r.groups[r.groups[$0]!.parent]?.seat != $0 }
            if all.isEmpty { return ("The enemy has nobody left to write to", nil) }
        }
        if forced { return (nil, .group(all[0])) }
        all = all.filter { !isBroken($0, for: k, r) }
        if all.isEmpty { return ("There is nobody left there to be afraid of", nil) }
        guard Self.wrath.contains(p.id) else { return (nil, .group(all[0])) }
        guard let u = all.first(where: { cause(id, for: $0, r) != nil }) else { return ("Has no reason to go that far", nil) }
        if let no = objection(id, to: u, r) { return (no, nil) }
        if choir(id, r) == nil { return ("Too few of the faithful would mean it", nil) }
        return (nil, .group(u))
    }
    /// Halfway through, with the candles out: is there still a reason, and does anybody still stand for it?
    func secondThoughts(_ p: Plan, _ x: Group, _ id: BodyID, _ r: Realm) -> String? {
        guard p.needsWar, !x.isTouched, case let .group(u)? = x.target, lives(u, r), let k = r.souls[id]?[.kingdom], r.isAtWar(k, r.groups[u]!.parent) else { return nil }
        func tell(_ line: String) { r.record("\(called(id, r)) \(line).", 0xC9B8F0, at: r.place(id), in: .beliefs, of: .being(id)) }
        if isBroken(u, for: k, r) {
            tell("looked at what was left of \(title(u, r)) and blew out the candles"); return "There was nobody left there to be afraid of"
        }
        guard Self.wrath.contains(p.id) else { return nil }
        if cause(id, for: u, r) == nil { return "The reason for it had gone" }
        guard let no = objection(id, to: u, r) else { return nil }
        tell("wanted the sky to fall on \(title(u, r)). \(no)"); return no
    }
}

// MARK: After
extension StatesDomain {
    /// It came down. The faithful have given what they had, the struck do not forget it, and the neighbours at home look at their ruler.
    func aftermath(_ p: Plan, _ id: BodyID, on u: Ref, _ r: Realm) {
        guard Self.wrath.contains(p.id), let s = r.souls[id], let o = r.groups[u]?.parent, lives(o, r), s[.kingdom] != o else { return }
        let k = s[.kingdom], v = s[.village]
        let isDefence = isBesieged(k, by: o, r), isAnswer = num(k, "score.\(o)", r) > 0, wereBroken = isBroken(u, for: k, r), wasShunned = isShunned(id, r)
        // The price: what the faithful believe in, or half of it and a moonstone.
        let stones = r.groups[v]?.goods[.moonstone] ?? 0
        if stones > 0 { r.groups[v]!.goods[.moonstone] = stones - 1 }
        for x in choir(id, r) ?? [] { need(r, x, .belief, stones > 0 ? -0.3 : -0.6) }

        let mine = num(k, "score.\(o)", r), theirs = num(o, "score.\(k)", r)
        set(k, "called.\(o)", r.years, r); set(k, "score.\(o)", mine - 1, r)
        set(o, "blow.\(k)", r.years, r); set(o, "score.\(k)", theirs + 1, r); set(u, "struck", r.years, r)
        grudge(o, against: k, p.id == "mad" ? "put a voice in our heads" : "called the sky down on us", r)
        for x in folk(u, r) {
            r.feel(x, for: id, -0.5)
            if isAdult(x, r) { r.remember(x, p.id == "mad" ? "Heard the voice that \(called(id, r)) sent to \(title(u, r))" : "Was in \(title(u, r)) when \(called(id, r)) called the sky down on it", about: id, at: r.place(x), weight: 0.8) }
        }
        horror(id, k, u, o, isDefence: isDefence, isAnswer: isAnswer, wereBroken: wereBroken, r)
        if !wasShunned, isShunned(id, r) {
            r.record("After what happened to \(title(u, r)), \(title(v, r)) goes quiet when \(called(id, r)) walks in.", 0xE88A3A, at: middle(v, r), in: .rulers, of: .being(id))
        }
    }
    /// To be saved is one thing and to be even is another. The rest is what one's own side did to people in their houses.
    private func horror(_ id: BodyID, _ k: Ref, _ u: Ref, _ o: Ref, isDefence: Bool, isAnswer: Bool, wereBroken: Bool, _ r: Realm) {
        let hum = official(.religion, of: u, r), isRight = isDefence || isAnswer && !wereBroken
        for x in adults(k, r) where x != id && thinks(x, r) {
            if isDefence { r.feel(x, for: id, 0.1); r.cheer(x, 0.05, "They will think twice about our gate."); continue }
            if r.has(x, tag: .cruel) { r.cheer(x, 0.05, "It was very loud. I liked it."); continue }
            if isRight { r.cheer(x, 0.02, "Now they know what it is like."); continue }
            var shock: Float = 0.35
            if isKind(x, r) { shock += 0.2 }
            if wereBroken { shock += 0.2 }
            if hum != 0, r.souls[x]![.religion] == hum { shock += 0.2 }
            r.feel(x, for: id, -shock)
            r.cheer(x, -shock / 3, wereBroken ? "They were hungry people in small houses. We did that." : "There are children over there. We did that.")
        }
        guard !isRight else { return }
        if ruler(k, r) == id { set(k, "horror", r.years, r) }
        let table = r.groups[k]?.parent ?? 0
        if table != 0 { for friend in kingdoms(of: table, r) where friend != k { grudge(friend, against: k, "went too far", r) } }
    }

    /// A month in a kingdom at war: whoever is beaten, or has had the sky on the roof and fewer spears, asks what it would cost to stop.
    func sue(_ k: Ref, _ id: BodyID, _ r: Realm) {
        for w in wars(of: k, r) {
            let x = r.groups[w]!
            guard lives(w, r), !["spite", "whisper"].contains(x.text), let i = x.sides.firstIndex(where: { $0.contains(k) }),
                  let o = x.sides[1 - i].first(where: { lives($0, r) && !villages(of: $0, r).isEmpty }) else { continue }
            let isLost = isBeaten(k, by: o, r), isSore = num(k, "score.\(o)", r) > 0 && soldiers(k, r) < soldiers(o, r)
            let isProud = r.has(id, "brave") || r.has(id, tag: .cruel)
            guard isLost || isSore && !isProud, r.years - (r.groups[k]!.numbers["asked.\(o)"] ?? -99) >= 1 else { continue }
            set(k, "asked.\(o)", r.years, r)
            // Somebody has to take the pen: a cruel one will not, and whoever is still owed a blow would rather have that, unless he is kind or there is nobody left to hit.
            if let other = boss(o, r), r.has(other, tag: .cruel) || !isLost && !isKind(other, r) && num(o, "score.\(k)", r) > 0 {
                r.record("\(title(k, r)) asked \(title(o, r)) for terms. \(called(other, r)) folded the letter into a boat.", 0xE88A3A, at: middle(k, r), in: .wars, of: .group(w)); continue
            }
            let outcome = "\(title(k, r)) asked for terms, and \(boss(o, r).map { called($0, r) } ?? title(o, r)) took the pen"
            if x.sides[i].filter({ lives($0, r) }).count > 1 {
                // Its friends fight on; this one pays and goes home.
                set(k, "owes.\(o)", r.years + 5, r); set(k, "lostface", r.years, r); quit(w, k, r)
                r.record("\(outcome). \(title(k, r)) is out of the war and will be paying for it for five years.", 0x9FD8CB, at: middle(k, r), in: .wars, of: .group(w))
            } else { endWar(w, outcome, winner: 1 - i, r) }
            return
        }
    }
    /// For a year after the sky fell on it, a village that cannot stand up again loses those who have somewhere else to go.
    func packUp(_ v: Ref, _ k: Ref, _ foes: [Ref], _ r: Realm) {
        guard let t = r.groups[v]?.numbers["struck"], r.years - t < 1, foes.contains(where: { isBroken(v, for: $0, r) }) else { return }
        let all = folk(v, r), free = all.filter { isAdult($0, r) && r.souls[$0]!.office.isEmpty && r.souls[$0]!.job != "soldier" && !r.has($0, "brave") }
        guard let first = free.first(where: { r.has($0, "coward") }) ?? (r.dice.roll() < 0.3 ? r.dice.pick(free) : nil), let s = r.souls[first], let to = refuge(for: first, s, from: v, k, r) else { return }
        let house = all.filter { $0 == first || s.home != 0 && r.souls[$0]!.home == s.home && r.souls[$0]!.office.isEmpty }
        let at = r.place(first)
        for x in house { r.join(x, .village, to); r.souls[x]?.home = 0; r.cheer(x, 0.05, "One bag each, and no candles.") }
        r.record("\(called(first, r))\(house.count > 1 ? " and the whole household" : "") left \(title(v, r)) for \(title(to, r)). The sky stays up there.", 0xE8C79A, at: at, in: .places, of: .being(first))
    }
    private func refuge(for id: BodyID, _ s: Soul, from v: Ref, _ k: Ref, _ r: Realm) -> Ref? {
        let towns = r.part(TownsDomain.self), here = middle(v, r)
        return all(.village).filter { u in
            guard u != v, let x = r.groups[u], !r.isAtWar(k, x.parent), x.numbers["famine"] == nil, r.years - (x.numbers["struck"] ?? -99) >= 1 else { return false }
            return towns.hasRoom(u, r) && canReach(v, u, r) && towns.welcomes(s, to: u, among: folk(u, r), r, id: id)
        }.min { (simd_distance(middle($0, r), here), $0) < (simd_distance(middle($1, r), here), $1) }
    }
    /// Peace: nobody counts any more. What was done stays a grudge.
    func stopCounting(_ a: Ref, _ b: Ref, _ r: Realm) {
        for what in ["blow", "called", "score", "asked"] { set(a, "\(what).\(b)", nil, r); set(b, "\(what).\(a)", nil, r) }
    }
}
