import Foundation
import simd
import WorldSim

extension Soul {
    /// Unnamed beings use the same species label on lists, pages and in the world.
    var displayName: String { name.isEmpty ? Words.species(species) : name }
    var displayKind: String { name.isEmpty ? "" : Words.species(species) }
}

extension Desk.View {
    public static func countTitle(_ key: String) -> String {
        if key == "souls" { return "Everyone" }
        guard let dot = key.firstIndex(of: ".") else { return Words.species(key) }
        let id = String(key[key.index(after: dot)...])
        switch key[..<dot] {
        case "land": return "Land: " + Words.name(.biome, id)
        case "caught": return "Cases of " + Words.name(.illness, id)
        case "died": return "Died of " + Words.plain(id)
        case "event": return Words.title(id)
        case "told": return Words.title(id) + " at last count"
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
    static func date(_ y: Double) -> String { "\(["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][Int(floor((y - floor(y)) * 12)) % 12]), year \(Int(floor(y)))" }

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
        case let .sameGroup(k): "both share a \(plain("\(k)"))"; case let .belongs(k): "it belongs to a \(plain("\(k)"))"; case let .chance(x): x < 0.01 ? "it is very unlucky" : "chance allows (\(Int((x * 100).rounded()))%)"; case let .not(x): "not: " + text(x) } }
    static func text(_ t: Rule.Then) -> String { switch t {
        case let .need(n, x): "\(needs[n]!.name.lowercased()) \(x < 0 ? "falls" : "rises")"; case let .health(x, w): x < 0 ? "it loses \(number(-x)) health (\(plain("\(w)")))" : "it heals \(number(x))"
        case let .afflict(s, x): "it gets \u{201C}\(name(.status, s))\u{201D}" + (x > 0 ? " for \(span(Double(x)))" : ""); case let .cure(s): "\u{201C}\(name(.status, s))\u{201D} ends"; case let .gain(x): "it becomes \(name(.trait, x))"; case let .lose(x): "it is no longer \(name(.trait, x))"
        case let .ground(f, x, r): "\(x < 0 ? "less" : "more") \(fields[f]!) on the ground\(r > 1 ? " all around" : "")"; case let .biome(b, _): "the ground turns to \(name(.biome, "\(b)"))"
        case let .mood(x, why): "it feels \(x < 0 ? "worse" : "better"): \u{201C}\(why)\u{201D}"; case let .feel(x): "it likes the other \(x < 0 ? "less" : "more")"
        case let .turn(s, x): "it turns into \(species(s))" + (x > 0 ? " for \(span(Double(x)))" : ""); case let .spawn(s): "\(species(s)) appears"; case let .drop(g, n): "\(n) \(plain(g.rawValue)) for the village"
        case let .tell(e): "everybody near learns: somebody \(deed(e))"; case let .renown(n): "\(n < 0 ? "less" : "more") renown"; case let .money(n): "\(n < 0 ? "loses" : "gains") \(abs(n)) coins"
        case let .other(x): "to the other: " + text(x); case let .near(tag, _, x): "to all near" + (tag.map { " who are \(plain("\($0)"))" } ?? "") + ": " + text(x) } }
    static func text(_ r: Rule) -> String { var s = text(r.when); if !r.ifs.isEmpty { s += ", if " + list(r.ifs.map(text)) }; return s + ": " + list(r.thens.map(text)) + "." }
    /// What an entry does to its bearer, in one line of numbers.
    static func numbers(_ e: Entry) -> String { (e.add.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\(signed($0.value)) \(stats[$0.key]!)" } + e.times.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\(signed(($0.value - 1) * 100))% \(stats[$0.key]!)" }).joined(separator: ", ") }
    /// Everything an entry does, for its place in a board or in the album.
    static func all(_ e: Entry) -> String { ([e.line, numbers(e)] + (e.regard.isEmpty ? [] : ["Likes: \(e.regard.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\(plain("\($0.key)")) \(signed($0.value))" }.joined(separator: ", "))"]) + e.rules.map(text) + (e.ending.isEmpty ? [] : ["In the end: " + list(e.ending.map(text)) + "."])).filter { !$0.isEmpty }.joined(separator: "\n") }
    static func feeling(_ x: Float) -> String { switch x { case ..<(-0.7): "hates"; case ..<(-0.2): "dislikes"; case ..<0.2: "knows"; case ..<0.7: "likes"; default: "adores" } }
    static func mood(_ x: Float) -> String { switch x { case ..<(-0.7): "miserable"; case ..<(-0.25): "unhappy"; case ..<0.25: "content"; case ..<0.7: "happy"; default: "overjoyed" } }
}
