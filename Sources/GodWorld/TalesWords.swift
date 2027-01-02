import Foundation
import simd
import WorldSim

extension String { var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() } }

extension Soul {
    /// In the middle of a sentence: by name, or "a zombie". Nobody is ever "somebody" while you can still see who it was.
    var called: String {
        guard name.isEmpty else { return name }
        let kind = Words.species(species)
        if species == "krampus" { return kind }
        if kind.hasPrefix("The ") { return "the " + kind.dropFirst(4) }
        return Lore.species[species]?.limit == 1 ? "the " + kind.lowercased() : TalesDomain.article(kind.lowercased())
    }
    /// Unnamed beings use the same species label on lists, pages and in the world.
    var displayName: String { name.isEmpty ? Words.species(species) : name }
    var displayKind: String { name.isEmpty ? "" : Words.species(species) }
}

extension Realm {
    /// A short reading of the subject. Keep the full, editable sections for a closer look.
    func summary(of subject: Subject, page: Page) -> Page.Summary {
        var c = Page.Summary()
        func person(_ id: BodyID?, _ role: String) -> Page.Line? {
            guard let id, let s = souls[id] else { return nil }
            var row = Page.Line(role, s.displayName, link: .being(id))
            if let b = people.being(id) {
                row.picture = .being(b.kind, look: b.look, person: Lore.species[s.species]?.isSapient == true, born: s.born)
            }
            return row
        }
        func group(_ id: Ref, _ role: String) -> Page.Line? {
            guard let g = groups[id] else { return nil }
            var result = Page.Line(role, g.name, link: .group(id)); result.picture = .banner(g.banner)
            return result
        }
        func line(_ label: String) -> Page.Line? {
            for section in page.sections {
                for case let .lines(lines) in section.blocks {
                    if let l = lines.first(where: { $0.label == label }) { return l }
                }
            }
            return nil
        }
        func sentence(_ words: String) -> String {
            guard let first = words.first else { return "" }
            return first.uppercased() + words.dropFirst() + (words.last?.isPunctuation == true ? "" : ".")
        }
        switch subject {
        case let .being(id):
            guard let x = souls[id] else { c.isGone = true; break }
            c.kind = x.displayKind
            c.age = max(0, Int(years - x.born))
            let kind = Lore.species[x.species]
            if c.age == 0 {
                if x.isEgg { c.stage = "Egg" }
                else if !x.isGrown { c.stage = kind?.isSapient == true ? "Child" : "Young" }
                else { c.stage = "Under a year old" }
            }
            c.home = group(x[.village], "Home")
            if let owner = person(x.owner, "Owner") { c.links.append(owner) }
            if let keeper = x.keeper, let herd = group(keeper, "Herd") { c.links.append(herd) }
            for pet in animals(of: id) {
                if let animal = person(pet, "Pet") { c.links.append(animal) }
            }
            c.links += [person(x.lover, "Loves"), person(x.mother, "Mother"), person(x.father, "Father")].compactMap { $0 }
            if let friend = person(x.friend, "Best friend"), !c.links.contains(where: { $0.link == friend.link }) { c.links.append(friend) }
            if let family = members[x[.family]] {
                for member in family where member != id && member != x.lover {
                    guard let relation = souls[member], relation.mother == id || relation.father == id else { continue }
                    if let child = person(member, "Child") { c.links.append(child) }
                }
            }
            c.isDead = !isAlive(id)
            if c.isDead {
                if let body = part(GoreDomain.self).remains.first(where: { $0.body == id }) {
                    c.age = max(0, Int(body.died - x.born))
                    if c.age == 0 { c.stage = "Under a year old" }
                    c.now = "Died " + GoreDomain.word(body.cause) + " in " + Words.date(body.died) + "."
                    if let killer = person(body.killer, "Killed by") { c.links.append(killer) }
                } else { c.now = "Died." }
                break
            }
            guard let b = people.being(id) else { c.isGone = true; break }
            let doing = driven.contains(id) ? "under your control" : held.contains(id) ? "in your hand" : x.task
            c.now = sentence(doing)
            let danger = ["burning", "drowning", "bleeding", "starving", "poisoned", "sick", "frozen"]
            if let status = danger.first(where: { x.statuses[$0] != nil }) {
                let who = x.sex == .female ? "She" : x.sex == .male ? "He" : "It"
                c.now += (c.now.isEmpty ? "" : " ") + who + " is " + Words.name(.status, status).lowercased() + "."
            }
            if kind?.isSapient != true, let habit = Lore.find(.species, x.species)?.line {
                c.now += (c.now.isEmpty ? "" : " ") + habit
            }
            let health = Int((b.health * 100).rounded())
            c.meters = [.init("Health", "\(health)", bar: b.health)]
            if kind?.diet.isEmpty == false && !LifeDomain.giants.contains(x.species) {
                let food = x[.food]
                c.meters.append(.init("Food", food < 0.2 ? "Starving" : food < 0.4 ? "Hungry" : food < 0.7 ? "Peckish" : "Full", bar: food))
            }
            if kind?.isSapient == true {
                let thoughts = x.thoughts.suffix(2).reversed().map { $0.text + " " + Words.signed($0.change * 100) }
                let mood = Words.title(Words.mood(x.mood)) + (thoughts.isEmpty ? "" : ": " + thoughts.joined(separator: ", "))
                c.meters.append(.init("Mood", mood, bar: (x.mood + 1) / 2))
            }
            if let u = Lore.urge[x.urge], u.layer == .wish { c.wants = sentence(u.line) }
            if let asked = part(HandDomain.self).prayer(of: id) { c.wants = asked.words }
            c.traits = traitCells(id)
            for slot in Item.Slot.allCases {
                if let n = x.items[slot], let item = items[n] { c.links.append(.init("Worn", item.name, link: .item(n))) }
            }
        case let .group(id):
            guard let x = groups[id] else { c.isGone = true; break }
            c.kind = Words.title(String(describing: x.kind))
            c.home = group(x.parent, x.kind == .village ? "Kingdom" : "Member of")
            if let leader = person(x.leader, x.kind == .kingdom ? "King" : "Leader") { c.links.append(leader) }
            if x.kind == .kingdom, let capital = group(x.seat, "Capital") { c.links.append(capital) }
            let count = line("People")?.value ?? String(members[id]?.count ?? 0)
            c.now = "\(count) \(count == "1" ? "person" : "people")."
            if let end = x.ended { c.now = "Ended " + Words.date(end) + "." }
            else if x.numbers["famine"] != nil { c.now += " Food is running out." }
            else if let fire = line("Fire") { c.now += " " + sentence(fire.value) }
            if x.kind == .village, x.ended == nil, let asked = part(HandDomain.self).prayers.first(where: { $0.village == id && $0.kind.isShared }) { c.now += " They pray for \(asked.wish ?? "help")." }
            if x.ended != nil { break }
            if x.kind == .village {
                if let food = line("Food") { c.meters.append(food) }
                let wood = x.goods[.wood, default: 0]
                c.meters.append(.init("Wood", "\(wood)"))
                if let mood = line("Mood") { c.meters.append(mood) }
                if let project = line("Building") { c.links.append(project) }
            } else if x.kind == .kingdom {
                let politics = part(StatesDomain.self), villages = politics.villages(of: id, self)
                if !villages.isEmpty {
                    var total: Float = 0
                    for v in villages {
                        for reason in politics.loyalty(v, self) { total += reason.weight }
                        if v != x.seat, let village = group(v, "Village") { c.links.append(village) }
                    }
                    let average = total / Float(villages.count)
                    c.meters.append(.init("Loyalty", Words.signed(average.rounded()), bar: min(1, max(0, (average + 100) / 200))))
                }
                c.meters.append(.init("Strength", String(Int(politics.power(id, self)))))
                for w in politics.wars(of: id, self) { if let war = group(w, "War") { c.links.append(war) } }
                if x.parent != 0 {
                    for k in politics.kingdoms(of: x.parent, self) where k != id {
                        if let ally = group(k, "Ally") { c.links.append(ally) }
                    }
                }
            } else {
                if !x.founder.isEmpty { c.now += " Founded by \(x.founder)." }
                if let job = line("Now") { c.now += " " + sentence(job.value) }
                if let target = line("Aimed at") { c.links.append(target) }
                if let mood = line("Mood") { c.meters.append(mood) }
            }
        case let .structure(id):
            guard let b = structures[id] else { c.isGone = true; break }
            c.objectKind = b.kind
            c.home = group(b.group, "Owner")
            c.now = b.health <= 0 ? "A ruin." : b.fire > 0 ? "On fire." : b.done < 1 ? "Being built: \(Int(b.done * 100))%." : page.subtitle
            c.meters = [.init("Condition", "\(Int(b.health * 100))%", bar: b.health)]
            c.links = b.residents.prefix(3).compactMap { person($0, "Lives here") }
        case let .item(id):
            guard let x = items[id] else { c.isGone = true; break }
            c.objectKind = x.kind
            c.kind = Words.name(.material, x.material)
            c.now = [line("Rarity")?.value, Words.name(.item, x.kind)].compactMap { $0 }.joined(separator: " · ")
            for quality in x.qualities.keys.sorted() { c.now += " · " + Words.name(.quality, quality) }
            c.meters = [.init("Condition", "\(Int(x.wear * 100))%", bar: x.wear)]
            switch x.holder {
            case let .being(b): c.home = person(b, "Owner")
            case let .group(g): c.home = group(g, "Owner")
            case .ground: break
            }
        case let .cloud(id):
            guard let cloud = clouds[id] else { c.isGone = true; break }
            c.now = (Lore.find(.weather, cloud.kind)?.line ?? "") + " \(Words.span(Double(cloud.left))) left."
        case .tile: c.now = page.subtitle
        case .world: break
        }
        return c
    }
}

extension Desk.View {
    private static let countNames = [
        "souls": "All creatures", "died": "Deaths", "found": "Album discoveries", "spawned": "Creatures you placed",
        "stocked": "Wildlife you added", "elders": "Notable elders lost", "moves": "Combat moves", "critical": "Critical hits",
        "spells": "Spells cast", "learned": "Spells learned", "read": "Books read", "rites": "Kingdom rituals",
        "made": "Gear crafted", "broken": "Gear broken", "mended": "Gear repaired", "plots": "Plots completed",
        "presents": "Gifts given", "erased": "Creatures erased", "nests fell": "Nests destroyed",
        "land.water": "Water tiles", "land.trees": "Trees", "land.fires": "Burning tiles",
        "died.age": "Old age deaths", "died.burn": "Fire deaths", "died.frost": "Cold deaths", "died.hunger": "Starvation deaths",
        "died.hand": "Killed by your hand", "died.etch": "Acid deaths", "died.drained": "Drained of blood",
        "died.shock": "Electric shock deaths", "died.crush": "Crushed to death", "died.blast": "Explosion deaths"
    ]
    private static let eventNames = [
        "born": "Births", "hatched": "Eggs hatched", "grew": "Came of age", "died": "Deaths", "killed": "Kills",
        "hurt": "Injuries", "bitten": "Bites", "drained": "Blood feedings", "maimed": "Limbs lost", "healed": "Healings",
        "ate": "Meals eaten", "starved": "Times starved", "slept": "Naps taken", "woke": "Times woken", "talked": "Conversations",
        "befriended": "Friendships made", "fellInLove": "Times in love", "mated": "Matings", "betrayed": "Betrayals",
        "stole": "Thefts", "gave": "Gifts and trades", "learned": "Lessons learned", "levelled": "Levels gained",
        "converted": "Conversions", "turned": "Transformations", "evolved": "Evolutions", "crowned": "Coronations",
        "dethroned": "Rulers deposed", "founded": "Groups founded", "joined": "Groups joined", "left": "Groups left",
        "ended": "Groups dissolved", "warBegan": "Wars started", "warEnded": "Wars ended", "battle": "Battles",
        "captured": "Captures", "rebelled": "Rebellions", "plotted": "Plots started", "foiled": "Plots foiled",
        "rite": "Rituals performed", "spell": "Spells cast", "built": "Structures built", "ruined": "Structures lost",
        "burnt": "Things burned", "flooded": "Floods", "frozen": "Times frozen", "thawed": "Thaws", "sprouted": "New sprouts",
        "blast": "Explosions", "struck": "Lightning strikes", "disaster": "Disasters", "aged": "Age changes", "ruled": "Rulings",
        "dawn": "Sunrises", "dusk": "Sunsets", "fullMoon": "Full moons", "bloodMoon": "Blood moons", "month": "Months passed",
        "year": "Years passed", "possessed": "Times you took control", "touched": "Touches by hand", "buried": "Burials",
        "feasted": "Feasts", "hunted": "Hunts", "discovered": "Discoveries", "harvested": "Harvests", "made": "Items made",
        "claimed": "Land claims"
    ]
    public static func countTitle(_ key: String) -> String {
        if let name = countNames[key] { return name }
        guard let dot = key.firstIndex(of: ".") else { return Words.species(key) }
        let id = String(key[key.index(after: dot)...])
        switch key[..<dot] {
        case "land": return "Land: " + Words.name(.biome, id)
        case "caught": return "Cases of " + Words.name(.illness, id)
        case "died": return "Deaths by " + Words.plain(id)
        case "event": return eventNames[id] ?? Words.title(id)
        default: return Words.title(key.replacingOccurrences(of: ".", with: " "))
        }
    }
}

/// Rules, urges and numbers in plain words, so that whatever any part adds explains itself on a page.
enum Words {
    /// "fullMoon" becomes "full moon".
    static func plain(_ s: String) -> String { var o = ""; for c in s { if c.isUppercase, !o.isEmpty { o += " " }; o += c.lowercased() }; return o }
    static func title(_ s: String) -> String { let p = plain(s); return p.prefix(1).uppercased() + p.dropFirst() }
    static func name(_ k: Entry.Kind, _ id: String) -> String { Lore.find(k, id)?.name ?? title(id) }
    static func species(_ s: String) -> String { name(.species, s) }
    static func number(_ x: Float) -> String { let r = (x * 100).rounded() / 100; if let n = Int(exactly: r) { return String(n) }; return String(format: abs(r) >= 10 ? "%.0f" : abs(r * 10) == abs(r * 10).rounded() ? "%.1f" : "%.2f", r) }
    static func signed(_ x: Float) -> String { (x < 0 ? "\u{2212}" : "+") + number(abs(x)) }
    static func list(_ a: [String], _ last: String = "and") -> String { a.count < 2 ? a.first ?? "" : a.dropLast().joined(separator: ", ") + " \(last) " + a.last! }
    static func years(_ y: Double) -> String { y < 1 ? "\(max(0, Int(y * 12))) months" : Int(y) == 1 ? "1 year" : "\(Int(y)) years" }
    static func span(_ s: Double) -> String { s > 1e9 ? "until cured" : s >= Realm.year ? years(s / Realm.year) : s >= Realm.month ? "\(Int((s / Realm.month).rounded())) months" : "\(max(1, Int(Realm.seconds(s).rounded(.up)))) seconds" }
    static func hour(_ h: Double) -> String { String(format: "%d:%02d", Int(h), Int(h.truncatingRemainder(dividingBy: 1) * 60)) }
    static func date(_ y: Double) -> String { "\(Month.common[Int(floor((y - floor(y)) * 12)) % 12]), year \(Int(floor(y)))" }

    static let needs: [Need: (name: String, low: String)] = [.food: ("Food", "is hungry"), .blood: ("Thirst for blood", "thirsts for blood"), .warmth: ("Warmth", "is cold"), .sleep: ("Sleep", "is tired"), .safety: ("Safety", "is frightened"), .company: ("Company", "is lonely"), .belief: ("Belief", "has lost faith"), .current: ("Current", "is running low")]
    static let fields: [Field: String] = [.water: "water", .fire: "fire", .frost: "frost", .heat: "heat", .char: "scorched ground", .blood: "blood", .taint: "sickness", .magic: "stray magic"]
    static let stats: [Stat: String] = [.health: "health", .damage: "strength", .armour: "armour", .pace: "pace", .haste: "quick hands", .reach: "reach", .accuracy: "aim", .critical: "lucky hits", .criticalHit: "force of lucky hits", .targets: "foes hit at once", .puff: "breath", .spark: "magic", .lifespan: "lifespan", .fertility: "fertility", .litter: "young at once", .mutation: "surprises in children", .hunger: "appetite", .size: "size", .mass: "weight", .sight: "sight", .loyalty: "loyalty", .charm: "charm", .diplomacy: "diplomacy", .warfare: "warfare", .stewardship: "housekeeping", .wits: "wits", .armySize: "army size", .villageLimit: "villages it can hold", .push: "push", .healing: "healing", .stealth: "stealth", .will: "will"]
    /// What it does, after "it": "is bitten".
    private static let deeds: [Event: String] = [.born: "is born", .hatched: "hatches", .grew: "grows up", .died: "dies", .killed: "is killed", .hurt: "is hurt", .bitten: "is bitten", .drained: "is drained of blood", .maimed: "loses a limb", .healed: "is healed", .ate: "eats", .starved: "starves", .slept: "falls asleep", .woke: "wakes", .talked: "has a talk", .befriended: "makes a friend", .fellInLove: "falls in love", .mated: "has a wedding night", .betrayed: "is betrayed", .stole: "steals", .gave: "gives something away", .learned: "learns something", .levelled: "grows in skill", .converted: "changes its beliefs", .turned: "turns into something else", .evolved: "is uplifted", .crowned: "is crowned", .dethroned: "loses a throne", .founded: "founds something", .joined: "joins", .left: "leaves", .ended: "sees something end", .captured: "is captured", .rebelled: "rebels", .plotted: "plots", .foiled: "has a plot foiled", .rite: "holds a rite", .spell: "casts a spell", .built: "builds", .ruined: "is ruined", .burnt: "burns", .flooded: "is flooded", .frozen: "freezes", .thawed: "thaws", .struck: "is struck by lightning", .blast: "is caught in a blast", .possessed: "is steered by the god", .touched: "is touched by the god", .buried: "is buried", .feasted: "feasts", .hunted: "is hunted", .discovered: "is discovered", .battle: "is in a battle", .warBegan: "goes to war", .warEnded: "makes peace", .sprouted: "sprouts", .disaster: "meets a disaster"]
    private static let hours: [Event: String] = [.dawn: "At dawn", .dusk: "At dusk", .fullMoon: "At full moon", .bloodMoon: "Under a blood moon", .month: "Every month", .year: "Every year", .aged: "When a new age begins", .ruled: "When a law changes"]
    static func deed(_ e: Event) -> String { deeds[e] ?? hours[e].map { $0.lowercased() } ?? plain(e.rawValue) }

    static func text(_ w: Rule.When) -> String { switch w { case .always: "All the time"; case let .to(e): hours[e] ?? "When it \(deed(e))"; case let .by(e): "When it makes this happen: somebody \(deed(e))"; case let .seen(e): "When it sees that somebody \(deed(e))" } }
    static func text(_ c: Rule.If) -> String { switch c {
        case let .me(t): "it is \(plain("\(t)"))"; case let .other(t): "the other is \(plain("\(t)"))"; case let .trait(t): "it has the trait \(name(.trait, t))"; case let .status(s): "it is under \u{201C}\(name(.status, s))\u{201D}"
        case let .need(n, x): "it \(needs[n]!.low) (below \(Int(x * 100))%)"; case let .ground(f, x): x <= 0 ? "there is \(fields[f]!) on the ground" : "there is enough \(fields[f]!) on the ground"; case let .biome(b): "it stands on \(name(.biome, "\(b)"))"
        case let .law(l): "the law \u{201C}\(Realm.lawBook.first { $0.id == l }?.name ?? plain(l))\u{201D} is on"; case let .age(a): "it is the age of \(a.title)"; case .night: "it is night"; case .indoors: "it is indoors"
        case let .stat(s, x): "its \(stats[s]!) is above \(number(x))"; case let .healthBelow(x): "its health is below \(Int(x * 100))%"; case let .mood(x): "its mood is below \(Int(x * 100))"; case .likesOther: "it likes the other"; case .hatesOther: "it hates the other"
        case let .sameGroup(k): "both share a \(plain("\(k)"))"; case let .belongs(k): "it belongs to a \(plain("\(k)"))"; case let .chance(x): x < 0.01 ? "it is very unlucky" : "chance allows (\(Int((x * 100).rounded()))%)"; case let .not(x): "not: " + text(x)
        case .single: "it has nobody"; case .paired: "it has somebody and no child on the way"; case .grudge: "it cannot stand somebody"; case .rain: "it rains, or is about to"; case .snow: "snow lies here"; case .kept: "it belongs to somebody" } }
    static func text(_ t: Rule.Then) -> String { switch t {
        case let .need(n, x): "\(needs[n]!.name.lowercased()) \(x < 0 ? "falls" : "rises")"; case let .health(x, w): x < 0 ? "it loses \(number(-x)) health (\(plain("\(w)")))" : "it heals \(number(x))"
        case let .afflict(s, x): "it gets \u{201C}\(name(.status, s))\u{201D}" + (x > 0 ? " for \(span(Double(x)))" : ""); case let .cure(s): "\u{201C}\(name(.status, s))\u{201D} ends"; case let .gain(x): "it becomes \(name(.trait, x))"; case let .lose(x): "it is no longer \(name(.trait, x))"
        case let .ground(f, x, r): "\(x < 0 ? "less" : "more") \(fields[f]!) on the ground\(r > 1 ? " all around" : "")"; case let .biome(b, _): "the ground turns to \(name(.biome, "\(b)"))"
        case let .mood(x, why): "it feels \(x < 0 ? "worse" : "better"): \u{201C}\(why)\u{201D}"; case let .feel(x): "it likes the other \(x < 0 ? "less" : "more")"
        case let .turn(s, x): "it turns into \(species(s))" + (x > 0 ? " for \(span(Double(x)))" : ""); case let .spawn(s): "\(species(s)) appears"; case let .drop(g, n): "\(n) \(plain(g.rawValue)) for the village"
        case let .tell(e): "everybody near learns: somebody \(deed(e))"; case let .renown(n): "\(n < 0 ? "less" : "more") renown"; case let .money(n): "\(n < 0 ? "loses" : "gains") \(abs(n)) coins"
        case let .pocket(n): "it takes up to \(n) coins from the other's purse"; case let .other(x): "to the other: " + text(x); case let .near(tag, _, x): "to all near" + (tag.map { " who are \(plain("\($0)"))" } ?? "") + ": " + text(x) } }
    static func text(_ r: Rule) -> String { var s = text(r.when); if !r.ifs.isEmpty { s += ", if " + list(r.ifs.map(text)) }; return s + ": " + list(r.thens.map(text)) + "." }
    /// What an entry does to its bearer, in one line of numbers.
    static func numbers(_ e: Entry) -> String { (e.add.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\(signed($0.value)) \(stats[$0.key]!)" } + e.times.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\(signed(($0.value - 1) * 100))% \(stats[$0.key]!)" }).joined(separator: ", ") }
    /// Everything an entry does, for its place in a board or in the album.
    static func all(_ e: Entry) -> String { ([e.line, numbers(e)] + (e.regard.isEmpty ? [] : ["Likes: \(e.regard.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\(plain("\($0.key)")) \(signed($0.value))" }.joined(separator: ", "))"]) + e.rules.map(text) + (e.ending.isEmpty ? [] : ["In the end: " + list(e.ending.map(text)) + "."])).filter { !$0.isEmpty }.joined(separator: "\n") }
    static func feeling(_ x: Float) -> String { switch x { case ..<(-0.7): "hates"; case ..<(-0.2): "dislikes"; case ..<0.2: "knows"; case ..<0.7: "likes"; default: "adores" } }
    static func mood(_ x: Float) -> String { switch x { case ..<(-0.7): "miserable"; case ..<(-0.25): "unhappy"; case ..<0.25: "content"; case ..<0.7: "happy"; default: "overjoyed" } }
}
