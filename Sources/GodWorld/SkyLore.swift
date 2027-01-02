import Foundation
import simd
import VoxelEngine
import WorldSim

// The clouds, what the god does with the sky, and what it reads there.
extension SkyDomain {
    public static let entries: [Entry] = weather + ageEntries
    private static let weather: [Entry] = [
        Entry(.weather, "seedcloud", "Seed cloud", "Rains salad. Now and then something lands that eats salad.") { $0.tags = [.plant, .living]; $0.affectedBy = ["age.morning"]; $0.affects = ["growth.grass", "growth.flower", "growth.tree"]; $0.rules = [Rule(.always, if: [.me(.living), .chance(0.1)], .health(1, .hand)), Rule(.always, if: [.me(.plant)], .health(2, .hand)), Rule(.always, if: [.me(.person), .chance(0.02)], .mood(0.05, "There is a sprout in my hat."))] },
        Entry(.weather, "raincloud", "Rain cloud", "Does the watering, asks for nothing, is blamed for everything.") { $0.tags = [.wet]; $0.affectedBy = ["age.greatRain"]; $0.affects = ["ground.fire", "growth.wheat", "cover.solder", "ground.water"]; $0.rules = [Rule(.always, .cure("burning")), Rule(.always, .afflict("wet", 8)), Rule(.always, if: [.me(.person), .chance(0.01)], .mood(-0.03, "Of course. Laundry day."))] },
        Entry(.weather, "thundercloud", "Thundercloud", "Rain with a point to make.") { $0.tags = [.wet, .loud]; $0.affectedBy = ["age.greatRain"]; $0.affects = ["weather.lightning", "ground.fire", "ground.water"]; $0.rules = [Rule(.always, .cure("burning"), .afflict("wet", 8)), Rule(.always, if: [.me(.person), .not(.me(.mechanical))], .afflict("stormcaught", 3)), Rule(.always, if: [.me(.beast), .chance(0.1)], .afflict("afraid", 4)), Rule(.always, if: [.me(.mechanical)], .need(.current, 0.05))] },
        Entry(.weather, "snowcloud", "Snow cloud", "Tidies the world and closes the schools.") { $0.tags = [.cold]; $0.affectedBy = ["age.deepFreeze", "age.yellowSign"]; $0.affects = ["ground.snow", "ground.ice", "cover.solder", "growth.wheat"]; $0.rules = [Rule(.always, if: [.not(.me(.cold))], .need(.warmth, -0.03)), Rule(.always, if: [.me(.cold)], .health(1, .frost)), Rule(.always, if: [.need(.warmth, below: 0.05), .not(.me(.cold)), .chance(0.1)], .afflict("frozen", 5))] },
        Entry(.weather, "sootcloud", "Soot cloud", "Somebody's exhaust, looking for a home.") { $0.tags = [.filthy, .dark]; $0.affectedBy = ["age.smog", "age.blackout"]; $0.affects = ["ground.tainted", "ground.ash"]; $0.rules = [Rule(.always, if: [.me(.living), .chance(0.06)], .afflict("coughing", 15)), Rule(.always, if: [.me(.filthy), .chance(0.1)], .health(1, .hand)), Rule(.always, if: [.trait("vampirism"), .chance(0.1)], .mood(0.05, "At last, some shade."))] },
        Entry(.weather, "straycloud", "Stray cloud", "Escaped from a workshop. Answers to no name.") { $0.tags = [.magic]; $0.affectedBy = ["age.strayMagic", "age.twinMoons"]; $0.affects = ["ground.magic", "biome.portfield", "biome.lanternHollow"]; $0.rules = [Rule(.always, if: [.chance(0.08)], .afflict("inspired", 15)), Rule(.always, if: [.chance(0.06)], .afflict("hasty", 12)), Rule(.always, if: [.chance(0.06)], .afflict("shielded", 12)), Rule(.always, if: [.chance(0.02)], .afflict("glitching", 6))] },
        Entry(.weather, "tempercloud", "Temper cloud", "Red, low, and looking for a fight.") { $0.tags = [.hot, .cruel]; $0.affectedBy = ["age.overclock"]; $0.affects = ["ground.scorching", "ground.fire"]; $0.rules = [Rule(.always, if: [.not(.trait("peaceful")), .chance(0.12)], .afflict("angry", 20)), Rule(.always, if: [.me(.person), .chance(0.05)], .near(.person, radius: 3, .feel(-0.1)))] },
        Entry(.weather, "embercloud", "Ember cloud", "Somewhere a kiln is missing its contents.") { $0.tags = [.hot, .bright]; $0.affectedBy = ["age.longNoon", "age.overclock"]; $0.affects = ["ground.fire", "ground.ash", "ground.scorching"]; $0.rules = [Rule(.always, if: [.not(.trait("fireproof")), .not(.me(.hot)), .chance(0.15)], .afflict("burning", 6)), Rule(.always, if: [.me(.hot)], .health(2, .burn))] },
        Entry(.weather, "etchcloud", "Etchant cloud", "Take the washing in. Take the house in.") { $0.tags = [.wet, .filthy]; $0.affectedBy = ["age.smog"]; $0.affects = ["cover.etchant", "biome.rustland"]; $0.rules = [Rule(.always, if: [.not(.me(.glass)), .chance(0.3)], .health(-5, .etch)), Rule(.always, if: [.me(.metal)], .health(-3, .etch))] },
        Entry(.weather, "soldercloud", "Solder cloud", "Drips. Over the sea that makes an island, over you it makes a mess.") { $0.tags = [.hot, .metal]; $0.affectedBy = ["age.overclock"]; $0.affects = ["cover.solder", "cover.slag"]; $0.rules = [Rule(.always, if: [.not(.trait("fireproof")), .not(.me(.hot)), .chance(0.15)], .health(-12, .burn), .afflict("burning", 8))] },
        Entry(.weather, "lightning", "Lightning", "The shortest distance between a cloud and an umbrella.") { $0.tags = [.bright, .loud]; $0.affectedBy = ["weather.thundercloud", "cover.wallBrass"]; $0.affects = ["ground.fire", "landmark.ventsolder", "landmark.ventsteam", "landmark.ventetch"]
            $0.rules = [Rule(.always, if: [.me(.mechanical)], .afflict("charged", 30), .need(.current, 1), .health(10, .shock)), Rule(.always, if: [.not(.me(.mechanical)), .not(.trait("currentfed"))], .health(-45, .shock), .afflict("stunned", 3)), Rule(.always, if: [.not(.me(.mechanical)), .chance(0.35)], .afflict("charged", 20)), Rule(.always, if: [.trait("unlucky")], .health(-20, .shock)), Rule(.always, if: [.me(.person), .chance(0.1)], .afflict("inspired", 40), .mood(0.1, "I can taste ARITHMETIC."))] }]

    public static let laws: [Law] = [Law("sky.weather", "Weather", "Weather by itself", "Clouds come as the age likes them. Off, only yours.", true), Law("sky.seeds", "Weather", "Seed clouds", "Green clouds bring plants and animals.", true), Law("sky.thoughts", "Weather", "Thoughts from above", "Seed clouds may also drop somebody who can talk.", false), Law("sky.seasons", "Weather", "Seasons", "Leaves turn, cold country goes white, and the fields are ripe once a year. Off, it is always about May.", true)]
    private static let puffs: [(String, String)] = [("seedcloud", "l"), ("raincloud", "c"), ("thundercloud", "G"), ("snowcloud", "w"), ("sootcloud", "k"), ("straycloud", "p"), ("tempercloud", "r"), ("embercloud", "o"), ("etchcloud", "e"), ("soldercloud", "y")]
    private static let shapes: [String: Plume.Style] = ["seedcloud": .seed, "raincloud": .rain, "thundercloud": .thunder, "snowcloud": .snow, "sootcloud": .soot, "straycloud": .stray, "tempercloud": .temper, "embercloud": .ember, "etchcloud": .etch, "soldercloud": .solder]
    private static let ageLetters: [Age: String] = [.morning: "y", .longNoon: "o", .blackout: "k", .greatRain: "b", .twinMoons: "w", .overclock: "r", .strayMagic: "p", .deepFreeze: "c", .smog: "g", .yellowSign: "l"]
    public static let powers: [Power] = puffs.map { k, c in let e = Lore.find(.weather, k)!, a = { String(repeating: c, count: $0) }; return Power("sky." + k, .nature, "Clouds", e.name, e.line, .click, icon: ["........", "...\(a(3))..", "..\(a(5)).", ".\(a(7))", a(8), ".\(a(6)).", "..\(c)..\(c)..", ".\(c)..\(c)..."]) } + [
        Power("sky.rain", .nature, "Sky", "Rain", "A shower exactly where you point.", .brush, icon: ["c...c...", "..c...c.", "c...c...", "..b...b.", "b...b...", "..b...b.", "b...b...", "..b...b."]),
        Power("sky.snow", .nature, "Sky", "Snow", "Settles where you point.", .brush), Power("sky.lightning", .nature, "Sky", "Lightning", "One flash. Wakes vents, charges machines, ends picnics.", .click, icon: [".....yy.", "....yy..", "...yy...", "..yyyyy.", "....yy..", "...yy...", "..yy....", ".y......"]),
        Power("sky.great", .nature, "Sky", "Great lightning", "For people who missed the first one.", .click), Power("sky.clear", .nature, "Sky", "Clear sky", "Sends every cloud home.", .instant)]
        + Age.allCases.map { a in let e = ageEntries.first { $0.id == a.rawValue }!, c = ageLetters[a]!, l = { String(repeating: c, count: $0) }; return Power("sky.age." + a.rawValue, .world, "Ages", e.name, e.line, .instant, icon: ["...\(c)\(c)...", ".\(l(6)).", ".\(l(6)).", l(8), l(8), ".\(l(6)).", ".\(l(6)).", "...\(c)\(c)..."]) }
        + [Power("sky.next", .world, "Ages", "Next age", "Turns the wheel one place on.", .instant), Power("sky.hold", .world, "Ages", "Hold the age", "It stays until you let go.", .toggle), Power("sky.shuffle", .world, "Ages", "Unknown order", "Eight ages drawn blind, history's favourite method.", .instant)]

    public func wield(_ s: Stroke, _ r: Realm) -> String? { let id = String(s.power.dropFirst(4)); if Self.clouds[id] != nil { send(id, at: s.at, r, seconds: 45); return nil }
        if id.hasPrefix("age."), let a = Age(rawValue: String(id.dropFirst(4))) { if a == r.age { return "It is \(a.title) already." }; r.setAge(a); return nil }
        let land = r.part(LandDomain.self); switch id {
        case "rain", "snow": for i in r.land.under(s.at, s.brush, salt: s.salt) { if id == "rain" { land.rain(i, r) } else { r.land.edit(i) { t in t.frost = UInt8(min(255, Int(t.frost) + 60)); t.fire = 0 }; land.cool(i, r) } }
            if let e = Lore.find(.weather, id + "cloud") { var a: [BodyID] = []; r.people.near(s.at, Float(s.brush.radius) + 0.5) { if !$0.isIndoors { a.append($0.id) }; return a.count < 60 }; for x in a where r.isAlive(x) { for q in e.rules { r.follow(q, Moment(me: x, other: nil, at: s.at, key: e.key)) } } }
        case "lightning": strike(s.at, 2, r)
        case "great": strike(s.at, 3, r); send("thundercloud", at: s.at, r, seconds: 20)
        case "clear": let n = r.clouds.count; for k in r.clouds.keys.sorted() { r.heed(.cloud(k)); r.clouds[k]!.left = min(1, r.clouds[k]!.left) }; return n == 0 ? "Not a cloud up there." : nil
        case "length":
            guard let years = s.value?.number else { return nil }
            let old = kept.lengths
            r.heed(.world); r.onUndo { [weak self] _ in self?.kept.lengths = old }
            if kept.lengths == nil { kept.lengths = [:] }
            kept.lengths?[r.age.rawValue] = min(100, max(1, years))
            r.ages.left = duration(r.age)
        case "next": guard !r.ages.slots.isEmpty else { return nil }; r.heed(.world); r.ages.now = (r.ages.now + 1) % r.ages.slots.count; let a = r.ages.slots[r.ages.now]; if a == r.age { r.ages.left = duration(a) } else { r.setAge(a) }
        case "hold": r.heed(.world); r.ages.isHeld.toggle(); return r.ages.isHeld ? "\(r.age.title) stays." : "Time goes on."
        case "shuffle": r.heed(.world); r.ages.slots = (0..<8).map { _ in r.dice.pick(Age.allCases)! }; r.ages.now = 0; r.setAge(r.ages.slots[0]); r.ages.left = duration(r.age)
        default: return nil }
        return nil }

    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s {
        case .world: let c = r.age.climate, (bread, wild) = r.part(LandDomain.self).harvest(r); return [Page.Section("Sky", tab: "Sky", (r.hasSeasons ? [.init("Season", r.season.title)] : []) + [.init("Month", r.monthName), .init("Moon", r.isBloodMoon ? "Red and full" : r.isFullMoon ? "Full" : "\(3 - r.nights % 4) nights to full"), .init("Clouds", "\(r.clouds.count)")]),
            Page.Section("Age", tab: "Sky", [.init(r.age.title, Lore.find(.age, r.age.rawValue)?.line ?? "", colour: c.tint), .init("Ends in", r.ages.isHeld ? "It stays" : "\(max(0, Int(r.ages.left.rounded(.up)))) years"), .init("Years each time", power: "sky.length", control: .number(duration(r.age), 1...100)), .init("Fields give", "\(Int(bread * 100)) in 100"), .init("Wild plants grow", "\(Int(wild * 100)) in 100"), .init("Warmth", c.warmth == 0 ? "As usual" : "\(Int(c.warmth / 3)) degrees"), .init("Hold it", power: "sky.hold", control: .toggle(r.ages.isHeld)), .init("Next age", power: "sky.next", control: .button)])]
        case let .cloud(n): guard let c = r.clouds[n], let e = Lore.find(.weather, c.kind) else { return [] }; return [Page.Section("Cloud", [.init(e.line), .init("Gone in", "\(Int(Realm.seconds(Double(c.left)).rounded(.up))) seconds"), .init("Follows", kept.chase[n].flatMap { r.souls[$0]?.name } ?? "The wind", link: kept.chase[n].map { .being($0) })])]
        default: return [] } }

    public func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { var out: [Plume] = [], lights: [Light] = []
        for n in r.clouds.keys.sorted() {
            let c = r.clouds[n]!
            // Start with a visible wisp even when paused. Shrink the whole silhouette
            // and its shadow together, never the individual lobes or the rain's reach.
            let forming = c.born.map { 0.2 + Float(r.time - $0) * 0.5 } ?? 1
            let phase = max(0, min(1, forming, c.left))
            let radius = c.size * phase.squareRoot()
            out.append(Plume(id: 0x534B_0000_0000 | UInt64(n), kind: .cloud, base: c.at, reach: SIMD3(c.drift, 0), radius: SIMD2(repeating: radius), strength: phase, rate: 1, style: Self.shapes[c.kind] ?? .flow))
        }
        for hit in flashes {
            let s = r.placeArt?.lightning(age: r.seconds - hit.since) ?? 0
            if s > 0 { lights.append(Light(position: hit.at + [0, 0, 2], color: 0xD9E6FF, radius: 12, intensity: 5 * s)) }
        }
        return (out, lights) }
}
