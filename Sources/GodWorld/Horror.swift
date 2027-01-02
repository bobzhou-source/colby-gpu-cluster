import Foundation
import simd
import VoxelEngine
import WorldSim

/// Vampires, werewolves, the wendigo and the rest of the night, and those who go after them with a lantern.
/// The brakes: courts have a size, everybody else a cap, each deed is followed by a pause, and frightened villages hunt.
public final class HorrorDomain: Domain {
    public static let name = "horror"
    public static let powers: [Power] = [
        Power("horror.bite", .life, "Night", "Kiss on the neck", "Makes a vampire. Comes with a cape allergy to daylight.", .click, icon: ["........", ".rr..rr.", "rrrrrrrr", "rwwwwwwr", ".w....w.", ".w....w.", "......r.", "........"]),
        Power("horror.moonbite", .life, "Night", "Dog bite", "It was a very large dog. It will show at the next full moon.", .click, icon: ["N......N", "NN....NN", "NNNNNNNN", "NyNNNNyN", "NNNNNNNN", ".NwwwwN.", "..w..w..", "........"]),
        Power("horror.cure", .life, "Night", "Cure of the night", "No more fangs, fur or strange hunger. The hat stays.", .click, icon: ["...yy...", "..yyyy..", ".yy..yy.", "...ww...", "..wggw..", "..wggw..", "..wggw..", "...ww..."]),
        Power("horror.hollow", .ruin, "Night", "Endless hunger", "In the cold, this ends tall and thin. Soup and a fire help.", .click, icon: [".B....B.", ".BB..BB.", "..BBBB..", "..rBBr..", "..BBBB..", "...BB...", "..wwww..", "........"]),
        Power("horror.reveal", .ruin, "Night", "Bright lantern", "Shows who is not quite who they say. They mind.", .brush, icon: ["...GG...", "..G..G..", ".yyyyyy.", ".ywwwwy.", ".ywwwwy.", ".ywwwwy.", ".yyyyyy.", "..GGGG.."]),
        Power("horror.bloodmoon", .world, "Moon", "Blood moon", "Tonight, red. By day it waits for the evening.", .instant, icon: ["..rrrr..", ".rrrrrr.", "rrrRrrrr", "rrrrrrrr", "rrrrrRrr", "rrRrrrrr", ".rrrrrr.", "..rrrr.."])]

    struct Vein: Codable { var sire: BodyID?; var made: Double; var meals: Int = 0 }
    struct Bites: Codable { var n: Int, by: BodyID?, seen: Int? = nil }
    struct Mask: Codable { var name: String, until: Double, doubt: Float = 0
        var ownLook: UInt16?, weapon: String?, armour: Bool?, material: String?
        var guise: String?, stature: Float? }
    /// Something that comes back: a wendigo not burnt, a lich whose box still ticks.
    struct Return: Codable { var species, name: String, at: SIMD2<Float>, due: Double, level: Int, box: Ref = 0, body: BodyID?, village: Ref? }
    struct Kept: Codable { var veins: [BodyID: Vein], bites: [BodyID: Bites], masks: [BodyID: Mask], returns: [Return], dread: [Ref: Float], scene: [Ref: SIMD2<Float>], suspects: [BodyID: Float], grudges: [BodyID: BodyID], calm: [BodyID: Double], packs: Set<BodyID>, boxes: [BodyID: Ref], fresh: Set<BodyID>, buried: Set<BodyID>, isCalled: Bool, bloodMoon: Bool?, rite: SIMD2<Float>?, voices: [BodyID: BodyID]?, work: [BodyID: Int]?, deaths: [BodyID: Int]?, risen: [BodyID: Risen]?, alarms: [BodyID: BodyID]?, folk: Folk? }
    var veins: [BodyID: Vein] = [:], bites: [BodyID: Bites] = [:], masks: [BodyID: Mask] = [:], returns: [Return] = [], dread: [Ref: Float] = [:], scene: [Ref: SIMD2<Float>] = [:], suspects: [BodyID: Float] = [:], grudges: [BodyID: BodyID] = [:]
    /// Until when each of them has had enough.
    var calm: [BodyID: Double] = [:], packs = Set<BodyID>(), boxes: [BodyID: Ref] = [:], fresh = Set<BodyID>(), buried = Set<BodyID>(), isCalled = false
    // What somebody is busy with right now; a pause is all it costs to lose it.
    var aim: [BodyID: BodyID] = [:], work: [BodyID: Int] = [:], spot: [BodyID: SIMD2<Float>] = [:], voices: [BodyID: BodyID] = [:], deaths: [BodyID: Int] = [:], rite: SIMD2<Float>?, tries: [BodyID: Int] = [:], beats: [BodyID: Int] = [:]
    var risen: [BodyID: Risen] = [:], alarms: [BodyID: BodyID] = [:]
    /// What people do about all this, and where each of them is going.
    var folk = Folk(), errands: [BodyID: Errand] = [:]
    /// A nuisance, not a visitor; and those nobody hunts before they have done something.
    static let vermin: Set<String> = ["leech", "mosquito"], gentle: Set<String> = ["hag", "yeti", "mothman"]
    public init() {}

    // MARK: Numbers
    func people(_ r: Realm) -> Int { max(r.part(GoreDomain.self).persons, 0) }
    func many(_ s: String, _ r: Realm) -> Int { r.part(GoreDomain.self).census[s] ?? 0 }
    /// Room for one more that nobody asked for.
    func mayRise(_ s: String, _ r: Realm, crowd: Int = 8, pending: Int = 0) -> Bool { guard r.isLaw("horror.visitors"), let k = Lore.species[s], people(r) >= crowd else { return false }; return many(s, r) + pending < max(1, min(k.limit, people(r) / 30 + 1)) }
    var courtSize: (Realm) -> Int { { max(3, self.people($0) / 9) } }
    public func dread(of v: Ref) -> Float { dread[v] ?? 0 }
    /// Does daylight reach the ground at all?
    func isOvercast(_ r: Realm) -> Bool { [.blackout, .smog, .greatRain].contains(r.age) }
    func untilDawn(_ r: Realm) -> Double { let h = Double(r.hour); return max(2, (h >= 20 ? 30 - h : h < 6 ? 6 - h : 0) / 24 * Realm.day) }
    func isNightKin(_ id: BodyID, _ r: Realm) -> Bool { guard let s = r.souls[id] else { return false }; return s.traits.contains("vampirism") || s.traits.contains("lycanthropy") || r.has(id, tag: .monster) }

    // MARK: Vampires
    /// Who can become one: people with blood in them, grown ones only.
    func canTurn(_ id: BodyID, _ r: Realm) -> Bool { guard r.isAlive(id), let s = r.souls[id], s.isGrown, !s.traits.contains("vampirism"), let b = r.build(id) else { return false }; return b.tags.contains(.person) && b.tags.contains(.living) && !b.tags.meets([.undead, .mechanical, .machine, .monster]) }
    func makeVampire(_ id: BodyID, by sire: BodyID?, _ r: Realm, because: String? = nil) { guard r.isAlive(id) else { return }; r.gain(id, "vampirism"); veins[id] = Vein(sire: sire, made: r.years); bites[id] = nil; for x in ["pale", "bitten", "enthralled", "held", "bleeding", "moonfever"] { r.cure(id, x) }; r.souls[id]![.blood] = 0.4; court(id, sire, r)
        r.tell(Tiding(.converted, id, by: sire, at: r.place(id), word: "vampire")); r.cheer(id, 0.1, "I feel wonderful. I cannot find my pulse."); r.record(because ?? "\(r.say(id)) became a vampire.", 0xA3161C, at: r.place(id), in: .horrors, of: .being(id)) }
    /// The court of whoever made it; without one, the two of them found it.
    private func court(_ id: BodyID, _ sire: BodyID?, _ r: Realm) { guard let sire, veins[sire] != nil, let s = r.souls[sire] else { return }; var g = s[.circle]
        if g == 0 || r.groups[g]?.text != "court" { g = r.found(.circle, "Court of \(r.say(sire))", by: sire) { $0.text = "court"; $0.motto = r.dice.pick(["We rise at eight.", "Never on an empty stomach.", "Mind the curtains.", "Invited everywhere."]) ?? "" }; r.join(sire, .circle, g); r.groups[g]!.leader = sire }
        r.join(id, .circle, g); r.groups[g]!.middle = r.place(sire) ?? .zero }
    /// Whatever way it left them: out of the shape, the court and the cellar.
    func release(_ id: BodyID, _ r: Realm) { guard veins.removeValue(forKey: id) != nil || r.has(id, "vampirism") || r.souls[id]?.species == "vampire" else { return }; fresh.remove(id); aim[id] = nil; r.lose(id, "vampirism"); bites[id] = nil; suspects[id] = nil; if buried.remove(id) != nil { r.people.hide(id, false) }; guard let s = r.souls[id] else { return }
        if s.species == "vampire" || s.species == "bat" { r.turn(id, into: s.was == "vampire" ? "human" : s.was ?? "human"); r.souls[id]!.was = nil; r.souls[id]!.turnsBack = nil }; if r.groups[s[.circle]]?.text == "court" { leave(id, s[.circle], r) }; for x in ["smouldering", "searing", "dawnsick", "unmasked"] { r.cure(id, x) }; if r.isAlive(id) { r.cheer(id, 0.4, "Sunlight! And soup!"); r.tell(Tiding(.healed, id, at: r.place(id), word: "vampirism")); comeHome(id, r) } }
    /// When the eldest falls, the youngest of its blood wakes up as it was, and the next eldest takes the chair.
    private func leave(_ id: BodyID, _ g: Ref, _ r: Realm) { let led = r.groups[g]?.leader == id; r.join(id, .circle, 0); guard let x = r.groups[g], x.ended == nil else { return }; let rest = (r.members[g] ?? []).filter { r.isAlive($0) && $0 != id }.sorted { ((veins[$0]?.made ?? 0), $0) < ((veins[$1]?.made ?? 0), $1) }
        if rest.count < 1 { r.end(g); return }; guard led else { return }; r.groups[g]!.leader = rest[0]
        if x.text == "court", r.souls[id] != nil { if let young = rest.last(where: { veins[$0]?.sire != nil }) { release(young, r); r.record("\(r.say(young)) was cured of vampirism when the court lost its eldest member.", 0xF3CF55, at: r.place(young), in: .horrors, of: .being(young)) }; for k in rest where veins[k] != nil { r.cheer(k, -0.2, "Who will do the seating plan now?") } } }
    /// Whoever got up without a sire hunts where others do: those of one village share a table, and the eldest of them has the chair.
    private func seat(_ r: Realm) {
        var tables: [Ref: [BodyID]] = [:]
        for id in veins.keys where r.isAlive(id) {
            guard let s = r.souls[id], let p = r.place(id) else { continue }
            let village = s[.village] == 0 ? r.owner(at: p) : s[.village]
            if village != 0 { tables[village, default: []].append(id) }
        }
        for village in tables.keys.sorted() {
            let all = tables[village]!.sorted { ((veins[$0]?.made ?? 0), $0) < ((veins[$1]?.made ?? 0), $1) }
            let loose = all.filter { r.souls[$0]?[.circle] == 0 }
            let host = all.first { id in r.souls[id].map { r.groups[$0[.circle]]?.text == "court" } ?? false } ?? loose.first
            guard let host else { continue }
            for id in loose where id != host { court(id, host, r); r.cheer(id, 0.1, "There is a seating plan, and I am on it.") }
        }
    }
    /// One more bite. The third turns, as long as there is room at court; else it makes a servant.
    func bitten(_ id: BodyID, by v: BodyID, _ r: Realm) { let n = (bites[id]?.n ?? 0) + 1; bites[id] = Bites(n: n, by: v); r.afflict(id, "bitten", for: 300); r.afflict(id, "pale", for: 100); veins[v]?.meals += 1
        let s = r.souls[id]!; if canTurn(id, r), r.isLaw("horror.spread"), n >= 3 || r.isBloodMoon && r.dice.roll() < 0.3, veins.count < courtSize(r), canFeedCourt(id, by: v, r) { makeVampire(id, by: v, r); return }
        if !s.traits.contains("strongminded"), r.dice.roll() < (n >= 3 ? 0.8 : 0.2), r.has(id, tag: .person) { r.afflict(id, "enthralled", for: 240); r.feel(id, for: v, 0.4) } else { r.afflict(id, "asleep", for: 5) } }
    /// Somebody saw, or thinks so.
    func suspect(_ id: BodyID, _ much: Float, at p: SIMD2<Float>, _ r: Realm) { var n: Float = 0; for (o, _) in r.around(p, 7, most: 20) where o != id && r.has(o, tag: .person) && !r.has(status: "asleep", o) && !r.has(status: "enthralled", o) && r.isAlive(o) && !isNightKin(o, r) { n += 0.34 }; guard n > 0 else { return }; suspects[id, default: 0] += much * min(1.5, n); if suspects[id]! >= 1.5, !r.has(status: "unmasked", id) { r.afflict(id, "unmasked", for: 240); r.tell(Tiding(.discovered, id, at: p, word: "monster")) } }
    private func intrigue(_ r: Realm) { for g in r.groups.keys.sorted() { guard let c = r.groups[g], c.kind == .circle, c.text == "court", c.ended == nil, let lord = c.leader, r.isAlive(lord), r.stats(lord)[.wits] >= 8, let s = r.souls[lord], s[.kingdom] != 0, var k = r.groups[s[.kingdom]], let ruler = k.leader, ruler != lord, r.isAlive(ruler), veins[ruler] == nil, r.dice.roll() < 0.35 else { continue }
        if r.stats(ruler)[.will] < 6 { r.afflict(ruler, "enthralled", for: 180); r.feel(ruler, for: lord, 0.6); if k.heir == nil { k.heir = lord; k.numbers["heirByGod"] = 1; r.groups[k.id] = k; r.record("\(r.say(lord)) bewitched \(r.say(ruler)) and became heir to the throne.", 0x8F2D9A, at: r.place(lord), in: .rulers, of: .being(lord)) } } else { suspect(lord, 0.8, at: r.place(ruler) ?? .zero, r) } } }

    // MARK: Werewolves
    func moonTurn(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id], s.species != "werewolf", let p = r.place(id) else { return }; r.cure(id, "asleep"); packs.insert(id); aim[id] = nil; work[id] = 0; calm[id] = nil
        // Good knots hold, except under a red moon.
        var isTied = r.has(status: "tethered", id); if isTied, r.isBloodMoon { isTied = false; r.cure(id, "tethered"); r.cure(id, "wary"); r.record("\(r.say(id)) was tied up for the night. The rope had not heard about red moons.", 0xBFD8FF, at: p, in: .horrors, of: .being(id)) }
        if !isTied { r.souls[id]!.urge = ""; r.people.order(id, nil); r.people.hide(id, false) }
        if !isTied, let boots = s.items[.boots], let i = r.land.index(p) { r.heed(.item(boots)); if r.items[boots] != nil { r.items[boots]!.holder = .ground(i) }; r.souls[id]!.items[.boots] = nil }
        r.turn(id, into: "werewolf", forSeconds: min(60, untilDawn(r))); r.people.enlist(id, camp: 0); r.cheer(id, 0, "Oh no. Not on a weekday.") }
    /// Itself again, with its name, its people and an idea of what happened.
    private func wake(_ id: BodyID, _ r: Realm) { packs.remove(id); aim[id] = nil; guard r.isAlive(id), let s = r.souls[id] else { return }; r.people.enlist(id, camp: UInt16(truncatingIfNeeded: s[.kingdom]))
        if r.has(status: "tethered", id) { work[id] = nil; r.cure(id, "tethered"); r.cure(id, "wary"); r.cheer(id, 0.15, "The knots held. Everybody is alive, and my wrists hurt."); return }
        r.afflict(id, "shoeless", for: 45); r.afflict(id, "asleep", for: 4); let n = work[id] ?? 0; work[id] = nil; defer { wonder(id, victims: n, r) }; if n > 0 { r.cheer(id, -0.35, "There is mud on the floor, and not only mud."); r.souls[id]![.safety] -= 0.3 } else { r.cheer(id, 0.05, "Woke up in the turnips. Nobody missing.") } }
    private func pack(_ r: Realm) { let all = r.souls.keys.filter { r.isAlive($0) && r.has($0, "lycanthropy") }.sorted(); let loose = all.filter { r.souls[$0]![.circle] == 0 }
        for id in loose { guard r.souls[id]?[.circle] == 0, let p = r.place(id) else { continue }; var mate: BodyID?, pack: Ref?
            r.people.near(p, 30) { b in guard b.id != id, !b.isDead, let s = r.souls[b.id], s.traits.contains("lycanthropy") else { return true }; let g = s[.circle]; if g == 0 { mate = min(mate ?? b.id, b.id) } else if r.groups[g]?.text == "pack" { pack = min(pack ?? g, g) }; return true }
            if let pack { r.join(id, .circle, pack) } else if let o = mate { let g = r.found(.circle, "Pack of \(r.say(id))", by: id) { $0.text = "pack"; $0.motto = "Shoes stay at home."; $0.middle = p }; r.join(id, .circle, g); r.join(o, .circle, g); r.groups[g]!.leader = id } } }
    /// It shows at the next full moon, unless somebody finds the right herbs.
    func infect(_ id: BodyID, _ r: Realm) { guard canTurn(id, r), !r.has(id, "lycanthropy"), !r.has(status: "moonfever", id), r.isLaw("horror.spread") else { return }; r.afflict(id, "moonfever", for: 0)
        // Half of them shrug. The others have heard the stories.
        if r.dice.roll() < 0.5 { r.cheer(id, -0.05, "It is only a scratch. It barely howls.") } else { r.cheer(id, -0.15, "That was no dog. I am going to ask somebody."); seekCure(id, for: id, r) } }

    // MARK: Fear and those who answer it
    func frighten(_ v: Ref, _ much: Float, at p: SIMD2<Float>, _ r: Realm) { dread[v] = min(12, (dread[v] ?? 0) + much); scene[v] = p }
    private func muster(_ r: Realm) { for v in dread.keys.sorted() { dread[v]! *= 0.9; if dread[v]! < 0.2 { dread[v] = nil; folk.grim[v] = nil; for k in ["night.watch", "night.graves"] where r.groups[v]?.numbers[k] != nil { r.groups[v]!.numbers[k] = nil }; continue }; grumble(v, r); guard dread[v]! >= 2, r.isLaw("horror.hunters"), let at = scene[v] else { continue }
            let near = v == 0 ? r.around(at, 25).map(\.id) : (r.members[v] ?? []).sorted(); let fit = near.filter { r.isAlive($0) && r.has($0, tag: .person) && r.souls[$0]!.isGrown && !isNightKin($0, r) && !r.has(status: "enthralled", $0) }; let now = fit.filter { r.has(status: "onthehunt", $0) }.count, want = min(4, 1 + Int(dread[v]! / 2.5), 1 + fit.count / 7)
            guard now < want else { continue }; func worth(_ id: BodyID) -> Float { let s = r.souls[id]!; return r.stats(id)[.damage] + (s.traits.contains("hunter") ? 30 : 0) + (s.traits.contains("brave") ? 10 : 0) + Float(s.level) * 2 - (s.traits.contains("coward") || s.traits.contains("peaceful") ? 40 : 0) - (["king", "leader"].contains(s.office) ? 30 : 0) }
            for id in fit.filter({ !r.has(status: "onthehunt", $0) }).map({ (worth($0), $0) }).sorted(by: { ($1.0, $0.1) < ($0.0, $1.1) }).prefix(want - now) where id.0 > -10 { send(id.1, v, r) }
            if r.take(.garlic, 1, from: v) { for id in (r.members[v] ?? []).sorted().prefix(20) where r.isAlive(id) && !isNightKin(id, r) { r.afflict(id, "wreathed", for: 120) } } } }
    /// Armed with what there is.
    func send(_ id: BodyID, _ v: Ref, _ r: Realm) { if !r.has(id, "hunter") { r.gain(id, "hunter"); r.record("\(r.say(id)) became a monster hunter.", 0xF3CF55, at: r.place(id), in: .horrors, of: .being(id), as: .own, also: v) }; r.afflict(id, "onthehunt", for: 75); r.cure(id, "shuttered"); r.cure(id, "sentry")
        if r.souls[id]!.items[.weapon] == nil { if r.take(.silicon, 2, from: v) { arm(id, "siliconblade", .weapon, "silicon", r) } else { arm(id, "stake", .weapon, "wood", r) } }; if r.souls[id]!.items[.amulet] == nil, r.take(.glass, 1, from: v) { arm(id, "mirror", .amulet, "glass", r) }
        if v != 0 { let g = (r.members[v] ?? []).lazy.map { r.souls[$0]?[.circle] ?? 0 }.first { $0 != 0 && r.groups[$0]?.text == "lodge" } ?? r.found(.circle, "Night watch of \(r.groups[v]?.name ?? "nowhere")", by: id) { $0.text = "lodge"; $0.motto = "Bring your own stake."; $0.parent = v; $0.middle = r.place(id) ?? .zero }; if r.souls[id]![.circle] == 0 { r.join(id, .circle, g); if r.groups[g]!.leader == nil { r.groups[g]!.leader = id } } } }
    @discardableResult func arm(_ id: BodyID, _ kind: String, _ slot: Item.Slot, _ material: String, _ r: Realm) -> Ref { let n = r.ref(); var i = Item(id: n, kind: kind, slot: slot, name: Lore.find(.item, kind)?.name ?? kind, material: material, holder: .being(id)); i.maker = r.say(id); i.made = r.years; i.worth = Things.worth(i); r.items[n] = i; r.give(n, to: id); return n }
    /// Rope, bait and a bell, where something is known to walk.
    func snare(at p: SIMD2<Float>, by id: BodyID, _ r: Realm) { guard let i = r.land.index(p), !r.land[i].isBuilt, !r.land[i].soil.isSea, !r.structures.values.contains(where: { $0.kind == "snare" && simd_distance($0.middle, p) < 5 }), r.structures.values.reduce(0, { $0 + ($1.kind == "snare" ? 1 : 0) }) < 40 else { return }
        let n = r.ref(); var s = Structure(id: n, kind: "snare", low: p - 0.4, high: p + 0.4); s.group = r.souls[id]?[.village] ?? 0; s.name = "Snare"; r.structures[n] = s; ringBell(n, at: p, r) }
    private func snares(_ r: Realm) { for (n, s) in r.structures.filter({ $0.value.kind == "snare" }).sorted(by: { $0.key < $1.key }) { for (id, _) in r.around(s.middle, 0.8, most: 4) where r.isAlive(id) && r.has(id, tag: .monster) && !r.has(id, tag: .spirit) { r.afflict(id, "snared", for: 8); r.harm(id, 8, .claw); r.record("\(r.say(id)) got caught in a hunter’s snare.", 0xF3CF55, at: s.middle, in: .horrors, of: .being(id), as: .first("snare")); r.structures[n] = nil; break } } }

    // MARK: Once a second for everybody
    private func watch(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id] else { return }
        if Self.lesser.contains(s.species) { keepWatch(id, s, r) }
        if s.traits.contains("vampirism") { if veins[id] == nil { veins[id] = Vein(sire: bites[id]?.by, made: r.years) }; vampire(id, s, r) } else if veins[id] != nil { release(id, r) } else if s.species == "vampire" { r.gain(id, "vampirism"); r.souls[id]![.blood] = 0.4 }
        if s.species == "lich" {
            if let key = boxes[id] {
                if r.items[key]?.kind != "soulcase" || r.items[key]?.wear == 0 { r.harm(id, r.stats(id)[.health] * 2, .curse); return }
            } else if let p = r.place(id) { boxes[id] = box(at: p, r) }
        }
        if fresh.remove(id) != nil { makeVampire(id, by: nil, r, because: "Nobody got round to burying \(r.say(id)). \(r.say(id)) got up as a vampire.") }
        if s.traits.contains("lycanthropy") { if s.species == "werewolf" { if s.was == nil { r.souls[id]!.was = "human" }; if s.turnsBack == nil { r.souls[id]!.turnsBack = r.time + (r.isNight ? min(60, untilDawn(r)) : 45); packs.insert(id) } } else if r.isFullMoon || r.isBloodMoon, !packs.contains(id), r.time > (calm[id] ?? 0) { moonTurn(id, r); calm[id] = r.time + 100 } }
        else if s.species == "werewolf" { if packs.contains(id) { cureWolf(id, r) } else { r.gain(id, "lycanthropy") } }
        if let m = masks[id] { pretend(id, m, r) }
        if s.statuses["unmasked"] != nil, s[.village] != 0, folk.exiles[id] == nil, veins[id] != nil || s.traits.contains("lycanthropy") { expose(id, s, r) }
        // A shape that waits out of sight comes back as soon as it has other plans.
        if buried.contains(id), s.urge != "horror.shelter", s.urge != "horror.lurk" { buried.remove(id); r.people.hide(id, false) }
        if s.species == "wraith", let k = grudges[id], !r.isAlive(k) { r.record("\(r.say(id)) stopped haunting the living after its killer died.", 0xBFD8FF, at: r.place(id), in: .horrors, of: .being(id)); r.erase(id); grudges[id] = nil }
        if s.species == "gorgon", let p = r.place(id) { for (o, d) in r.around(p, 3.5, most: 8) where d < 3.5 && o != id && r.isAlive(o) && r.has(o, tag: .glass) && r.has(o, tag: .person) { r.afflict(id, "petrified", for: 120); r.harm(id, 60, .curse, by: o); break } } }
    private func vampire(_ id: BodyID, _ s: Soul, _ r: Realm) { r.souls[id]![.food] += 0.004
        if r.isNight { courtWatch(id, s, r) }
        if r.isLaw("body.hunger"), s[.blood] < 0.02 { r.harm(id, 0.5, .hunger) }
        guard !r.isNight, !isOvercast(r), !buried.contains(id), let b = r.people.being(id), !b.isIndoors, let i = r.land.index(SIMD2(b.place.x, b.place.y)) else { return }
        // Old trees and an umbrella are nearly as good as a cellar.
        if r.land[i].growth == .tree, r.land[i].stage > 120, r.dice.roll() < 0.6 { return }; r.afflict(id, "smouldering", for: 3) }
    private func pretend(_ id: BodyID, _ m: Mask, _ r: Realm) { guard let p = r.place(id), let s = r.souls[id] else { return }; var m = m
        for (o, _) in r.around(p, 3, most: 8) where o != id && r.isAlive(o) { guard let x = r.souls[o] else { continue }; if x.lover == id || x.friend == id || x[.family] != 0 && x[.family] == s[.family] || (x.feelings[id] ?? 0) > 0.3 { m.doubt += r.dice.roll() < 0.15 ? 0.15 : 0; if r.dice.roll() < 0.05 { r.cheer(o, -0.08, "That is not how \(m.name) laughs."); if r.souls[o]!.isGrown, !isNightKin(o, r), let k = folk.lost.firstIndex(where: { $0.by == id }) { seekLost(k, [o], r) } } }; if r.has(o, tag: .glass), r.has(o, tag: .person) { m.doubt += 0.3 } }
        masks[id] = m; if m.doubt >= 1 || r.time > m.until || !s.traits.contains("borrowedface") { unmask(id, found: m.doubt >= 1, r) } }
    func unmask(_ id: BodyID, found: Bool, _ r: Realm) { guard let m = masks.removeValue(forKey: id), let p = r.place(id) else { return }; if let l = r.souls[id]?.lover, r.souls[l]?.lover == id { r.heed(.being(l)); r.souls[l]!.lover = nil }; if let f = r.souls[id]?.friend, r.souls[f]?.friend == id { r.heed(.being(f)); r.souls[f]!.friend = nil }; r.souls[id]!.friend = nil; r.souls[id]!.lover = nil; r.souls[id]!.office = ""; r.lose(id, "borrowedface"); for k in GroupKind.allCases { r.join(id, k, 0) }; r.turn(id, into: "shapeshifter"); r.souls[id]!.was = nil; r.souls[id]!.name = ""; r.souls[id]!.job = ""; r.souls[id]!.home = 0
        if let own = m.ownLook { r.people.turn(id, into: .shapeshifter, look: own) }
        if found { r.afflict(id, "unmasked", for: 120); r.tell(Tiding(.discovered, id, at: p, word: "monster")); frighten(r.owner(at: p), 2.5, at: p, r); r.record("A shapeshifter was caught pretending to be \(m.name).", 0x9BD45A, at: p, in: .horrors, of: .being(id)) } else { calm[id] = r.time + 20 }
        // Then where is the real one?
        if let k = folk.lost.firstIndex(where: { $0.by == id }) { let x = folk.lost[k], kin = x.kin.filter { r.isAlive($0) }; seekLost(k, kin.isEmpty ? Array((r.members[x.village] ?? []).filter { r.isAlive($0) && r.has($0, tag: .person) && r.souls[$0]!.isGrown && !isNightKin($0, r) }.sorted().prefix(1)) : kin, r) } }

    // MARK: Deeds heard of
    private func hear(_ t: Tiding, _ r: Realm) { let id = t.who, o = t.other; if !risen.isEmpty { news(t, r) }; switch t.event {
        case .bitten: if let id, let o, r.isAlive(id), r.souls[o]?.species == "werewolf" || r.souls[o]?.species == "wolf" && r.isFullMoon, r.isLaw("horror.spread"), canTurn(id, r), !r.has(id, "lycanthropy"), !r.has(status: "moonfever", id), r.dice.roll() < 0.35, wolves(r) < max(3, people(r) / 8) { infect(id, r) }
        case .hurt: if let id, t.amount > 0.08 { if let v = aim[id], r.has(status: "held", v) { r.cure(v, "held"); aim[id] = nil }; if buried.remove(id) != nil { r.people.hide(id, false) } }
            if let id, let o, o != id, veins[o] == nil, r.has(o, tag: .monster), !r.has(o, tag: .tiny), let p = t.at, r.has(id, tag: .person) { frighten(r.souls[id]?[.village] ?? 0, 0.12, at: p, r) }
        case .died: if let id { fell(id, o, t, r) }
        case .healed: if let id, r.isAlive(id), !returns.isEmpty { returns.removeAll { $0.body == id } }
        case .turned: if let id, packs.contains(id), t.word == "werewolf", r.souls[id]?.species != "werewolf" { wake(id, r) }
        case .ate: if let id, t.word == Good.stew.rawValue, r.has(status: "hollow", id) { r.cure(id, "hollow"); r.cheer(id, 0.2, "Soup. I had forgotten soup.") }
            if let id, let o, id != o, r.isAlive(id), r.has(id, tag: .person), t.word == "kin" || t.word == "famine" || r.souls[id]?.species == r.souls[o]?.species { devoured(id, t, r) }
        case .buried: for (k, m) in masks where m.name == t.word && !m.name.isEmpty { masks[k]!.doubt = 1 }
        case .struck: if let p = t.at, mayRise("fleshGolem", r), r.part(GoreDomain.self).remains.filter({ $0.meat > 0.3 && simd_distance($0.at, p) < 6 }).count >= 3 { golem(at: p, r) }
        case .bloodMoon: gather(r)
        case .dusk: if isCalled { isCalled = false; r.isBloodMoon = true; r.tell(Tiding(.bloodMoon)) }; if r.isLaw("horror.visitors") { visit(r) }
        case .dawn: rite = nil; marks(r); for k in r.souls.keys.sorted() where r.souls[k]?.species == "krampus" && r.isAlive(k) { r.record("Krampus went home for the year.", 0xE2582E, at: r.place(k), in: .horrors, of: .being(k), as: .first("krampus.home")); r.erase(k) }; for id in packs.sorted() where r.souls[id]?.species == "werewolf" { r.souls[id]!.turnsBack = r.time + Double(r.dice.roll()) * 3 }
        case .month: tidyDead(r); muster(r); settleFolk(r); origins(r); for id in suspects.keys.sorted() { let x = suspects[id]! - 0.02; suspects[id] = x > 0 ? x : nil }; let gone = Set(veins.keys).union(bites.keys).union(masks.keys).union(suspects.keys).union(calm.keys).union(aim.keys).union(work.keys).union(voices.keys).union(grudges.keys).union(boxes.keys).union(deaths.keys).union(tries.keys).union(beats.keys).union(folk.aware.keys).union(folk.patients.keys).union(folk.exiles.keys).union(packs).union(buried).union(fresh).filter { r.souls[$0] == nil }; for id in gone.sorted() { forget(id, r) }
        case .year: seat(r); intrigue(r); pack(r)
        case .warEnded: if let p = t.at, r.dice.roll() < 0.2, mayRise("fleshGolem", r) { golem(at: p, r) }
        default: break } }
    private func wolves(_ r: Realm) -> Int { r.souls.values.reduce(0) { $0 + ($1.traits.contains("lycanthropy") || $1.statuses["moonfever"] != nil ? 1 : 0) } }
    func forget(_ id: BodyID, _ r: Realm) { veins[id] = nil; bites[id] = nil; masks[id] = nil; suspects[id] = nil; calm[id] = nil; aim[id] = nil; work[id] = nil; spot[id] = nil; voices[id] = nil; grudges[id] = nil; packs.remove(id); buried.remove(id); fresh.remove(id); boxes[id] = nil; deaths[id] = nil; tries[id] = nil; beats[id] = nil; forgetFolk(id) }
    private func fell(_ id: BodyID, _ by: BodyID?, _ t: Tiding, _ r: Realm) { guard let s = r.souls[id], let p = t.at ?? r.place(id), !r.isAlive(id) else { return }; if buried.remove(id) != nil { r.people.hide(id, false) }
        let isMonster = r.has(id, tag: .monster) || veins[id] != nil || s.species == "werewolf"
        if let by, r.souls[by] != nil { if r.has(by, tag: .monster) || veins[by] != nil, r.has(id, tag: .person) { frighten(s[.village], 1.6, at: p, r); if veins[by] != nil { suspect(by, 1, at: p, r) }; if Self.gentle.contains(r.souls[by]!.species) { suspects[by] = max(suspects[by] ?? 0, 2) } }
            if isMonster, !Self.vermin.contains(s.species) { if dread[r.souls[by]![.village]] != nil { frighten(r.souls[by]![.village], -2.5, at: p, r) }
                // Paid once. Whoever gets up again was not finished the first time.
                if r.has(status: "onthehunt", by), !folk.again.contains(id) { r.souls[by]!.renown += 20; r.souls[by]!.money += 15 }
                if r.has(by, "hunter"), r.souls[by]!.renown >= 60, r.dice.roll() < 0.4 { r.record("\(r.say(by)) slew \(s.called). Word of the hunt spread.", 0xF3CF55, at: p, in: .horrors, of: .being(by)) } } }
        if veins[id] != nil { let g = s[.circle]; veins[id] = nil; if g != 0 { leave(id, g, r) }; r.record("\(s.name.isEmpty ? "A vampire" : "The vampire \(s.name)") died and turned to dust.", 0xA3161C, at: p, in: .horrors) } else if s[.circle] != 0 { leave(id, s[.circle], r) }
        if packs.remove(id) != nil, s.species == "werewolf" { r.turn(id, into: s.was ?? "human"); r.record("When the werewolf died, it turned back into \(r.souls[id]?.called ?? s.called).", 0xBFD8FF, at: p, in: .horrors) }
        // Fire is an end. Anything else is a pause.
        if s.species == "wendigo", t.cause != .burn, !r.has(status: "burning", id), !r.has(status: "searing", id) { returns.append(Return(species: "wendigo", name: s.name, at: p, due: r.time + 25, level: max(1, s.level), body: id, village: by.flatMap { r.souls[$0]?[.village] })) }
        if s.species == "lich", let box = boxes.removeValue(forKey: id), r.items[box] != nil { returns.append(Return(species: "lich", name: s.name, at: p, due: r.time + 60, level: s.level, box: box, body: id, village: by.flatMap { r.souls[$0]?[.village] })) }
        if r.has(id, tag: .person), !isMonster { if t.cause == .sickness { for (o, _) in r.around(p, 8) where r.isAlive(o) && (r.souls[o]!.job == "healer" || r.has(o, "balmy") || r.souls[o]!.species == "medic") { deaths[o, default: 0] += 1; if deaths[o]! >= 4 { r.gain(o, "grimcure") } } }
            // Killed by somebody it had been fond of.
            if let by, by != id, r.isAlive(by), r.has(by, tag: .person), s.species != "wraith", (s.feelings[by] ?? 0) > 0.15 || s.lover == by || s.friend == by || s[.family] != 0 && s[.family] == r.souls[by]![.family], mayRise("wraith", r) { if let w = r.create("wraith", at: p, shape: { $0.name = s.name; $0.sex = s.sex }) { grudges[w] = by; r.record("\(s.called) returned as a wraith to haunt \(r.souls[by]!.called).", 0xBFD8FF, at: p, in: .horrors, of: .being(w)) } } } }
    /// Somebody ate one of its own.
    private func devoured(_ id: BodyID, _ t: Tiding, _ r: Realm) { guard let p = r.place(id), let i = r.land.index(p) else { return }; let v = r.souls[id]![.village], famine = t.word == "famine"
        // The village hears a meal once, through its own witnesses. The cold
        // is indifferent to whether they approved.
        if r.laws["hand.run.states"] == false || t.word != "kin" && !famine {
            for (o, _) in r.around(p, 6, most: 12) where o != id && r.has(o, tag: .person) && r.isAlive(o) { r.cheer(o, -0.3, "I know what was in that pot."); r.feel(o, for: id, -0.6) }
            if v != 0, !r.part(StatesDomain.self).keepsTable(v, r), r.dice.roll() < 0.5 { r.join(id, .village, 0); frighten(v, 1, at: p, r); r.record("\(r.say(id)) was banished for eating one of their own.", 0xE2582E, at: p, in: .horrors, of: .being(id)) }
        }
        let isCold = r.land[i].frost > 30 || r.land[i].heat < -35 || [.frostrack, .coolantFen].contains(r.land[i].biome) || r.age == .deepFreeze || r.souls[id]![.warmth] < 0.3; if isCold || famine { hollow(id, r) } }
    /// Cold and hunger have found a door. A warm fire within half a minute shuts it.
    @discardableResult func hollow(_ id: BodyID, _ r: Realm) -> Bool { guard r.isAlive(id), r.has(id, tag: .person), !r.has(status: "hollow", id), many("wendigo", r) < max(3, people(r) / 30) else { return false }; r.afflict(id, "hollow", for: 30); r.cheer(id, -0.3, "I am still hungry. How can I still be hungry?"); return true }
    private func golem(at p: SIMD2<Float>, _ r: Realm) { let g = r.part(GoreDomain.self), parts = g.remains.filter { $0.meat > 0.3 && simd_distance($0.at, p) < 8 }.prefix(5); guard parts.count >= 3 else { return }; for x in parts { g.clear(x.id, r) }
        if let id = r.create("fleshGolem", at: p) { r.souls[id]!.level = parts.count; r.record("A flesh golem rose from the bodies of \(parts.count) creatures.", 0x9BD45A, at: p, in: .horrors, of: .being(id), as: .first("fleshGolem")) } }

    // MARK: Where they come from
    /// Asked for whoever lies unburied. Nil: an ordinary dead.
    func claims(_ x: GoreDomain.Remain, _ r: Realm) -> String? { guard let b = x.body, let s = r.souls[b], let i = r.land.index(x.at) else { return nil }; if x.isMonster { return nil }
        if s.lost & Part.head.mark != 0 { return mayRise("headlessRider", r) ? "headlessRider" : nil }
        if let k = sealed(s, at: i, r) { if k == "vampire" { fresh.insert(b); return x.species }; return k }
        if s.traits.contains("grimcure"), mayRise("plagueDoctor", r, crowd: 4) { return "plagueDoctor" }
        // Whoever was cruel all its life and then lies there with nobody to bury it has time to think.
        if r.isLaw("horror.visitors"), s.isGrown, s.statuses["cursed"] != nil || s.traits.contains(where: { Lore.find(.trait, $0)?.tags.contains(.cruel) == true }), let tags = Lore.find(.species, x.species)?.tags, tags.contains(.person), !tags.meets([.undead, .mechanical, .machine, .monster]), veins.count < courtSize(r) { fresh.insert(b); return x.species }
        let far = s.home != 0 ? r.structures[s.home]?.middle : x.village != 0 ? r.groups[x.village]?.middle : nil; if let far, simd_distance(far, x.at) > 35, mayRise("hoppingVampire", r) { return "hoppingVampire" }
        return nil }
    /// Those a grave does not hold for long either: great names in the night garden, and mages with a plan.
    func sealed(_ s: Soul, at i: Int, _ r: Realm) -> String? { let isGreat = !s.office.isEmpty || s.renown >= 200 || s.statuses["cursed"] != nil
        if isGreat, r.land[i].biome == .nightGarden, veins.count < courtSize(r), r.isLaw("horror.visitors") { return "vampire" }
        if s.level >= 3, s.job == "mage" || Lore.find(.species, s.species)?.tags.contains(.mage) == true || s.traits.contains(where: { Lore.find(.trait, $0)?.tags.contains(.mage) == true }), mayRise("lich", r) { return "lich" }; return nil }
    private func origins(_ r: Realm) { guard r.isLaw("horror.visitors") else { return }; let g = r.part(GoreDomain.self); g.count(r); let n = r.land.tiles.count; var arrivals: [String: Int] = [:]
        // Several dangerous biomes share the same prey. Count all the night folk
        // before bringing in more, not a fresh allowance for each biome.
        var room = g.persons / 10 - Self.species.reduce(0) { $0 + (Self.vermin.contains($1.id) ? 0 : g.census[$1.id] ?? 0) }
        if room > 0, r.isNight, mayRise("ghoul", r), let x = g.remains.first(where: { a in a.rot > 0.3 && g.remains.filter { simd_distance($0.at, a.at) < 8 }.count >= 4 }) { var first: BodyID?; for _ in 0..<min(2, room) { if let ghoul = r.create("ghoul", at: x.at) { room -= 1; first = first ?? ghoul } }; if let first { r.record("A ghoul came to feed on the dead.", 0x9BD45A, at: x.at, in: .horrors, of: .being(first), as: .first("ghoul")) } }
        // Some graves only hold until somebody stops looking.
        if r.isNight, let n = g.graves.keys.sorted().first(where: { g.graves[$0]!.sealed != nil }), r.dice.roll() < 0.2, let q = r.structures[n]?.middle, let x = g.graves[n], let k = x.sealed, k == "vampire" ? veins.count < courtSize(r) : mayRise(k, r), let id = r.create(k == "vampire" ? x.species : k, at: q, shape: { $0.name = x.name }) { g.rob(n, by: nil, r); r.record("\(x.name.isEmpty ? Words.species(k) : x.name) climbed out of the grave.", 0xA3161C, at: q, in: .horrors, of: .being(id)); if k == "vampire" { makeVampire(id, by: nil, r) } }
        if r.isBloodMoon, mayRise("fleshGolem", r), let x = g.remains.first(where: { $0.meat > 0.5 }) { golem(at: x.at, r) }
        // The land is asked in a few places: what is it like here, and who would move in?
        for _ in 0..<60 { if room <= 0 { break }; let i = r.dice.below(n), t = r.land[i]; guard !t.isBuilt, !t.isBarred else { continue }; let p = r.land.middle(i); func add(_ s: String, _ odds: Float, _ line: String? = nil) { guard room > 0, r.dice.roll() < odds, mayRise(s, r, pending: arrivals[s, default: 0]) else { return }; if let id = r.create(s, at: p) { if !Self.vermin.contains(s) { room -= 1 }; arrivals[s, default: 0] += 1; if let line { r.record(line, 0x9BD45A, at: p, in: .horrors, of: .being(id), as: .first("came." + s)) } } }
            if t.soil == .deep { if g.graves.count + (r.counts["died"] ?? 0) > 30 { add("kraken", 0.01, "A kraken surfaced in the deep sea.") }; continue }; guard !t.soil.isSea else { continue }
            if t.cover == .field, g.smell(i) > 0.15 { add("scarecrow", 0.5, "A scarecrow came to life in the field.") }
            switch t.biome { case .reedmarsh: add("hag", 0.02, "A hag settled in the marsh. The reeds smell of soup."); add("leech", 0.1); add("mosquito", 0.1)
                case .frostrack, .coolantFen: add("yeti", 0.04, "A yeti left fresh footprints in the snow.")
                case .glasswood: add("gorgon", 0.015, "A gorgon moved into the glass wood."); add("shapeshifter", 0.015)
                case .fanDunes, .rustland: add("chupacabra", 0.05)
                case .blossom where r.groups.values.contains { $0.kind == .kingdom && $0.ended == nil }: add("foxSpirit", 0.02, "A fox spirit appeared among the blossoms.")
                case .lanternHollow where r.isNight: add("mothman", 0.04, "Mothman appeared above the lanterns.")
                default: if r.age == .blackout { add("mothman", 0.01, "Mothman appeared in the long night.") } } } }
    /// The longest night has a visitor with a list, and he is gone before breakfast.
    func visit(_ r: Realm) { if mayRise("krampus", r), let bad = r.dice.pick(r.souls.keys.filter { r.isAlive($0) && r.has($0, tag: .person) && naughty($0, r) }.sorted()), let p = r.place(bad) { let q = p + SIMD2(6, 0); if let i = r.land.index(q), !r.land[i].soil.isSea, r.create("krampus", at: q) != nil { r.record("Krampus came looking for \(r.say(bad)).", 0xE2582E, at: q, in: .horrors, of: .being(bad), as: .first("krampus")) } } }
    func naughty(_ id: BodyID, _ r: Realm) -> Bool { !(r.souls[id]?.traits.isDisjoint(with: ["greedy", "cruel", "bloodthirsty", "thief", "liar", "cannibal"]) ?? true) || r.has(id, tag: .thief) || r.has(id, tag: .cruel) }
    /// The calendar for a red moon: monsters are awake, and some people have robes for it.
    private func gather(_ r: Realm) { calm = calm.filter { packs.contains($0.key) }; let fans = r.souls.keys.filter { r.isAlive($0) && r.has($0, tag: .person) && r.souls[$0]!.isGrown && (r.souls[$0]![.religion] != 0 || r.has($0, tag: .mad) || r.has($0, tag: .cruel)) && !r.has(status: "onthehunt", $0) }.sorted(); guard let first = r.dice.pick(fans), let p = r.place(first) else { return }
        let g = r.part(GoreDomain.self); rite = r.land.under(p, Brush(radius: 9)).max { (g.smell($0), $1) < (g.smell($1), $0) }.flatMap { g.smell($0) > 0.1 && !r.land[$0].soil.isSea ? r.land.middle($0) : nil } ?? p; for id in r.around(p, 14).map(\.id).filter(fans.contains).prefix(6) { r.afflict(id, "gathering", for: 45) } }

    // MARK: A step
    public func step(_ r: Realm) { for t in r.tidings { hear(t, r) }; for id in r.rota[Int(r.steps % 30)] where r.isAlive(id) { watch(id, r) }; if r.steps % 15 == 7 { snares(r) }; if r.steps % 30 == 11 { evening(r); finds(r) }
        for x in returns where x.due <= r.time { back(x, r) }; returns.removeAll { $0.due <= r.time } }
    private func back(_ x: Return, _ r: Realm) { if let body = x.body, r.isAlive(body) { return }; if x.species == "wendigo" { guard let b = x.body, r.souls[b] != nil, !r.isAlive(b) else { return }; if let i = r.place(b).flatMap(r.land.index), r.land[i].fire > 0 || r.land[i].heat > 60 { return }; if r.part(GoreDomain.self).raise(b, into: "wendigo", r) { folk.again.insert(b); r.record("The wendigo got up again and brushed off the snow.", 0xE2582E, at: x.at, in: .horrors, of: .being(b), as: .first("again.wendigo")); learn("night.fire", x.village, near: x.at, r) { "\($0) said what everybody was thinking: next time, burn it." } }; return }
        guard let box = r.items[x.box], box.kind == "soulcase", box.wear > 0 else { return }; let at = whereabouts(x.box, r) ?? x.at; if let b = x.body, r.souls[b] != nil, !r.isAlive(b) { r.erase(b) }
        if let id = r.create("lich", at: at, shape: { $0.name = x.name; $0.level = x.level }) { boxes[id] = x.box; r.record("\(x.name.isEmpty ? "The lich" : x.name) was back, in the same robe.", 0x9BD45A, at: at, in: .horrors, of: .being(id), as: .first("again.lich")); folk.again.insert(id); learn("night.box", x.village, near: x.at, r) { "\($0) counted how often the lich had died, and asked where it keeps the spare life. Something out there ticks." } } }

    // MARK: The god's hand
    /// Notes for whoever is meant, as they were, in case the god thinks better of it.
    private func note(_ ids: [BodyID], _ r: Realm) { let was = ids.map { id in r.heed(.being(id)); return (id, veins[id], bites[id], masks[id], suspects[id], calm[id], packs.contains(id), buried.contains(id)) }; if was.isEmpty { return }
        r.onUndo { [unowned self] r in for (id, v, b, m, s, c, isPack, isBuried) in was where r.souls[id] != nil { (veins[id], bites[id], masks[id], suspects[id], calm[id]) = (v, b, m, s, c); if isPack { packs.insert(id) } else { packs.remove(id) }; if isBuried != buried.contains(id) { if isBuried { buried.insert(id) } else { buried.remove(id) }; r.people.hide(id, isBuried) } } } }
    public func wield(_ s: Stroke, _ r: Realm) -> String? { note(s.power == "horror.reveal" ? r.around(s.at, Float(s.brush.radius) + 1).map(\.id) + buried.sorted().filter { r.place($0).map { simd_distance($0, s.at) <= Float(s.brush.radius) + 1 } == true } : s.beings, r); switch s.power {
        case "horror.bite", "horror.vampirism": var n = 0; for id in s.beings { if s.value?.isOn == false { release(id, r); continue }; if canTurn(id, r) { r.souls[id]!.isTouched = true; makeVampire(id, by: s.from.flatMap { if case let .being(v) = $0 { v } else { nil } }, r); n += 1 } else if veins[id] != nil { n += 1 } }; return s.beings.isEmpty || n > 0 || s.value?.isOn == false ? nil : "Nothing in there to bite. It needs blood, and to be grown up."
        case "horror.moonbite", "horror.lycanthropy": var n = 0; for id in s.beings { if s.value?.isOn == false { cureWolf(id, r); continue }; if canTurn(id, r) { r.souls[id]!.isTouched = true; r.gain(id, "lycanthropy"); r.cure(id, "moonfever"); n += 1 } }; return s.beings.isEmpty || n > 0 || s.value?.isOn == false ? nil : "It only itches a little."
        case "horror.moonnow": for id in s.beings where r.has(id, "lycanthropy") { moonTurn(id, r); if r.souls[id]?.species == "werewolf" { r.souls[id]!.turnsBack = r.time + 45 } }; return nil
        case "horror.thirst": for id in s.beings { if r.souls[id] != nil { r.souls[id]![.blood] = 1 - Float(s.value?.number ?? 0.5) } }; return nil
        case "horror.cure": var n = 0; for id in s.beings { n += heal(id, r) ? 1 : 0 }; return n == 0 && !s.beings.isEmpty ? "Nothing to cure. That is just the face." : nil
        case "horror.hollow": var n = 0; for id in s.beings where r.has(id, tag: .person) && r.isAlive(id) { r.souls[id]!.isTouched = true; r.souls[id]![.food] = 0.05; if hollow(id, r) || r.has(status: "hollow", id) { n += 1 } }; return n > 0 || s.beings.isEmpty ? nil : many("wendigo", r) >= max(3, people(r) / 30) ? "Hungry, yes. But there are enough tall thin ones about." : "It was never hungry in that way."
        case "horror.reveal": var n = 0; for (id, _) in r.around(s.at, Float(s.brush.radius) + 1) { if masks[id] != nil { unmask(id, found: true, r); n += 1 } else if isNightKin(id, r), !r.has(status: "unmasked", id) { if buried.remove(id) != nil { r.people.hide(id, false) }; r.afflict(id, "unmasked", for: 180); if !Self.gentle.contains(r.souls[id]?.species ?? "") { suspects[id, default: 0] += 2 }; n += 1 } }; for id in buried where r.place(id).map({ simd_distance($0, s.at) <= Float(s.brush.radius) + 1 }) == true { buried.remove(id); r.people.hide(id, false); r.afflict(id, "unmasked", for: 180); n += 1 }; return n == 0 && s.isFirst ? "Everybody here is exactly who they say." : nil
        case "horror.bloodmoon": if r.isBloodMoon { return "It is red enough." }; if r.isNight { r.onUndo { $0.isBloodMoon = false }; r.isBloodMoon = true; r.tell(Tiding(.bloodMoon)); return "The moon blushes." }; r.onUndo { [unowned self] _ in isCalled = false }; isCalled = true; return "Tonight, then."
        case "horror.hunt": for id in s.beings where r.has(id, tag: .person) && !isNightKin(id, r) { send(id, 0, r) }; return nil
        default: return nil } }
    /// Whoever was driven out and has nothing left to be driven out for goes home.
    private func comeHome(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), let v = folk.exiles.removeValue(forKey: id) else { return }; r.cure(id, "driven"); errands[id] = nil; guard r.souls[id]![.village] == 0, r.groups[v]?.ended == nil, r.groups[v] != nil else { return }; r.join(id, .village, v); r.cheer(id, 0.3, "Somebody had kept my chair.") }
    private func cureWolf(_ id: BodyID, _ r: Realm) { folk.aware[id] = nil; defer { comeHome(id, r) }; for x in ["unmasked", "wary", "tethered", "confiding"] { r.cure(id, x) }; suspects[id] = nil; r.lose(id, "lycanthropy"); r.cure(id, "moonfever"); packs.remove(id); calm[id] = nil; aim[id] = nil; work[id] = nil; if let s = r.souls[id], r.groups[s[.circle]]?.text == "pack" { leave(id, s[.circle], r) }; if r.souls[id]?.species == "werewolf" { r.people.enlist(id, camp: UInt16(truncatingIfNeeded: r.souls[id]![.kingdom])); r.people.order(id, nil); r.souls[id]!.urge = ""; r.turn(id, into: r.souls[id]!.was ?? "human"); r.souls[id]!.was = nil; r.souls[id]!.turnsBack = nil } }
    @discardableResult func heal(_ id: BodyID, _ r: Realm, by: BodyID? = nil) -> Bool { guard let s = r.souls[id] else { return false }; let marks = ["bitten", "pale", "enthralled", "moonfever", "hollow", "calledout", "charmed", "petrified"]; let isIll = s.traits.contains("vampirism") || s.traits.contains("lycanthropy") || s.species == "wendigo" && s.was != nil || marks.contains { s.statuses[$0] != nil }; guard isIll else { return false }
        if veins[id] != nil || s.traits.contains("vampirism") { if veins[id] == nil { veins[id] = Vein(sire: nil, made: r.years) }; release(id, r) }; if s.traits.contains("lycanthropy") || s.statuses["moonfever"] != nil { cureWolf(id, r) }; if s.species == "wendigo", let was = s.was { aim[id] = nil; r.people.order(id, nil); r.souls[id]!.urge = ""; r.turn(id, into: was); r.souls[id]!.was = nil; r.souls[id]![.food] = 0.6 }; for x in marks { r.cure(id, x) }; bites[id] = nil; r.tell(Tiding(.healed, id, by: by, at: r.place(id), word: "night")); return true }

    // MARK: Showing
    public func dress(_ id: BodyID, _ t: inout Tuning, _ r: Realm) { guard let s = r.souls[id] else { return }
        if Self.eaters.contains(s.species), s[.food] < 0.12, s.statuses["mindless"] == nil { t.pace *= 0.6 }
        switch s.species { case "wendigo", "fleshGolem": t.size *= min(1.7, 1 + 0.1 * Float(s.level)); case "foxSpirit": t.size *= 1 + 0.03 * Float(min(9, s.level)); default: break }
        if r.has(status: "petrified", id) { t.tint = 0x9A9A92; t.tinted = 1 } else if r.has(status: "pale", id) { t.tint = 0xEDEBE4; t.tinted = max(t.tinted, 0.35) } else if s.traits.contains("vampirism") { t.tint = 0xDAD6E6; t.tinted = max(t.tinted, 0.2) } }
    public func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { var out: [Plume] = []; if !r.isNight { for id in veins.keys.sorted() where r.has(status: "smouldering", id) { guard let b = r.people.being(id), out.count < 16 else { continue }; var p = Plume(id: 0x61_0000 + UInt64(id.index), kind: .smoke, base: b.place + [0, 0, 0.5], reach: [0, 0, 1], radius: [0.1, 0.35], strength: 0.6, rate: 1); p.color = 0x4A4048; out.append(p) } }; return (out, []) }
    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s {
        case let .being(id): guard let x = r.souls[id], r.build(id)?.tags.contains(.living) == true || isNightKin(id, r) || x.was != nil else { return [] }; var out = deadLines(id, x, r)
            if let v = veins[id] { out.append(Page.Line("Blood", bar: x[.blood], colour: 0xA3161C)); out.append(Page.Line("Thirst", power: "horror.thirst", control: .number(Double(1 - x[.blood]), 0...1))); out.append(Page.Line("Vampire since", "year \(Int(v.made))")); if let k = v.sire { out.append(Page.Line("Made by", r.say(k), link: .being(k))) }; out.append(Page.Line("Dinners", "\(v.meals)")); if let m = x.memories.last(where: { $0.event == .drained && $0.other.flatMap { bites[$0]?.by } == id }) { out.append(Page.Line("Last fed on", m.name, link: m.other.map { .being($0) })) }; if let n = suspects[id] { out.append(Page.Line("How much people suspect", bar: min(1, n / 1.5))) } }
            else if let b = bites[id] { out.append(Page.Line("Bites", "\(b.n) of 3", link: b.by.map { .being($0) })) }
            if x[.circle] != 0, let g = r.groups[x[.circle]] { out.append(Page.Line(["court": "Court", "pack": "Pack", "lodge": "Watch"][g.text] ?? "Circle", g.name, link: .group(g.id))) }
            if let m = masks[id] { out.append(Page.Line("Pretends to be", m.name)); out.append(Page.Line("Doubt", bar: min(1, m.doubt))) }; if let g = grudges[id] { out.append(Page.Line("Would like a word with", r.say(g), link: .being(g))) }; if let b = boxes[id] { out.append(Page.Line("Its life", "in a box", link: .item(b))) }
            if let k = folk.patients[id] { out.append(Page.Line("Wants a cure for", k == id ? "itself" : r.say(k), link: .being(k))) }; if (folk.aware[id] ?? 0) >= 2 { out.append(Page.Line("The mud on the floor", "knows whose it is")) }; if let v = folk.exiles[id], let g = r.groups[v] { out.append(Page.Line("Driven out of", g.name, link: .group(v))) }
            if canTurn(id, r) || veins[id] != nil { out.append(Page.Line("Vampire", power: "horror.vampirism", control: .toggle(veins[id] != nil))) }
            if canTurn(id, r) || x.traits.contains("lycanthropy") { out.append(Page.Line("Werewolf", power: "horror.lycanthropy", control: .toggle(x.traits.contains("lycanthropy")))) }; if x.traits.contains("lycanthropy"), x.species != "werewolf" { out.append(Page.Line("Moon, now", power: "horror.moonnow", control: .button)) }
            if canTurn(id, r) { out.append(Page.Line("Send out hunting", power: "horror.hunt", control: .button)) }; if veins[id] != nil || x.traits.contains("lycanthropy") || bites[id] != nil || x.species == "wendigo" { out.append(Page.Line("Cure", power: "horror.cure", control: .button)) }; return out.isEmpty ? [] : [Page.Section("Night side", tab: "Night", out)]
        case let .group(g): guard let x = r.groups[g] else { return [] }; if x.kind == .village { return dread(of: g) > 0.3 ? [Page.Section("At night", [Page.Line("Fear of the dark", bar: min(1, dread(of: g) / 6), colour: 0xA3161C)])] : [] }; guard x.kind == .circle else { return [] }
            return [Page.Section(["court": "Court", "pack": "Pack", "lodge": "Night watch"][x.text] ?? "Circle", (r.members[g] ?? []).sorted { (veins[$0]?.made ?? 0, $0) < (veins[$1]?.made ?? 0, $1) }.map { id in Page.Line(id == x.leader ? "Eldest" : veins[id]?.sire.map { "Made by \(r.say($0))" } ?? "Member", r.say(id), link: .being(id)) })]
        case .world: return [Page.Section("The night", [Page.Line("Vampires", "\(veins.count) of at most \(courtSize(r))"), Page.Line("Werewolves", "\(r.souls.values.reduce(0) { $0 + ($1.traits.contains("lycanthropy") ? 1 : 0) })"), Page.Line("Next full moon", r.isFullMoon ? "now" : "in \((3 - r.nights % 4 + 4) % 4) nights")])]
        default: return [] } }

    // MARK: Keeping
    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(Kept(veins: veins, bites: bites, masks: masks, returns: returns, dread: dread, scene: scene, suspects: suspects, grudges: grudges, calm: calm, packs: packs, boxes: boxes, fresh: fresh, buried: buried, isCalled: isCalled, bloodMoon: r.isBloodMoon, rite: rite, voices: voices, work: work, deaths: deaths, risen: risen, alarms: alarms, folk: folk)) }
    public func load(_ d: Data, _ r: Realm) throws { let k = try PropertyListDecoder().decode(Kept.self, from: d); func now(_ x: BodyID?) -> BodyID? { x.flatMap { r.reborn[$0] } }; func keys<V>(_ x: [BodyID: V], _ f: (V) -> V? = { $0 }) -> [BodyID: V] { var out: [BodyID: V] = [:]; for (a, v) in x { if let b = now(a), let w = f(v) { out[b] = w } }; return out }; func set(_ x: Set<BodyID>) -> Set<BodyID> { Set(x.compactMap(now)) }
        veins = keys(k.veins) { var v = $0; v.sire = now(v.sire); return v }; bites = keys(k.bites) { Bites(n: $0.n, by: now($0.by), seen: $0.seen) }; masks = keys(k.masks); returns = k.returns.map { var x = $0; x.body = now(x.body); return x }; (dread, scene) = (k.dread, k.scene); suspects = keys(k.suspects); grudges = keys(k.grudges) { now($0) }; calm = keys(k.calm); packs = set(k.packs); boxes = keys(k.boxes); fresh = set(k.fresh); buried = set(k.buried); isCalled = k.isCalled; r.isBloodMoon = k.bloodMoon ?? false; r.wasNight = r.isNight; r.wasFull = r.isFullMoon
        risen = keys(k.risen ?? [:]) { var d = $0; d.master = now(d.master); d.leader = now(d.leader); d.foe = now(d.foe); return d }
        alarms = keys(k.alarms ?? [:]) { now($0) }
        folk = k.folk ?? Folk(); folk.lost = folk.lost.map { var x = $0; x.by = now(x.by); x.kin = x.kin.compactMap(now); return x }; folk.aware = keys(folk.aware); folk.patients = keys(folk.patients) { now($0) }; folk.remedies = set(folk.remedies); folk.exiles = keys(folk.exiles); folk.posts = keys(folk.posts); folk.again = set(folk.again); errands = [:]
        aim = [:]; tries = [:]; beats = [:]; spot = [:]; rite = k.rite; voices = keys(k.voices ?? [:]) { now($0) }; work = keys(k.work ?? [:]); deaths = keys(k.deaths ?? [:]); for id in packs { r.people.enlist(id, camp: 0) }; for id in buried { r.people.hide(id, true) } }
}
