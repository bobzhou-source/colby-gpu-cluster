import Foundation
import simd
import VoxelEngine
import WorldSim

/// How an illness goes about. What it does to a body stands in the status it gives; how it begins by itself is the rule of its entry.
struct Illness { let entry: Entry, status: StatusID, seconds: Double
    /// Chance per second to pass to somebody within `reach`; per bite; and at the death of its bearer, to how many.
    var near: Float = 0, reach: Float = 1.5, bite: Float = 0, atDeath = 0, isForMachines = false
    /// Nobody goes to bed with it, and nobody wastes herbs on it.
    var isHarmless = false
    /// It jumps from one to the next before one's eyes; and it is one of those people keep away from.
    var isCatching: Bool { near >= 0.05 }
    var isFeared: Bool { isCatching || bite > 0 }
    var immunity: TraitID { "immune-" + status } }

struct Outbreak: Codable { var caught = 0, died = 0, isKnown = false, village: Ref = 0, lastCase: Double? }
/// A village that has shut itself to strangers, and why. `last`: when somebody was last seen ill there.
struct Gate: Codable { var illness: String, since, last: Double, caught: Int, died = 0 }

extension Realm {
    func immunityGene(_ id: BodyID) -> Float {
        if let gene = souls[id]?.immunityGene { return gene }
        return Float(Dice.hash(plan.seed ^ 0xA17B, UInt64(id.index) | UInt64(id.generation) << 32) % 10001) / 10000
    }
    // Only the inspector collects labels; transmission and damage take the same path without allocating a list.
    func immunity(_ id: BodyID) -> (value: Float, reasons: [(String, Float)]) {
        var reasons: [(String, Float)] = []
        let value = resistance(id) { if $1 != 0 { reasons.append(($0, $1)) } }
        return (value, reasons)
    }
    func resistance(_ id: BodyID, explain: ((String, Float) -> Void)? = nil) -> Float {
        guard let s = souls[id] else { return 0 }
        var value: Float = 0
        func add(_ label: String, _ amount: Float) { value += amount; explain?(label, amount) }
        let food = s.nutrition ?? s[.food]
        // A strong constitution helps most at the exceptional end. Even fully fed and
        // rested it is resistance, not the specific protection conferred by recovery.
        let gene = immunityGene(id)
        add("Constitution", 0.10); add("Inherited", gene * gene * 0.30)
        add("Recent meals", food * 0.38); if food < 0.3 { add("Undernourished", -0.2 * (1 - food / 0.3)) }
        add("Rest", s[.sleep] * 0.12)
        let age = years - s.born, span = Double(stats(id)[.lifespan])
        if !s.isGrown { add("Still growing", -0.18 * Float(max(0, 1 - age / BodyDomain.grownAt(span)))) }
        else if age > span * 0.75 { add("Old age", -0.16) }
        if s[.warmth] < 0.5 { add("Cold", -(0.5 - s[.warmth]) * 0.3) }
        if s.statuses["wet"] != nil { add("Wet", -0.1) }
        if let health = people.being(id)?.health, health < 1 { add("Wounds", -0.2 * (1 - health)) }
        if s.statuses["bleeding"] != nil { add("Bleeding", -0.1) }
        return max(0, value)
    }
    func illnessDuration(_ id: BodyID, _ status: StatusID, _ seconds: Double) -> Double {
        guard seconds > 0, Illnesses.byStatus[status] != nil else { return seconds }
        return seconds * (1.2 - 0.75 * Double(resistance(id)))
    }
}

enum Illnesses {
    private static func ill(_ id: String, _ name: String, _ line: String, _ status: StatusID, _ seconds: Double, starts: [Rule.If], also: [String] = [], _ shape: (inout Illness) -> Void) -> Illness {
        var i = Illness(entry: Entry(.illness, id, name, line) { $0.rules = [Rule(.always, if: starts, .afflict(status, Float(seconds)))]; $0.affects = ["status." + status, "trait.immune-" + status]; $0.affectedBy = also }, status: status, seconds: seconds); shape(&i); return i }
    static let all: [Illness] = [
        ill("fanfever", "Fan fever", "Hot, cold, hot, cold, and a faint whirring.", "sick", 80, starts: [.chance(0.004), .ground(.taint, above: 0.5), .law("gifts.outbreaks")], also: ["urge.gifts.nurse", "spell.cure"]) { $0.near = 0.07; $0.reach = 1.8 },
        ill("smogcough", "Smog cough", "Sounds like a small dog in a big tin.", "coughing", 45, starts: [.chance(0.01), .age(.smog)], also: ["status.wet", "urge.gifts.rest"]) { $0.near = 0.03 },
        ill("sootfever", "Soot fever", "Sneezes black and sees numbers.", "feverish", 130, starts: [.chance(0.01), .ground(.char, above: 0.5), .status("coughing")], also: ["status.coughing", "spell.cure"]) { $0.near = 0.005 },
        ill("glitch", "The Glitch", "It starts with a stutter and ends with teeth.", "infected", 240, starts: [.chance(0.002), .age(.blackout), .ground(.magic, above: 0.7), .law("gifts.outbreaks")], also: ["spell.cure", "status.glitching"]) { $0.bite = 0.5 },
        ill("yawns", "The Yawns", "Perfectly harmless, up to and including the last day.", "spored", 900, starts: [.chance(0.001), .biome(.toadstool), .law("gifts.outbreaks")], also: ["spell.cure"]) { $0.atDeath = 3; $0.isHarmless = true },
        ill("echo", "Echo", "Answers with what you said yesterday.", "echoing", 60, starts: [.chance(0.002), .biome(.glasswood)], also: ["status.silenced"]) { $0.near = 0.02; $0.reach = 1.2; $0.isHarmless = true },
        ill("rust", "Creaking", "Orange at the joints. Do not say the word near him.", "rusting", 90, starts: [.chance(0.02), .me(.mechanical), .status("wet")], also: ["status.wet", "spell.bloodrain"]) { $0.isForMachines = true }]
    static let byStatus = Dictionary(uniqueKeysWithValues: all.map { ($0.status, $0) })
    static let ids = all.map(\.status)

    private static func sign(_ id: String, _ name: String, _ line: String, _ shape: (inout Entry) -> Void) -> Entry { Entry(.status, id, name, line) { e in e.group = Ailment.illness; e.tags = [.infected]; e.urges["gifts.rest"] = 1; shape(&e)
        e.rules.insert(Rule(.always, if: [.trait("immune")], .cure(id)), at: 0); e.rules.insert(Rule(.always, if: [.trait("regenerates"), .chance(0.05)], .cure(id), .gain("immune-" + id)), at: 0); e.ending.append(.gain("immune-" + id)) } }
    static let signs: [Entry] = [
        sign("sick", "Fan fever", "Shivers in a warm room and leaves everything damp.") { $0.tags = [.infected, .filthy]; $0.times = [.pace: 0.7, .damage: 0.6, .fertility: 0.3]
            $0.rules = [Rule(.always, .health(-1.05, .sickness), .ground(.taint, 0.02, radius: 0)), Rule(.to(.died), .ground(.taint, 0.4, radius: 1))]; $0.ending = [.mood(0.3, "I can taste soup again.")] },
        sign("coughing", "Smog cough", "Conversation is mostly punctuation.") { $0.tags = [.infected, .loud]; $0.times = [.pace: 0.9]; $0.add = [.stealth: -4]; $0.rules = [Rule(.always, .health(-0.25, .sickness)), Rule(.always, if: [.chance(0.04)], .afflict("silenced", 3)), Rule(.always, if: [.law("gifts.illness"), .law("gifts.outbreaks"), .not(.status("feverish")), .age(.smog), .chance(0.03)], .afflict("feverish", 130))]; $0.ending = [.mood(0.05, "Air!")] },
        sign("feverish", "Soot fever", "Argues with the wallpaper, and is losing.") { $0.tags = [.infected, .hot]; $0.times = [.pace: 0.75, .damage: 0.8]; $0.add = [.wits: -2]; $0.rules = [Rule(.always, .health(-0.55, .sickness)), Rule(.always, if: [.chance(0.04)], .afflict("confused", 3)), Rule(.always, if: [.ground(.frost, above: 0.2)], .cure("feverish"))]; $0.ending = [.mood(0.2, "The wallpaper had a point.")] },
        sign("infected", "Glitched blood", "Something in there is buffering.") { $0.times = [.pace: 1.05, .healing: 0]; $0.add = [.loyalty: -5]; $0.rules = [Rule(.always, .health(-0.5, .sickness)), Rule(.always, if: [.chance(0.04)], .afflict("glitching", 4))]; $0.ending = [.mood(0.4, "The stutter is gone. Gone. No, gone.")] },
        sign("spored", "Carrying spores", "Feels fine. Feels, in fact, wonderful.") { $0.tags = [.infected, .plant]; $0.add = [.charm: 1]; $0.urges = [:]; $0.rules = [Rule(.always, if: [.chance(0.01)], .mood(0.03, "I like it here. It is so damp.")), Rule(.to(.died), .ground(.taint, 0.2, radius: 1))] },
        sign("echoing", "Echoing", "Says it again. Says it again.") { $0.tags = [.infected, .loud]; $0.add = [.charm: -2, .diplomacy: -2]; $0.urges = [:]; $0.rules = [Rule(.to(.talked), .mood(-0.02, "I had said that already."))]; $0.ending = [.mood(0.1, "And that is new.")] },
        sign("rusting", "Rusting", "Announces every step.") { $0.tags = [.infected, .metal, .loud]; $0.times = [.pace: 0.6, .haste: 0.8]; $0.add = [.armour: -8]; $0.rules = [Rule(.always, .health(-0.4, .sickness)), Rule(.always, if: [.ground(.heat, above: 0.3)], .cure("rusting"))]; $0.ending = [.mood(0.2, "Smooth as a lift.")] }]
    /// Whoever got over it cannot catch it again for many years; a town that has been through it is a wall.
    static let immunities: [Entry] = zip(all, signs).map { i, s in Entry(.trait, i.immunity, "Over " + s.name.lowercased(), "Had it, hated it, will not be having it again.") { $0.group = "Immunity"; $0.inherited = 0; $0.inborn = 0; $0.urges = ["gifts.nurse": 1.5]; $0.rules = [Rule(.always, if: [.status(i.status)], .cure(i.status)), Rule(.always, if: [.chance(0.0006)], .lose(i.immunity))]; $0.affectedBy = ["illness." + i.entry.id]; $0.affects = ["illness." + i.entry.id] } }
}

extension GiftsDomain {
    /// Passes an illness to somebody, unless something in him says no.
    @discardableResult func infect(_ id: BodyID, _ i: Illness, _ r: Realm) -> Bool { guard r.isAlive(id), let s = r.souls[id], s.statuses[i.status] == nil, !s.isEgg, !s.traits.contains("immune"), !s.traits.contains(i.immunity), let b = r.build(id), !b.tags.contains(.undead) else { return false }
        let isMachine = b.tags.contains(.mechanical) || b.tags.contains(.machine); guard i.isForMachines == isMachine, i.isForMachines || !b.tags.meets([.spirit]) else { return false }
        if s.statuses["shielded"] != nil || b.tags.contains(.holy) && r.dice.roll() < 0.7 { return false }
        r.note(i.entry.key); r.afflict(id, i.status, for: i.seconds); r.counts["caught." + i.entry.id, default: 0] += 1; outbreaks[i.entry.id, default: Outbreak()].caught += 1; outbreaks[i.entry.id]?.lastCase = r.time; if outbreaks[i.entry.id]!.village == 0 { outbreaks[i.entry.id]!.village = s[.village] }; if gates[s[.village]]?.illness == i.entry.id { gates[s[.village]]!.caught += 1 }; return true }

    /// Deliberate inoculation by the hand bypasses exposure, but not acquired immunity.
    func expose(_ id: BodyID, to illness: Illness, chance: Float, _ r: Realm) {
        guard r.isLaw("gifts.illness"), let s = r.souls[id], s.statuses[illness.status] == nil, !s.traits.contains(illness.immunity), !s.traits.contains("immune") else { return }
        let roll = r.dice.roll()
        if roll < chance * 1.4, roll < chance * (1.4 - 1.25 * r.resistance(id)) { infect(id, illness, r) }
    }
    /// Once a second for whoever is ill: to those around him, and indoors to those under the same roof.
    func spread(_ id: BodyID, _ s: Soul, _ r: Realm) { guard let p = r.place(id), let isIn = r.people.being(id)?.isIndoors else { return }
        for i in Illnesses.all where i.near > 0 && s.statuses[i.status] != nil && !(i.status == "echoing" && s.statuses["silenced"] != nil) { let chance = i.near * (s.traits.contains("contagious") ? 3 : 1); var close: [BodyID] = []
            if isIn { let towns = r.part(TownsDomain.self); close = towns.inside[id].flatMap { towns.occupants[$0.thing] }?.filter { $0 != id }.sorted() ?? [] }
            else { r.people.near(p, i.reach) { if $0.id != id, !$0.isDead { close.append($0.id) }; return close.count < 8 } }
            for o in close { expose(o, to: i, chance: chance, r) } }
        if !isIn, r.isLaw("hand.run.gifts"), Illnesses.all.contains(where: { $0.isFeared && s.statuses[$0.status] != nil }) { scare(id, p, r) } }
    /// Would rather not stand beside that one: visibly ill with something he could catch, and nobody of his own.
    func shuns(_ id: BodyID, _ other: BodyID, _ r: Realm) -> Bool {
        guard let o = r.souls[other], !o.statuses.isEmpty, r.isLaw("gifts.illness"), let i = Illnesses.all.first(where: { $0.isFeared && o.statuses[$0.status] != nil }), let s = r.souls[id], r.has(id, tag: .person) else { return false }
        return s.statuses[i.status] == nil && !s.traits.contains(i.immunity) && !s.traits.contains("immune") && s.job != "healer" && s.urge != "gifts.nurse" && s.lover != other && s.friend != other && o.mother != id && o.father != id && s.mother != other && s.father != other }
    /// Those who have nothing urgent to do take a few steps back.
    private func scare(_ id: BodyID, _ p: SIMD2<Float>, _ r: Realm) { var close: [BodyID] = []; r.people.near(p, 3) { if $0.id != id, !$0.isDead { close.append($0.id) }; return close.count < 8 }
        for o in close where r.isAlive(o) && !r.held.contains(o) && !r.driven.contains(o) { guard let s = r.souls[o], !s.isEgg, s.urge != "gifts.avoid", !s.hushed.contains("gifts.avoid"), (s.rests["gifts.avoid"] ?? 0) <= r.time, [nil, .idle, .daily].contains(Lore.urge[s.urge]?.layer), shuns(o, id, r) else { continue }
            jobs[o] = Job(goal: p, until: r.time + 4, who: id, urge: "gifts.avoid"); r.souls[o]!.urge = "gifts.avoid"; let name = r.say(id); r.souls[o]!.task = "Keeping away from \(name)" } }

    // MARK: Care
    func needsCare(_ id: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[id], !s.statuses.isEmpty else { return false }; return Illnesses.all.contains { !$0.isHarmless && s.statuses[$0.status] != nil } }
    /// Those of a village who were ill at the last count, in bed or not.
    func patients(_ village: Ref, _ r: Realm) -> [BodyID] { (sickly[village]?.who ?? []).filter { r.isAlive($0) && needsCare($0, r) } }
    /// Herbs for the ill, a bandage for the others. One way to be nursed, whoever does it. False: no herbs.
    @discardableResult func treat(_ id: BodyID, by healer: BodyID?, from village: Ref, _ r: Realm) -> Bool { guard r.isAlive(id) else { return false }
        if needsCare(id, r) { guard let g = hasHerbs(village, r) else { return false }; r.groups[village]!.goods[g]! -= 1
            if r.dice.roll() < 0.5 { cleanse(id, [Ailment.illness], r); if let healer { r.cheer(healer, 0.1, "They will be all right."); r.souls[healer]?.renown += 1 } } }
        r.mend(id, 15, by: healer); if let healer { r.feel(id, for: healer, 0.3) }; return true }
    /// How many herbs a village wants in store: more, the more lie ill.
    func herbsWanted(_ village: Ref, _ r: Realm) -> Int { 20 + 3 * (sickly[village]?.who.count ?? 0) }
    func isShut(_ village: Ref, _ r: Realm) -> Bool { gates[village] != nil }
    /// Known there as a well that makes people ill.
    func isBad(_ tile: Int, for village: Ref, _ r: Realm) -> Bool { wells[village]?[tile] ?? 0 > 1 }
    /// Somebody has fallen ill after drinking here. Once is bad luck. Twice is the well.
    func blame(_ id: BodyID, _ tile: Int, _ r: Realm) { guard let v = r.souls[id]?[.village], v != 0, let g = r.groups[v] else { return }; let n = (wells[v]?[tile] ?? 0) + 1; wells[v, default: [:]][tile] = n
        if n == 2 { let name = r.say(id); r.record("\(name) is ill too, and drank from the same well. Nobody in \(g.name) touches that water now.", 0x9BD45A, at: r.land.middle(tile), in: .places, of: .being(id)) } }
    /// What a village does about an illness that jumps from one to the next: it notices, shuts itself up, and opens again when it has been quiet for two months.
    func keepGates(_ r: Realm) {
        for v in wells.keys.sorted() { for (tile, n) in wells[v]!.sorted(by: { $0.key < $1.key }) where r.land.under(r.land.middle(tile), Brush(radius: 2)).allSatisfy({ r.land[$0].taint <= 25 }) { wells[v]![tile] = nil; if n > 1, let g = r.groups[v] { r.record("The bad well in \(g.name) is clean again. Somebody brave went first.", 0x9BD45A, at: r.land.middle(tile), in: .places) } }; if wells[v]!.isEmpty || r.groups[v]?.ended != nil { wells[v] = nil } }
        for v in Set(sickly.keys).union(gates.keys).sorted() { guard let g = r.groups[v], g.ended == nil else { gates[v] = nil; continue }
            for i in Illnesses.all where i.isCatching { let n = sickly[v]?.cases[i.status] ?? 0
                if gates[v]?.illness == i.entry.id { if n > 0 { gates[v]!.last = r.time } else if r.time - gates[v]!.last >= Realm.month * 2 { let x = gates.removeValue(forKey: v)!
                    r.record("\(i.entry.name) is over in \(g.name). The gate is open again. \(x.caught) had it, \(x.died == 0 ? "nobody" : "\(x.died)") died of it.", 0xF4F1E6, at: g.middle, in: .disasters, of: .group(v), as: x.died == 0 ? .own : .world) } }
                else if gates[v] == nil, n >= 5 || n >= 2 && n * 8 >= (r.members[v]?.count ?? 0) { gates[v] = Gate(illness: i.entry.id, since: r.time, last: r.time, caught: n)
                    r.record("\(i.entry.name) spreads in \(g.name). The gate is shut to strangers.", 0x9BD45A, at: g.middle, in: .disasters, of: .group(v), as: .own) } } } }
    /// Illnesses that begin by themselves, where the ground, the weather or a crowd invites them.
    func begins(_ id: BodyID, _ r: Realm) { guard r.isLaw("gifts.illness"), r.isLaw("gifts.outbreaks"), let p = r.place(id) else { return }; let m = Moment(me: id, other: nil, at: p, key: "")
        for i in Illnesses.all where i.entry.rules[0].ifs.allSatisfy({ r.holds($0, m) }) { expose(id, to: i, chance: 1, r) }
        if r.has(id, tag: .filthy), r.dice.roll() < 0.02 { var n = 0; r.people.near(p, 3) { if r.has($0.id, tag: .filthy) { n += 1 }; return n < 14 }; if n >= 14 { expose(id, to: Illnesses.byStatus["sick"]!, chance: 1, r) } } }
    /// Hears bites and deaths.
    func sicken(_ t: Tiding, _ r: Realm) { guard let id = t.who else { return }
        if t.event == .talked, r.isLaw("gifts.illness"), let by = t.other, r.has(status: "echoing", by), !r.has(status: "silenced", by) { expose(id, to: Illnesses.byStatus["echoing"]!, chance: 0.4, r) }
        if t.event == .bitten, r.isLaw("gifts.illness"), let by = t.other, let s = r.souls[by] { for i in Illnesses.all where i.bite > 0 && (s.statuses[i.status] != nil || i.status == "infected" && r.has(by, tag: .infected) && r.has(by, tag: .undead)) { expose(id, to: i, chance: i.bite, r) } }
        if t.event == .died, let s = r.souls[id] { for i in Illnesses.all where s.statuses[i.status] != nil { if t.cause == .sickness { outbreaks[i.entry.id, default: Outbreak()].died += 1; if gates[s[.village]]?.illness == i.entry.id { gates[s[.village]]!.died += 1 } }
            if i.atDeath > 0, r.isLaw("gifts.illness"), let p = t.at { var close: [BodyID] = []; r.people.near(p, 3) { if $0.id != id, !$0.isDead { close.append($0.id) }; return close.count < i.atDeath }; for o in close { expose(o, to: i, chance: 1, r) } } } } }
    /// Who is ill now, counted once a second; an outbreak is news when it is five strong and again when it is over.
    func tellOutbreaks(_ r: Realm) { for i in Illnesses.all { guard var o = outbreaks[i.entry.id] else { continue }; let now = ill[i.status] ?? 0
        // A village that has shut its gate has told it already. Among people of no village there is no page to keep it on, so everybody hears.
        if !o.isKnown, now >= 5, !gates.values.contains(where: { $0.illness == i.entry.id }) { o.isKnown = true; outbreaks[i.entry.id] = o; let town = r.groups[o.village]; r.record("\(i.entry.name) spreads\(town.map { " in " + $0.name } ?? "").", 0x9BD45A, at: town?.middle, in: .disasters, of: town.map { .group($0.id) }, as: town == nil ? .world : .own) }
        if now == 0, r.time - (o.lastCase ?? -2) > 1 { if o.isKnown { let town = r.groups[o.village]; r.record("\(i.entry.name) is over: \(o.caught) had it, \(o.died == 0 ? "nobody" : "\(o.died)") died of it.", 0xF4F1E6, in: .disasters, of: town.map { .group($0.id) }, as: town == nil || o.died > 0 ? .world : .own) }; outbreaks[i.entry.id] = nil } } }

    /// Ends every ailment of these groups.
    @discardableResult func cleanse(_ id: BodyID, _ groups: Set<String>, _ r: Realm) -> Int { var n = 0; for k in (r.souls[id]?.statuses.keys.sorted() ?? []) { guard let e = Lore.find(.status, k), groups.contains(e.group) else { continue }; r.cure(id, k); n += 1 }; return n }
}
