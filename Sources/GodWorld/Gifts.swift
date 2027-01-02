import Foundation
import simd
import VoxelEngine
import WorldSim

/// Everything one can have, catch, learn or be given: statuses, things, moves, spells and illnesses. The tables are in the files beside this one.
public final class GiftsDomain: Domain {
    public static let name = "gifts"
    let loose = LooseGear()
    public static let entries: [Entry] = Statuses.all + Illnesses.signs + Illnesses.immunities + Illnesses.all.map(\.entry) + Things.entries + Moves.all + Spells.entries + wants
    public static let laws: [Law] = [Law("gifts.illness", "Nature", "Illness", "Things go around.", true), Law("gifts.outbreaks", "Disasters", "Fevers begin by themselves", "Dirt and crowds are an invitation.", true), Law("gifts.morning", "Nature", "The missing return at Morning", "Everybody the coin sent elsewhere comes back with the next Morning.", true)]

    /// Things on the ground by tile and on the shelves of villages: found again once a second, never saved.
    var lying: [Int: [Ref]] = [:], shelves: [Ref: [Ref]] = [:], barracks: [Ref: Ref] = [:]
    var fights: [BodyID: (foe: BodyID, until: Double)] = [:], judged: [BodyID: Double] = [:], flying: [Flight] = []
    /// Who keeps to fists in a quarrel, until when; and who was hit by mistake, by whom and when.
    var fists: [BodyID: Double] = [:], slips: [BodyID: (by: BodyID, at: Double)] = [:]
    /// Villages shut because of an illness; how often people fell ill after drinking where, by village and tile; and who lay ill where at the last count.
    var gates: [Ref: Gate] = [:], wells: [Ref: [Int: Int]] = [:], sickly: [Ref: Sickly] = [:], counted: [Ref: Sickly] = [:]
    struct Sickly { var cases: [StatusID: Int] = [:], who: [BodyID] = [] }
    /// What is being made and not finished; whose things lie about; and who is carrying one of them home.
    var works: [BodyID: Work] = [:], dropped: [Ref: Dropped] = [:], packs: [Ref: BodyID] = [:]
    struct Work: Codable { var urge: UrgeID, left, last: Double }
    struct Dropped: Codable { var who: BodyID? = nil; var name: String; var village: Ref }
    var outbreaks: [String: Outbreak] = [:], ill: [StatusID: Int] = [:], counting: [StatusID: Int] = [:]
    var puffs: [(Plume, Double)] = [], plumeCount: UInt64 = 0, shown: [BodyID] = [], showing: [BodyID] = []
    var away: [Away] = [], tossed = 0
    struct Job { var goal: SIMD2<Float>, until: Double, who: BodyID? = nil, item: Ref? = nil, spell = "", urge = "" }
    var jobs: [BodyID: Job] = [:]
    /// Things made of fire, found again once a second, so that people notice them before the first hit.
    var blazing: [BodyID] = [], lit: [BodyID] = []
    public init() {}
    public func begin(_ r: Realm) { tidy(r) }

    public func step(_ r: Realm) {
        for t in r.tidings { switch t.event {
            case .hurt, .bitten: wearDown(t, r); react(t, r); sicken(t, r)
            case .talked: sicken(t, r)
            case .died: sicken(t, r); renown(t, r); inherit(t, r); if let id = t.who { jobs[id] = nil; fights[id] = nil }
            case .born: if let id = t.who { arm(id, r) }
            case .spell: study(t, r)
            case .aged: if t.word == Age.morning.rawValue, r.isLaw("gifts.morning"), !away.isEmpty { callBack(r) }
            default: break } }
        let slot = Int(r.steps % 30), fire = !r.part(LandDomain.self).fires.list.isEmpty
        for id in r.rota[slot] { tend(id, r); if !blazing.isEmpty { watchForBlaze(id, r) }; if fire { watchForFire(id, r) } }
        if slot == 0 { tidy(r, age: true); blazing = lit; lit = []; ill = counting; counting = [:]; sickly = counted; counted = [:]; for v in sickly.keys { sickly[v]!.who.sort() }; keepGates(r); works = works.filter { r.isAlive($0.key) }; shown = showing; showing = []; tellOutbreaks(r); judged = judged.filter { r.time - $0.value < 1 }; if !slips.isEmpty { slips = slips.filter { r.time - $0.value.at < 1 } }; jobs = jobs.filter { r.isAlive($0.key) } }
        physics(r) }
    func physics(_ r: Realm) { brawl(r); arrivals(r); if !puffs.isEmpty { puffs.removeAll { $0.1 < r.time } } }

    /// Once per calendar unit: breath and sparks come back, and illness goes its way.
    private func tend(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), let s = r.souls[id] else { return }; let isAsleep = s.statuses["asleep"] != nil
        if s.puff < 1, s.statuses["starving"] == nil { r.souls[id]!.puff = min(1, s.puff + (isAsleep ? 0.12 : 0.04)) }; if s.spark < 1 { r.souls[id]!.spark = min(1, s.spark + (isAsleep ? 0.04 : 0.015) * (s.traits.contains("quickspark") ? 2 : 1)) }
        if s.statuses["burning"] != nil { cryFire(id, r) }
        if r.has(id, tag: .hot), isMadeOfFire(id, r) { lit.append(id)
            // Rain, a river and a bucket are all the same to it.
            if r.has(status: "wet", id) { r.harm(id, 12, .drowning); guard r.isAlive(id) else { return } } }
        if !s.statuses.isEmpty { var isIll = false; for i in Illnesses.all where s.statuses[i.status] != nil { counting[i.status, default: 0] += 1; isIll = true; if s[.village] != 0 { counted[s[.village], default: Sickly()].cases[i.status, default: 0] += 1 } }; if isIll, s[.village] != 0, needsCare(id, r) { counted[s[.village], default: Sickly()].who.append(id) }; if isIll, r.isLaw("gifts.illness") { spread(id, s, r) }
            if showing.count < 48, ["burning", "blessed", "charged", "sick", "frozen", "enchanted"].contains(where: { s.statuses[$0] != nil }) { showing.append(id) } }
        // A few at a time are asked whether something begins with them.
        if (Dice.hash(UInt64(id.index), r.steps / 30) & 3) == 0 { begins(id, r) } }

    public func arts(of id: BodyID, _ r: Realm) -> [String] { guard let t = r.souls[id]?.traits else { return [] }; if t.contains("chosen") { return Moves.all.map(\.id) + Spells.all.keys.sorted() }; var a: [String] = []; if t.contains("fusefiddler") { a.append("throwbomb") }; if t.contains("matchhappy") { a.append("throwtorch") }; return a }

    public func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { guard let s = r.souls[id] else { return }; let n = r.stats(id)
        // The crowd strikes with even blows; what luck and a sure hand add is worked into them.
        t.strength *= max(0.2, min(1, n[.accuracy])) * (1 + max(0, n[.critical]) * max(0, n[.criticalHit] - 1))
        if let i = s.items[.weapon].flatMap({ r.items[$0] }), i.wear > 0, let h = Things.handling[i.kind], let shot = h.shot { t.shot = shot; t.distance = h.range; t.strength *= Float(h.pellets).squareRoot() }
        // At arm's length even a soldier uses his hands.
        if fists[id] != nil { t.shot = nil; t.distance = 0.01 }
        for (k, colour, much, light) in [("frozen", 0x9FE4F2 as UInt32, 0.7 as Float, 0.1 as Float), ("burning", 0xE88A3A, 0.4, 0.8), ("poisoned", 0x9BD45A, 0.45, 0), ("cursed", 0x5D3387, 0.45, 0), ("sick", 0xB7C97A, 0.4, 0), ("infected", 0x6FA08A, 0.35, 0), ("raging", 0xD1493F, 0.5, 0.2), ("blessed", 0xF3CF55, 0.25, 0.5), ("charged", 0x5FC9D6, 0.3, 0.7), ("enchanted", 0xA35BC9, 0.25, 0.4), ("rusting", 0x9A6A43, 0.6, 0), ("invisible", 0xF4F1E6, 0.9, 0)] where s.statuses[k] != nil { t.tint = colour; t.tinted = much; t.glow = max(t.glow, light); break }
        if t.tinted == 0 {
            if s.statuses["coughing"] != nil { t.tint = 0x9AAB84; t.tinted = 0.32 }
            else if s.statuses["feverish"] != nil { t.tint = 0xDE783E; t.tinted = 0.42 }
            else if s.statuses["spored"] != nil { t.tint = 0xB2CD41; t.tinted = 0.4 }
            else if s.statuses["echoing"] != nil { t.tint = 0x63C1C4; t.tinted = 0.4 }
        }
        if s.statuses["shielded"] != nil { t.glow = max(t.glow, 0.5) }
        if let best = s.items.values.compactMap({ r.items[$0] }).max(by: { ($0.rarity.rawValue, $0.id) < ($1.rarity.rawValue, $1.id) }), best.rarity == .legendary { t.glow = max(t.glow, 0.25) } }

    public func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { var out = puffs.map { p, end in var q = p; q.age = Float(max(0, 1 - (end - r.time) / 1.2)); return q }, lamps: [Light] = []
        for id in shown { guard let s = r.souls[id], let b = r.people.being(id), !b.isDead, !b.isIndoors else { continue }; let p = b.place, n = UInt64(id.index) | 0x61F6_0000_0000
            if s.statuses["burning"] != nil { out.append(Plume(id: n, kind: .fire, base: p, reach: [0, 0, 1.1], radius: [0.24, 0.12], strength: 1, rate: 1.5, style: .spark)); let night = LandDomain.firelight(r); if lamps.count < 12, night > 0 { lamps.append(Light(position: p + [0, 0, 0.6], color: 0xE88A3A, radius: 1.45, intensity: night * 0.7)) } }
            else if s.statuses["charged"] != nil || s.statuses["blessed"] != nil || s.statuses["enchanted"] != nil { var x = Plume(id: n, kind: .glow, base: p, reach: [0, 0, 0.9], radius: [0.2, 0.3], strength: 0.4, rate: 0.6, style: .flow); x.color = s.statuses["charged"] != nil ? 0x5FC9D6 : s.statuses["blessed"] != nil ? 0xF3CF55 : 0xA35BC9; out.append(x) }
            else if s.statuses["frozen"] != nil { out.append(Plume(id: n, kind: .steam, base: p, reach: [0, 0, 0.6], radius: [0.2, 0.4], strength: 0.3, rate: 0.4, style: .flow)) }
            else if s.statuses["sick"] != nil { var x = Plume(id: n, kind: .dust, base: p + [0, 0, 0.5], reach: [0, 0, 0.4], radius: [0.1, 0.3], strength: 0.3, rate: 0.5, style: .flow); x.color = 0x9BD45A; out.append(x) } }
        return (out, lamps) }

    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s { case let .being(id): return gearPage(id, r); case let .item(i): return itemPage(i, r)
        case let .group(g): let all = (shelves[g] ?? []).compactMap { r.items[$0] }.sorted { ($0.worth, $1.id) > ($1.worth, $0.id) }; var health: [Page.Line] = []
            if let x = gates[g] { health.append(.init("Shut to strangers", Lore.find(.illness, x.illness)?.name ?? x.illness)) }; if let n = sickly[g]?.who.count, n > 0 { health.append(.init("Ill", "\(n)")) }; for (tile, n) in (wells[g] ?? [:]).sorted(by: { $0.key < $1.key }) where n > 1 { health.append(.init("A well nobody drinks from", link: .tile(tile))) }
            return (health.isEmpty ? [] : [Page.Section("Health", health)]) + (all.isEmpty ? [] : [Page.Section("On the shelves", tab: "Stores", all.prefix(24).map { Page.Line($0.name, bar: $0.wear, colour: Item.colour($0.rarity), link: .item($0.id)) })])
        case let .tile(t): return lying[t]?.isEmpty == false ? [Page.Section("Lying here", lying[t]!.compactMap { r.items[$0] }.map { Page.Line($0.name, bar: $0.wear, colour: Item.colour($0.rarity), link: .item($0.id)) })] : []
        case .world: var lines = Illnesses.all.compactMap { i in outbreaks[i.entry.id].map { o in Page.Line(i.entry.name, "\(ill[i.status] ?? 0) ill, \(o.caught) caught it, \(o.died) dead") } }; if !away.isEmpty { lines.append(Page.Line("Sent elsewhere", "\(away.count)", power: "gifts.callback", control: .button)) }; return lines.isEmpty ? [] : [Page.Section("Going around", tab: "Numbers", lines)]
        default: return [] } }
    public func list(_ l: Layer, _ r: Realm) -> [Page.Line] { switch l { case .items: return itemList(r); case .sickness: return r.souls.keys.sorted().compactMap { id in guard r.isAlive(id), let s = r.souls[id], let i = Illnesses.all.first(where: { s.statuses[$0.status] != nil }) else { return nil }; return Page.Line(s.displayName, i.entry.name, link: .being(id)) }.prefix(200).map { $0 }
        case .favourites: return r.items.values.filter(\.isFavourite).sorted { $0.id < $1.id }.map { Page.Line($0.name, "thing", colour: Item.colour($0.rarity), link: .item($0.id)) }; default: return [] } }
    /// Foul ground in green, whoever carries something in red.
    public func zones(_ l: Layer, _ r: Realm) -> [UInt32]? { guard l == .sickness else { return nil }; var out = [UInt32](repeating: 0, count: r.land.tiles.count); for i in out.indices { let t = r.land.tiles[i].taint; if t > 20 { out[i] = t > 130 ? 0x4E9A45 : 0x9BD45A } }
        for (id, s) in r.souls where !s.statuses.isEmpty && r.isAlive(id) && Illnesses.all.contains(where: { s.statuses[$0.status] != nil }) { if let i = r.place(id).flatMap(r.land.index) { out[i] = 0xD1493F } }; return out }

    struct Kept: Codable { var outbreaks: [String: Outbreak], away: [Away], tossed: Int, shots: [Flight]?, gates: [Ref: Gate]?, wells: [Ref: [Int: Int]]?, works: [BodyID: Work]?, dropped: [Ref: Dropped]? }
    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(Kept(outbreaks: outbreaks, away: away, tossed: tossed, shots: flying, gates: gates, wells: wells, works: works, dropped: dropped)) }
    public func load(_ d: Data, _ r: Realm) throws { let k = try PropertyListDecoder().decode(Kept.self, from: d); outbreaks = k.outbreaks; tossed = k.tossed; away = k.away.map { var a = $0; a.was = nil; a.soul = a.soul.naming { Away.isGhost($0) ? $0 : r.reborn[$0] }; return a }; (jobs, fights, judged, puffs) = ([:], [:], [:], []); (fists, slips) = ([:], [:]); gates = k.gates ?? [:]; wells = k.wells ?? [:]; (sickly, counted, packs) = ([:], [:], [:])
        works = Dictionary(uniqueKeysWithValues: (k.works ?? [:]).compactMap { id, w in r.reborn[id].map { ($0, w) } }); dropped = (k.dropped ?? [:]).mapValues { Dropped(who: $0.who.flatMap { r.reborn[$0] }, name: $0.name, village: $0.village) }
        flying = (k.shots ?? []).compactMap { f in
            guard let by = r.reborn[f.by] else { return nil }
            return Flight(due: f.due, art: f.art, by: by, target: f.target.flatMap { r.reborn[$0] }, at: f.at)
        }
        tidy(r) }

    // MARK: Urges
    private static func want(_ id: String, _ line: String, reads: [String], changes: [String]) -> Entry { Entry(.urge, "gifts." + id, urges.first { $0.id == "gifts." + id }!.name, line) { $0.affectedBy = reads; $0.affects = changes } }
    static let wants: [Entry] = [
        want("helpless", "Nothing to be done about it.", reads: ["status.stunned", "status.frozen", "status.asleep"], changes: ["status.stunned", "status.asleep"]), want("douse", "Water. Any water. Now.", reads: ["status.burning", "quality.burning", "spell.fire", "species.fireElemental"], changes: ["status.burning", "status.wet", "species.fireElemental"]),
        want("flee", "Discretion, at top speed.", reads: ["status.afraid", "status.sneaking"], changes: ["status.fighting", "status.afraid"]), want("stagger", "Left. No, other left.", reads: ["status.confused", "quality.dizzying"], changes: ["status.confused", "status.startled"]), want("fight", "Somebody has it coming.", reads: ["status.angry", "status.mad", "status.raging", "status.tantrum", "status.invisible"], changes: ["status.fighting", "status.angry"]),
        want("craft", "There is a hammer and an idea.", reads: ["status.inspired", "status.nudged"], changes: ["item.sword", "item.armour", "item.ring"]), want("equip", "That one is nicer than mine.", reads: ["item.sword", "item.boots"], changes: ["item.helmet", "item.axe"]), want("repair", "It only needs a small bang here.", reads: ["material.copper", "material.brass"], changes: ["item.hammer", "item.armour"]),
        want("nurse", "Soup, a blanket and a stern look.", reads: ["spell.cure", "status.sick"], changes: Illnesses.all.map { "illness." + $0.entry.id }), want("rest", "Under the blanket until further notice.", reads: ["status.sick", "status.coughing"], changes: ["illness.smogcough", "illness.fanfever"]), want("avoid", "Nothing personal. Stay there.", reads: ["status.sick", "status.infected"], changes: Illnesses.all.filter(\.isFeared).map { "illness." + $0.entry.id }),
        want("cast", "Fingers are tingling. Might as well.", reads: Spells.all.keys.sorted().map { "spell." + $0 }, changes: ["status.spent", "spell.cure"]), want("pinch", "It was practically falling out of the pocket.", reads: ["status.invisible", "status.sneaking"], changes: ["status.sneaking", "status.angry"]),
        want("give", "Wrapped it twice.", reads: ["status.inlove", "item.ring"], changes: ["status.crying", "status.angry", "status.inlove"]), want("train", "The straw man has it coming.", reads: ["quality.commanding", "status.nudged"], changes: Moves.trained.map { "move." + $0 })]
    public static let urges: [Urge] = [
        Urge("gifts.helpless", "out of action", "Cannot move until it passes.", .now, weight: 30, rest: 0, common: false), Urge("gifts.douse", "looking for water", "Is on fire, or too near something that is, and would rather not be.", .now, weight: 10, rest: 1, common: false),
        Urge("gifts.flee", "running away", "Gets away from what frightens.", .now, weight: 6, rest: 2, common: false), Urge("gifts.stagger", "staggering about", "Goes somewhere, for no reason.", .now, weight: 3, rest: 1, common: false), Urge("gifts.fight", "fighting", "Goes for whoever deserves it.", .pressing, weight: 4, rest: 3, common: false),
        Urge("gifts.cast", "casting a spell", "Helps along whatever is near with a spell.", .wish, weight: 1, rest: 12, common: false, if: [.not(.status("spent")), .not(.status("silenced"))]), Urge("gifts.nurse", "nursing the sick", "Takes herbs to somebody ill.", .wish, weight: 1, rest: 25, if: [.me(.person), .not(.me(.child)), .not(.status("sick")), .not(.status("feverish")), .not(.status("infected")), .not(.me(.undead))]),
        Urge("gifts.rest", "resting in bed", "Stays warm and takes herbs until it is over.", .wish, weight: 3, rest: 15, common: false), Urge("gifts.avoid", "keeping a distance", "Takes a few steps back from somebody ill.", .daily, weight: 0, rest: 6, common: false), Urge("gifts.equip", "fetching something better", "Takes up a better thing from the ground or the store, or brings home what was left lying.", .wish, weight: 1, rest: 20, if: [.me(.person), .not(.me(.child)), .not(.me(.undead))]), Urge("gifts.repair", "mending gear", "Mends what is worn.", .wish, weight: 1, rest: 45, if: [.me(.person), .not(.me(.child))]),
        Urge("gifts.craft", "making something", "Makes a weapon, clothes or a jewel from what the village has.", .daily, weight: 0.5, rest: 60, if: [.me(.person), .not(.me(.child))]), Urge("gifts.pinch", "eyeing somebody's pockets", "Takes what is worth taking.", .daily, weight: 1, rest: 50, if: [.me(.thief)]),
        Urge("gifts.give", "giving a present", "Gives something to somebody dear.", .daily, weight: 0.25, rest: 120, if: [.me(.person), .not(.me(.child))]), Urge("gifts.train", "training", "Practises on the straw man and learns moves.", .daily, weight: 0.3, rest: 80, if: [.me(.person), .not(.me(.child))])]

    private func go(_ id: BodyID, _ p: SIMD2<Float>, run: Bool = false, _ r: Realm) { if let q = r.people.footing(near: p) { r.people.order(id, .go(q, run: run)) } }
    private func set(_ id: BodyID, _ goal: SIMD2<Float>, _ seconds: Double, who: BodyID? = nil, item: Ref? = nil, spell: String = "", _ r: Realm) -> Pursuit { jobs[id] = Job(goal: goal, until: r.time + seconds, who: who, item: item, spell: spell); go(id, goal, r); return .going }
    private func end(_ id: BodyID, _ p: Pursuit) -> Pursuit { jobs[id] = nil; return p }
    func hasHerbs(_ v: Ref, _ r: Realm) -> Good? { [Good.herbs, .garlic, .tea, .honey].first { r.groups[v]?.goods[$0] ?? 0 > 0 } }
    private func workplace(_ id: BodyID, _ s: Soul, _ r: Realm) -> SIMD2<Float>? { let v = s[.village]; guard v != 0, let g = r.groups[v], g.ended == nil else { return nil }; let towns = r.part(TownsDomain.self); return s.home != 0 && towns.works(s.home, r) ? towns.door(s.home, r) : g.middle }
    /// Is he where he wanted to be? If not, he goes on, until his patience is at an end.
    private func isThere(_ id: BodyID, _ j: Job, within d: Float, _ r: Realm) -> Bool { r.part(TownsDomain.self).walk(id, j.goal, within: d, r) }
    /// Work that takes a while. Whatever comes between, it goes on where it was left.
    private func isFinished(_ urge: UrgeID, _ id: BodyID, takes: Double, _ r: Realm) -> Bool { var w = works[id] ?? Work(urge: urge, left: takes, last: r.time); if w.urge != urge { w = Work(urge: urge, left: takes, last: r.time) }
        if jobs[id]!.spell != "at work" { jobs[id]!.spell = "at work"; w.last = r.time }; w.left -= min(1, r.time - w.last); w.last = r.time; jobs[id]!.until = r.time + 30; works[id] = w.left > 0 ? w : nil; return w.left <= 0 }

    /// Burning people need the nearest *bank*, not the centre of a lake.
    private func refuge(_ id: BodyID, _ p: SIMD2<Float>, _ source: SIMD2<Float>, _ r: Realm) -> SIMD2<Float>? {
        var best: SIMD2<Float>?, score = -Float.infinity
        for i in r.land.under(p, Brush(radius: 4)) {
            let t = r.land[i]; if t.isBarred || t.isBuilt || t.isSwum || t.fire != 0 || t.cover == .solder { continue }
            let q = r.land.middle(i), away = simd_distance(q, source) - simd_distance(q, p) * 0.25
            guard away > score, r.people.footing(near: q) != nil else { continue }
            score = away; best = q
        }
        return best
    }
    private func mobile(_ id: BodyID, _ s: Soul, _ r: Realm) -> Bool {
        !s.isEgg && s.statuses["mindless"] == nil && !r.held.contains(id) && !r.driven.contains(id) && !s.hushed.contains("gifts.douse") &&
        !["stunned", "frozen", "snared", "petrified", "held", "rooting", "staked", "basketed"].contains { s.statuses[$0] != nil }
    }
    func escapeFire(_ id: BodyID, from source: SIMD2<Float>, _ r: Realm) {
        guard r.isLaw("hand.run.gifts"), let s = r.souls[id], mobile(id, s, r), s.statuses["burning"] == nil,
              s.urge != "gifts.douse", let p = r.place(id), let safe = refuge(id, p, source, r) else { return }
        r.cure(id, "asleep"); r.afflict(id, "afraid", for: 3)
        jobs[id] = Job(goal: safe, until: r.time + 3, urge: "gifts.douse")
        r.souls[id]?.urge = "gifts.douse"; r.souls[id]?.task = "Escaping the flames"
        go(id, safe, run: true, r)
    }
    /// The walking terrain knows about cliffs and water, not this moment's fire.
    /// Watch the next stride, including a fire that started after a trip began.
    private func watchForFire(_ id: BodyID, _ r: Realm) {
        guard r.isAlive(id), let s = r.souls[id], s.statuses["burning"] == nil, !s.traits.contains("fireproof"),
              s.urge != "gifts.douse", let b = r.people.being(id), !b.isIndoors, r.has(id, tag: .person) else { return }
        let p = SIMD2(b.place.x, b.place.y), step = SIMD2(b.velocity.x, b.velocity.y)
        guard let i = r.land.index(p) else { return }
        var fire = i
        if r.land[i].fire == 0 {
            if simd_length_squared(step) > 0.01 {
                let stride = step / max(1, simd_length(step) / 1.5)
                if let near = r.land.index(p + stride * 0.5), r.land[near].fire > 0 { fire = near }
                else if let far = r.land.index(p + stride), r.land[far].fire > 0 { fire = far }
                else { return }
            } else {
                // Whoever stands, works or sleeps here does not wait until it has crept under him. A fire crew is there for it.
                guard s.urge != "towns.quench" else { return }
                r.land.around(i) { if r.land[$0].fire > 0 { fire = $0 } }
                guard fire != i else { return }
            }
        }
        let source = r.land.middle(fire)
        r.part(TownsDomain.self).alarm(at: source, r)
        if s.urge == "towns.quench" && fire != i { r.people.order(id, .stay); return }
        escapeFire(id, from: source, r)
    }
    /// Not somebody who has caught fire, but something that is one.
    func isMadeOfFire(_ id: BodyID, _ r: Realm) -> Bool {
        guard let s = r.souls[id], let tags = Lore.find(.species, s.species)?.tags else { return false }
        return tags.contains(.hot) && tags.contains(.bright) && tags.contains(.monster) && !r.has(id, tag: .person)
    }
    /// Nobody in his right mind lays hands on a thing made of fire, unless fire does nothing to him or he can hit it from afar.
    func isTooHot(_ foe: BodyID, for id: BodyID, _ r: Realm) -> Bool {
        guard isMadeOfFire(foe, r), let s = r.souls[id], fears(id, s, r) else { return false }
        return s.items[.weapon].flatMap { r.items[$0] }.flatMap { Things.handling[$0.kind]?.shot } == nil
    }
    private func fears(_ id: BodyID, _ s: Soul, _ r: Realm) -> Bool {
        r.has(id, tag: .person) && !r.has(id, tag: .undead) && !s.traits.contains("fireproof") && ["mad", "raging", "tantrum"].allSatisfy { s.statuses[$0] == nil }
    }
    private func blaze(near p: SIMD2<Float>, within far: Float, _ r: Realm) -> (id: BodyID, at: SIMD2<Float>)? {
        var found: (id: BodyID, at: SIMD2<Float>)?, best = far
        for x in blazing where r.isAlive(x) { if let q = r.place(x), case let d = simd_distance(p, q), d < best { found = (x, q); best = d } }
        return found
    }
    private static let facing: Set<String> = ["clear", "fetch", "throw"]
    /// A fire elemental throws its fire eight steps. Whoever sees one coming fetches water if there is some at hand, and otherwise gets out of its reach.
    private func watchForBlaze(_ id: BodyID, _ r: Realm) {
        guard r.isAlive(id), let s = r.souls[id], s.statuses["burning"] == nil, s.urge != "hand.heed",
              s.urge != "gifts.douse" || !Self.facing.contains(jobs[id]?.spell ?? ""), let b = r.people.being(id), !b.isIndoors else { return }
        let p = SIMD2(b.place.x, b.place.y), towns = r.part(TownsDomain.self)
        guard let (foe, at) = blaze(near: p, within: 9, r), fears(id, s, r), mobile(id, s, r), r.regard(id, foe) < 0.2 else { return }
        let isFit = towns.canFightFire(id, s, r)
        guard !isFit || isTooHot(foe, for: id, r) else { return }
        let name = r.souls[foe].flatMap { Lore.find(.species, $0.species)?.name } ?? "fire", job: Job, task: String
        if isFit, let w = waterside(near: p, for: id, r), simd_distance(w, p) <= (s.job == "firefighter" ? 15 : 7), simd_distance(w, at) > 3 {
            job = Job(goal: w, until: r.time + 12, who: foe, spell: "fetch", urge: "gifts.douse"); task = "Fetching water for the \(name)"
        } else if let safe = refuge(id, p, at, r), simd_distance(safe, at) > simd_distance(p, at) + 0.5 {
            job = Job(goal: safe, until: r.time + 4, who: foe, spell: "clear", urge: "gifts.douse"); task = "Running from the \(name)"
        } else { return }
        r.cure(id, "asleep"); if job.spell == "clear" { r.afflict(id, "afraid", for: 3) }
        fights[id] = nil; jobs[id] = job; r.souls[id]?.urge = "gifts.douse"; r.souls[id]?.task = task
        go(id, job.goal, run: true, r)
    }
    private func face(_ id: BodyID, _ foe: BodyID, _ j: Job, _ p: SIMD2<Float>, _ r: Realm) -> Pursuit {
        guard r.time < j.until, r.isAlive(foe), let q = r.place(foe), case let d = simd_distance(p, q), d < 20 else { return end(id, .done) }
        switch j.spell {
        case "fetch" where d >= 2.5:
            if simd_distance(j.goal, p) >= 1.25 { go(id, j.goal, run: true, r); return .going }
            jobs[id] = Job(goal: q, until: r.time + 10, who: foe, spell: "throw"); return .going
        case "throw":
            if d > 4 { go(id, q, run: true, r); return .going }
            r.people.order(id, .stay); splash(foe, q, by: id, r); return end(id, .done)
        default:
            guard d < 12 else { return end(id, .done) }
            if j.spell == "clear", simd_distance(j.goal, p) > 0.6 { go(id, j.goal, run: true, r); return .going }
            guard let safe = refuge(id, p, q, r), simd_distance(safe, q) > d + 0.5 else { return end(id, .failed) }
            jobs[id] = Job(goal: safe, until: r.time + 4, who: foe, spell: "clear"); go(id, safe, run: true, r); return .going
        }
    }
    /// A bucket over it and over the ground it has lit.
    private func splash(_ foe: BodyID, _ q: SIMD2<Float>, by id: BodyID, _ r: Realm) {
        if !r.has(status: "wet", foe), let name = r.souls[foe].flatMap({ Lore.find(.species, $0.species)?.name }) { r.record("\(r.say(id)) threw a bucket of water over the \(name).", 0x5AA0E0, at: q, in: .places, of: .being(id), as: .first("bucket")) }
        r.afflict(foe, "wet", for: 6)
        for i in r.land.under(q, Brush(radius: 1)) where !r.land[i].soil.isSea { r.land.edit(i) { $0.fire = 0; $0.water = max($0.water, 30) } }
    }
    private func cryFire(_ id: BodyID, _ r: Realm) {
        guard let p = r.place(id), let s = r.souls[id], r.has(id, tag: .person), !s.traits.contains("fireproof") else { return }
        if r.isLaw("hand.run.towns") { r.part(TownsDomain.self).alarm(at: p, r) }
        if mobile(id, s, r), s.urge != "gifts.douse" || jobs[id]?.who != nil {
            r.cure(id, "asleep"); jobs[id] = nil; r.souls[id]?.urge = "gifts.douse"; r.souls[id]?.task = "Putting out the flames"
        }
        var found = false
        for (o, _) in r.around(p, 4, most: 12) where o != id && r.isAlive(o) {
            guard let x = r.souls[o], mobile(o, x, r), r.has(o, tag: .person), x.statuses["burning"] == nil else { continue }
            if !x.isGrown || x.traits.contains("coward") || (r.people.being(o)?.health ?? 0) < 0.4 { escapeFire(o, from: p, r); continue }
            if jobs[o]?.who == id && x.urge == "gifts.douse" { found = true }
            guard !found, x.urge != "towns.quench", Lore.urge[x.urge]?.layer != .now, r.regard(o, id) >= 0 else { continue }
            jobs[o] = Job(goal: p, until: r.time + 4, who: id, urge: "gifts.douse"); found = true
            let name = r.say(id)
            r.souls[o]?.urge = "gifts.douse"; if r.souls[o] != nil { r.souls[o]!.task = "Helping \(name) put out the flames" }
        }
    }
    /// The village's well or shore, or else the bank of whatever water lies within seven steps.
    private func waterside(near p: SIMD2<Float>, for id: BodyID, _ r: Realm) -> SIMD2<Float>? {
        if let well = r.part(TownsDomain.self).waterForFire(id, at: p, r) { return well }
        var bank: SIMD2<Float>?, distance: Float = .infinity
        for i in r.land.under(p, Brush(radius: 7)) where r.land[i].isSwum && !r.land[i].isBuilt {
            r.land.around(i) { k in
                let q = r.land.middle(k), d = simd_distance_squared(q, p)
                if d < distance, !r.land[k].isSwum, r.land[k].fire == 0, r.people.footing(near: q) != nil { bank = q; distance = d }
            }
        }
        return bank
    }
    private func douse(_ id: BodyID, _ s: Soul, _ p: SIMD2<Float>, _ job: Job?, _ r: Realm) -> Pursuit {
        guard mobile(id, s, r) else { return end(id, .failed) }
        if s.statuses["burning"] == nil {
            if let j = job, let foe = j.who, Self.facing.contains(j.spell) { return face(id, foe, j, p, r) }
            guard let j = job, r.time < j.until else { return end(id, .done) }
            guard let v = j.who else { if simd_distance(j.goal, p) < 0.6 { return end(id, .done) }; go(id, j.goal, run: true, r); return .going }
            guard r.isAlive(v), r.has(status: "burning", v), let q = r.place(v) else { return end(id, .done) }
            if simd_distance(p, q) > 1.6 {
                if let i = r.land.index(q), r.land[i].fire == 0 { go(id, q, run: true, r) }
                return .going
            }
            r.cure(v, "burning"); r.feel(v, for: id, 0.3); r.people.order(id, .stay)
            r.record("\(r.say(id)) beat out the flames on \(r.say(v)).", 0xE88A3A, at: p, in: .places, of: .being(v), as: .own); return end(id, .done)
        }
        if let j = job, j.who == nil, r.time < j.until, simd_distance(j.goal, p) > 1.25 { return .going }
        let water = waterside(near: p, for: id, r)
        if let water, simd_distance(water, p) < 1.25 { r.cure(id, "burning"); r.afflict(id, "wet", for: 20); return end(id, .done) }
        if let water, simd_distance(water, p) <= 7 { jobs[id] = Job(goal: water, until: r.time + 3); go(id, water, run: true, r); return .going }
        // No use in rolling at the feet of what lit him.
        if let (_, at) = blaze(near: p, within: 3, r), r.has(id, tag: .person), let q = refuge(id, p, at, r), simd_distance(q, at) > simd_distance(p, at) + 0.5 {
            jobs[id] = Job(goal: q, until: r.time + 2); go(id, q, run: true, r); return .going
        }
        if let i = r.land.index(p), r.land[i].fire == 0, r.land[i].cover != .solder, r.has(id, tag: .person) {
            r.people.order(id, .stay)
            if job?.spell == "roll" { r.cure(id, "burning"); return end(id, .done) }
            jobs[id] = Job(goal: p, until: r.time + 1, spell: "roll"); return .going
        }
        if let q = refuge(id, p, p, r) { jobs[id] = Job(goal: q, until: r.time + 2); go(id, q, run: true, r) }
        return .going
    }

    public func pursue(_ urge: UrgeID, _ id: BodyID, _ r: Realm) -> Pursuit { guard let s = r.souls[id], let p = r.place(id) else { return .failed }; let job = jobs[id].flatMap { $0.urge == urge && $0.until + 5 > r.time ? $0 : nil }, isNew = job == nil; if isNew { jobs[id] = nil }; defer { jobs[id]?.urge = urge }
        switch urge {
        case "gifts.helpless": if s.statuses["asleep"] != nil { r.people.order(id, .sleep); return .going }; guard ["stunned", "frozen", "rooting"].contains(where: { s.statuses[$0] != nil }) else { return .done }; r.people.order(id, .stay); return .going
        case "gifts.douse": return douse(id, s, p, job, r)
        case "gifts.flee": guard s.statuses["afraid"] != nil, s.statuses["drowning"] == nil else { return .done }; if let f = r.lastBlow[id]?.by ?? fights[id]?.foe, let q = r.people.being(f), r.isAlive(f), simd_distance(SIMD2(q.place.x, q.place.y), p) < 12 { if let x = r.part(BodyDomain.self).shelter(id, s, p, from: SIMD2(q.place.x, q.place.y), r), simd_distance(x.at, p) > 1.5 { go(id, x.at, run: true, r) } else { r.people.order(id, .flee(q.place)) } }
            else if let q = r.part(RuinDomain.self).fright(near: p, r) { jobs[id] = nil; r.people.order(id, .flee(SIMD3(q, r.people.being(id)?.place.z ?? 0))) } else if isNew || r.time > job!.until { let a = r.dice.roll() * 6.28; jobs[id] = Job(goal: p, until: r.time + 2); go(id, p + SIMD2(cos(a), sin(a)) * 6, run: true, r) }; fights[id] = nil; return .going
        case "gifts.stagger": guard s.statuses["confused"] != nil, s.statuses["drowning"] == nil else { return .done }; if isNew || r.time > job!.until { let a = r.dice.roll() * 6.28; jobs[id] = Job(goal: p, until: r.time + 0.8); go(id, p + SIMD2(cos(a), sin(a)) * 1.5, r) }; return .going
        case "gifts.fight": guard ["fighting", "angry", "mad", "raging", "tantrum"].contains(where: { s.statuses[$0] != nil }) else { return .done }; if let f = job?.who, r.isAlive(f), let q = r.place(f), simd_distance(p, q) < 14 { if isBeaten(f, by: id, r) { settle(id, f, r); return end(id, .done) }; goFor(f, id, r); if simd_distance(p, q) < 2, fights[id] == nil, !r.has(status: "fighting", id) { engage(id, f, r) }; return .going }
            guard let f = enemy(id, r) else { return end(id, .failed) }; jobs[id] = Job(goal: p, until: r.time + 20, who: f); goFor(f, id, r); return .going
        case "gifts.cast": if isNew { guard let e = errand(for: id, r) else { return .failed }; let d = simd_distance(p, e.at), range = Spells.all[e.spell]!.range; if d <= range, cast(e.spell, by: id, on: e.on, at: e.at, r) { return .done }; return set(id, e.at, 10, who: e.on, spell: e.spell, r) }
            let at = job!.who.flatMap(r.place) ?? job!.goal; if simd_distance(p, at) <= Spells.all[job!.spell]!.range, cast(job!.spell, by: id, on: job!.who, at: at, r) { return end(id, .done) }; if r.time > job!.until { return end(id, .failed) }; go(id, at, r); return .going
        case "gifts.avoid": guard let w = job?.who, r.isAlive(w), let q = r.place(w), r.time < job!.until, simd_distance(p, q) < 5, r.people.being(w)?.isIndoors == false else { return end(id, .done) }; r.people.order(id, .flee(SIMD3(q, r.people.being(id)?.place.z ?? 0))); return .going
        case "gifts.nurse": let v = s[.village]; if isNew { guard hasHerbs(v, r) != nil else { return .failed }; var who: BodyID?; r.people.near(p, 9) { b in if b.id != id, !b.isDead, r.isAlive(b.id), needsCare(b.id, r), r.regard(id, b.id) > -0.1 { let isUrgent = r.has(status: "brimming", b.id); if who == nil || isUrgent { who = b.id }; return !isUrgent }; return true }
                // The others lie in bed.
                if who == nil { var near: Float = 25; for o in patients(v, r) where o != id { if let q = r.place(o), case let d = simd_distance(p, q), d < near, r.regard(id, o) > -0.1 { who = o; near = d } } }; guard let who else { return .failed }; return set(id, r.place(who) ?? p, 25, who: who, r) }
            guard let w = job!.who, r.isAlive(w), let q = r.place(w), r.time < job!.until else { return end(id, .failed) }; if simd_distance(p, q) > 1.1 { go(id, q, r); return .going }
            guard needsCare(w, r) else { return end(id, .done) }; return end(id, treat(w, by: id, from: v, r) ? .done : .failed)
        case "gifts.rest": guard needsCare(id, r) else { return end(id, .done) }; let towns = r.part(TownsDomain.self), isHoused = s.home != 0 && towns.works(s.home, r); if isNew { jobs[id] = Job(goal: isHoused ? towns.door(s.home, r) : r.groups[s[.village]]?.middle ?? p, until: r.time + 30) }; let j = jobs[id]!
            if j.spell != "in bed" { guard towns.inside[id] != nil || isThere(id, j, within: 0.9, r) else { return r.time < j.until ? .going : end(id, .failed) }; if isHoused { towns.enter(id, s.home, urge, r) } else { r.people.order(id, .stay) }; jobs[id] = Job(goal: p, until: r.time + 14, spell: "in bed"); return .going }
            if r.time < j.until { return .going }; r.mend(id, 8); if let g = hasHerbs(s[.village], r) { r.groups[s[.village]]!.goods[g]! -= 1; if r.dice.roll() < 0.35 { cleanse(id, [Ailment.illness], r) } }
            // Stays until it is over, and gets up to eat.
            guard needsCare(id, r), s[.food] > 0.4 else { return end(id, .done) }; jobs[id]!.until = r.time + 14; return .going
        case "gifts.equip": if isNew { var best: (Ref, Float, SIMD2<Float>)?; func see(_ k: Ref, _ at: SIMD2<Float>, _ holder: Item.Holder) { guard let i = r.items[k], i.holder == holder, canHold(id, i, r) else { return }; let gain = value(k, r) - value(s.items[i.slot], r) * 1.15 - 1; if gain > best?.1 ?? 0 { best = (k, gain, at) } }
                if let g = r.groups[s[.village]] { for k in shelves[s[.village]] ?? [] { see(k, g.middle, .group(s[.village])) } }; var left: (Ref, Int)?; if !lying.isEmpty { for t in r.land.under(p, Brush(radius: 5)) { for k in lying[t] ?? [] { see(k, r.land.middle(t), .ground(t)); if left == nil, let i = r.items[k], mayTake(id, i, r) { left = (k, t) } } } }
                guard let b = best else { guard let left else { return .failed }; return set(id, r.land.middle(left.1), 25, item: left.0, spell: "for home", r) }; return set(id, b.2, 25, item: b.0, r) }
            if job!.spell == "for home" { guard isThere(id, job!, within: 1.3, r) else { return r.time < job!.until ? .going : end(id, .failed) }; if let k = job!.item, packs[k] == nil, case .ground? = r.items[k]?.holder { pack(k, id, r) }; return end(id, .done) }
            guard let k = job!.item, let i = r.items[k] else { return end(id, .failed) }; let at: SIMD2<Float>?
            switch i.holder { case .being: at = nil; case let .group(v): at = v == s[.village] ? r.groups[v]?.middle : nil; case let .ground(t): at = r.land.middle(t) }
            guard at == job!.goal, canHold(id, i, r), value(k, r) > value(s.items[i.slot], r) else { return end(id, .failed) }; if !isThere(id, job!, within: 1.6, r) { return r.time < job!.until ? .going : end(id, .failed) }; swap(id, k, r); r.cheer(id, 0.05, "This suits me."); return end(id, .done)
        case "gifts.repair": if isNew { guard s.items.values.contains(where: { r.items[$0].map { $0.wear < 0.5 && r.groups[s[.village]]?.goods[Lore.find(.material, $0.material)?.takes.keys.first ?? .wood] ?? 0 > 0 } ?? false }), let w = workplace(id, s, r) else { return .failed }; return set(id, w, 25, r) }
            if !isThere(id, job!, within: 1.6, r) { return r.time < job!.until ? .going : end(id, .failed) }; return end(id, repair(by: id, village: s[.village], r) ? .done : .failed)
        case "gifts.craft": if isNew { guard let w = workplace(id, s, r), !(r.groups[s[.village]]!.goods.isEmpty) else { return .failed }; return set(id, w, 30, r) }
            guard isThere(id, job!, within: 1.6, r) else { return r.time < job!.until ? .going : end(id, .failed) }; guard isFinished(urge, id, takes: 6, r) else { return .going }
            return end(id, craft(by: id, village: s[.village], r) == nil ? .failed : .done)
        case "gifts.pinch": if isNew { var who: BodyID?, best: Float = 6; r.people.near(p, 9) { b in guard b.id != id, !b.isDead, let o = r.souls[b.id], r.regard(id, b.id) < 0.5 else { return true }; let w = max(Float(o.money), o.items.values.map { value($0, r) }.max() ?? 0); if w > best { (who, best) = (b.id, w) }; return true }; guard let who else { return .failed }; return set(id, r.place(who)!, 15, who: who, r) }
            guard let w = job!.who, r.isAlive(w), let q = r.place(w), r.time < job!.until else { return end(id, .failed) }; if simd_distance(p, q) > 1 { go(id, q, r); return .going }; pinch(id, w, r); return end(id, .done)
        case "gifts.give": if isNew { guard s.money >= 5 || shelves[s[.village]] != nil else { return .failed }; var who: BodyID?; r.people.near(p, 9) { b in guard b.id != id, !b.isDead, r.isAlive(b.id) else { return true }; if b.id == s.lover || b.id == s.friend || r.regard(id, b.id) > 0.6 { who = b.id }; return who == nil }; guard let who, s.money >= 5 || spare(for: who, s, r) != nil else { return .failed }; return set(id, r.place(who)!, 15, who: who, r) }
            guard let w = job!.who, r.isAlive(w), let q = r.place(w), r.time < job!.until else { return end(id, .failed) }; if simd_distance(p, q) > 1.1 { go(id, q, r); return .going }
            if let k = spare(for: w, s, r) { swap(w, k, r) } else if r.souls[id]!.money >= 5 { r.souls[id]!.money -= 5; r.souls[w]!.money += 5 } else { return end(id, .failed) }; r.tell(Tiding(.gave, w, by: id, at: q)); r.feel(w, for: id, 0.25); if s.lover == w { r.afflict(w, "inlove", for: 60) }; r.cheer(w, 0.15, "For me? You shouldn't have. Give it here."); r.cheer(id, 0.08, "The face when it was unwrapped!"); r.counts["presents", default: 0] += 1; return end(id, .done)
        case "gifts.train": if isNew { guard let w = barracks[s[.village]].map({ r.part(TownsDomain.self).door($0, r) }) ?? workplace(id, s, r) else { return .failed }; return set(id, w, 30, r) }
            guard job!.spell == "at work" || isThere(id, job!, within: 1.8, r) else { return r.time < job!.until ? .going : end(id, .failed) }; if job!.spell != "at work" { r.people.order(id, .strike(SIMD3(job!.goal, r.people.being(id)!.place.z))) }; guard isFinished(urge, id, takes: 8, r) else { return .going }
            let known = Set(r.build(id)?.arts ?? []), open = Moves.trained.filter { !known.contains($0) }; if let m = r.dice.pick(open), r.dice.roll() < 0.15 + r.stats(id)[.warfare] * 0.02 { learn(m, id, r) } else { r.souls[id]!.experience += 1 }; return end(id, .done)
        default: return .failed } }

    /// Something from the shelves that would please her more than what she wears.
    private func spare(for id: BodyID, _ giver: Soul, _ r: Realm) -> Ref? { guard let o = r.souls[id] else { return nil }; return (shelves[giver[.village]] ?? []).first { k in r.items[k].map { $0.holder == .group(giver[.village]) && ($0.slot == .ring || $0.slot == .amulet) && canHold(id, $0, r) && value(k, r) > value(o.items[$0.slot], r) } ?? false } }
    /// Into somebody's pocket. Noticed or not, the owner finds out.
    func pinch(_ id: BodyID, _ from: BodyID, _ r: Realm) { guard let o = r.souls[from] else { return }; let quiet = 0.5 + r.stats(id)[.stealth] * 0.04 - r.stats(from)[.sight] * 0.01
        guard r.dice.roll() < quiet else { r.afflict(from, "angry", for: 12); r.feel(from, for: id, -0.5); r.afflict(id, "afraid", for: 6); r.lastBlow[id] = r.lastBlow[id] ?? (from, .hand); r.counts["caught thieves", default: 0] += 1; return }
        let k = o.items.values.sorted().filter { r.items[$0].map { !$0.isClingy && canHold(id, $0, r) && value($0.id, r) > value(r.souls[id]!.items[$0.slot], r) } ?? false }.max { value($0, r) < value($1, r) }
        var theft = Tiding(.stole, from, by: id, at: r.place(from)); theft.was = r.build(from)?.tags
        if let k { let i = r.items[k]!; swap(id, k, r); if i.rarity.rawValue >= Entry.Rarity.epic.rawValue { r.record("\(r.say(id)) stole \(i.name) from \(o.called).", 0xD1493F, at: r.place(id), of: .item(k)) } } else if o.money > 0 { let n = min(o.money, 5 + o.money / 4); r.souls[from]!.money -= n; r.souls[id]!.money += n } else { return }
        r.afflict(from, "stunned", for: 1); r.afflict(id, "sneaking", for: 30); r.feel(from, for: id, -0.4); r.cheer(from, -0.2, "My pocket is lighter than it was."); r.tell(theft); r.counts["thefts", default: 0] += 1 }
}
