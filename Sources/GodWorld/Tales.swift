import Foundation
import simd
import VoxelEngine
import WorldSim

/// A small snapshot; unlike opening a page, hovering must not discover anything or change the watched subject.
public struct HoverFact: Sendable, Equatable {
    public let subject: Subject, kind, title, state, reason, action: String
    public var fraction: Float?
}

public extension Entry {
    /// The same effects, conditions and units shown on the world's boards.
    var explanation: String { Words.all(self) }
}

/// What can be known: windows, lists, maps, marks, graphs, the album and the deeds. It changes nothing but its own notebook.
public final class TalesDomain: Domain {
    public static let name = "tales", group = "On the map"
    /// What the small marks show; each a switch.
    static let shown: [(id: String, name: String, line: String, icon: [String])] = [
        ("threads", "Family threads", "Point at a link on a card to see where that person or place is.", ["r......r", ".r....r.", "..r..r..", "...rr...", "...rr...", "..r..r..", ".r....r.", "r......r"]),
        ("names", "Names", "Name tags, as at a conference.", ["........", "wwwwwwww", "wkkwkkkw", "wwwwwwww", "wkkkkwkw", "wwwwwwww", "........", "........"]),
        ("moods", "Moods", "Who is happy, and who would rather not say.", ["..yyyy..", ".yyyyyy.", "yykyykyy", "yyyyyyyy", "ykyyyyky", "yykkkkyy", ".yyyyyy.", "..yyyy.."]),
        ("tasks", "What they are doing", "At least officially.", ["......nn", ".....nn.", "gg..nn..", ".ggnn...", "..ggn...", ".nngg...", "nn..gg..", "n....gg."]),
        ("kinds", "Kinds", "Two legs or six. Helps at night.", []), ("statuses", "Statuses", "What ails them, or what glows.", []), ("lights", "Porch lights", "Your favourites, wherever they hide.", []),
        ("unknown", "Collector's glass", "Points at anybody who still has something for the album.", ["..cccc..", ".c....c.", "c..ww..c", "c..w...c", ".c....c.", "..cccc..", "......nn", ".......n"])]
    public static let powers: [Power] = shown.map { Power("tales.\($0.id)", .world, group, $0.name, $0.line, .toggle, icon: $0.icon) }
    var on: Set<String> = ["threads", "lights"], found: Set<String> = [], earned: [String: Double] = [:], world: [String: [Float]] = [:]
    /// What had already been counted when the world was made, and the deeds that were true before anybody did anything.
    var atStart: [String: Int] = [:], given: Set<String> = []
    /// The step by which everybody the world began with has found its place.
    var settles: UInt64?
    // Counted anew for every window and list; never kept.
    var alive: [GroupKind: [Ref]] = [:], land: [Ref: Int] = [:], pending: [Event: Int] = [:], bearers: Set<BodyID> = [], page: (count: Int, sections: [Page.Section])?, looked: Subject?
    public init() {}

    // Notifications are ephemeral. In particular, opening a saved chronicle never replays it.
    var headlines: [Happening] = []
    func announce(_ h: Happening) {
        if headlines.count == 3 { headlines.removeFirst() }
        headlines.append(h)
    }
    private func announce(_ t: Tiding, _ r: Realm) {
        let section: Happening.Section, subject: Subject?, text: String
        switch t.event {
        case .founded, .ended:
            guard case let .group(id)? = t.subject, let group = r.groups[id], group.kind == .village else { return }
            text = group.name + (t.event == .founded ? " was founded." : " is gone.")
            subject = t.subject; section = .places
        case .crowned:
            guard case let .group(id)? = t.subject, let kingdom = r.groups[id] else { return }
            // A favourite's crown is written down, and told from there.
            guard t.who.flatMap({ r.souls[$0] })?.isFavourite != true else { return }
            text = "\(name(t.who, r)) now rules \(kingdom.name)."; subject = t.who.map(Subject.being); section = .rulers
        case .warBegan, .warEnded:
            guard case let .group(id)? = t.subject, let group = r.groups[id], group.kind == .war else { return }
            text = group.name + (t.event == .warBegan ? " has begun." : " is over.")
            subject = t.subject; section = .wars
        case .discovered:
            guard t.word == "monster", let p = t.at, let town = r.groups[r.owner(at: p)] else { return }
            text = "A monster was found in \(town.name)."; subject = t.who.map(Subject.being); section = .horrors
        default: return
        }
        var h = Happening(year: r.years, text: text, colour: 0xF4E8D0, place: t.at, section: section, subject: subject)
        if case let .being(id)? = subject, let b = r.people.being(id) { h.portrait = b.kind.rawValue; h.look = b.look }
        if case let .group(id)? = subject { h.banner = r.groups[id]?.banner }
        announce(h)
    }
    public func begin(_ r: Realm) { sample(r) }
    /// Restoring a save is not a new discovery event. Record the living species quietly;
    /// traits, spells and other details still require inspecting a creature.
    func recordSpecies(_ species: String, _ r: Realm) {
        let key = "species." + species
        if found.insert(key).inserted { r.counts["found", default: 0] += 1 }
    }
    public func step(_ r: Realm) {
        for t in r.tidings {
            // Only births count as births, and what people do to each other leaves no fingerprint of yours.
            if Self.isBirth(t, r) { pending[.born, default: 0] += 1 }
            if t.event != .born, t.event != .touched || t.isYours { pending[t.event, default: 0] += 1 }
            if t.event == .born || t.event == .turned, let id = t.who, let soul = r.souls[id], r.isAlive(id) {
                recordSpecies(soul.species, r)
            }
            if !t.word.isEmpty { witness(t, r) }
            if Self.described.contains(t.event) { learn(["event.\(t.event.rawValue)"], r) }
            announce(t, r); follow(t, r)
        }
        if r.steps % 30 == 0 { for (e, n) in pending { r.counts["event.\(e.rawValue)", default: 0] += n }; pending = [:] }
        if let s = r.watched, s != looked || r.steps % 60 == 0 { looked = s; discover(s, r) } else if r.watched == nil { looked = nil }
        if let s = settles, r.steps >= s { take(r) }
        if r.steps % 150 == 75 { award(r) }; if r.tidings.contains(where: { $0.event == .month }) { sample(r); visit(r) }; if r.tidings.contains(where: { $0.event == .year }) { yearly(r) } }

    /// What happens to everybody at once and has a page in the book.
    private static let described = Set(Lore.all(.event).compactMap { Event(rawValue: $0.id) })

    /// A child of somebody, or whatever came out of an egg or a nest. Whoever walked in, rose from a grave or was set down was not born here, and an egg is only a promise.
    private static func isBirth(_ t: Tiding, _ r: Realm) -> Bool {
        if t.event == .hatched { return true }
        guard t.event == .born, t.word != "placed", let id = t.who, let x = r.souls[id] else { return false }
        return x.mother != nil && !x.isEgg
    }

    // MARK: Favourites
    /// What happens to whoever has a porch light is written down by name, and told at once.
    private func follow(_ t: Tiding, _ r: Realm) {
        guard let id = t.who, let x = r.souls[id] else { return }; let who = x.displayName, text: String, colour: UInt32
        switch t.event {
        case .died where x.isFavourite: (text, colour) = ("\(who) died.", 0xD1493F)
        case .fellInLove where x.isFavourite || t.other.flatMap({ r.souls[$0] })?.isFavourite == true: (text, colour) = ("\(who) and \(name(t.other, r)) fell in love.", 0xE889B5)
        case .crowned where x.isFavourite: guard case let .group(k)? = t.subject, let kingdom = r.groups[k] else { return }; (text, colour) = ("\(who) now rules \(kingdom.name).", 0xF3CF55)
        case .maimed where x.isFavourite: guard let part = ["leftArm": "an arm", "rightArm": "an arm", "leftLeg": "a leg", "rightLeg": "a leg", "head": "the head"][t.word] else { return }; (text, colour) = ("\(who) has lost \(part).", 0xD1493F)
        case .turned where x.isFavourite && x.turnsBack == nil && t.word != x.species: let kind = Words.species(x.species).lowercased(); (text, colour) = ("\(who) is \(Self.article(kind)) now.", 0xA35BC9)
        case .born where t.word != "placed":
            guard let parent = [x.mother, x.father].compactMap({ $0 }).first(where: { r.souls[$0]?.isFavourite == true }) else { return }
            (text, colour) = (x.name.isEmpty ? "\(name(parent, r)) has a child." : "\(name(parent, r)) has a child, \(x.name).", 0x6FBF73)
        default: return
        }
        note(text, colour, id, at: t.at, r, deed: t.deed)
    }
    static func article(_ kind: String) -> String { (kind.first.map { "aeiou".contains($0) } == true && !kind.hasPrefix("uni") ? "an " : "a ") + kind }
    /// Once a year is often enough to hear the same of somebody.
    private func note(_ text: String, _ colour: UInt32, _ id: BodyID, at p: SIMD2<Float>?, _ r: Realm, deed: Int? = nil) {
        guard !r.history.suffix(300).contains(where: { $0.section == .favourites && $0.subject == .being(id) && $0.text == text && r.years - $0.year < 1 }) else { return }
        r.inYourName(deed) { r.record(text, colour, at: p ?? r.place(id), in: .favourites, of: .being(id)) }
    }
    /// How the favourites are, once a month.
    private func visit(_ r: Realm) {
        for id in r.souls.filter({ $0.value.isFavourite && !$0.value.statuses.isEmpty }).keys.sorted() where r.isAlive(id) {
            guard let x = r.souls[id], let ill = x.statuses.keys.sorted().first(where: { Illnesses.byStatus[$0] != nil }) else { continue }
            note("\(x.displayName) is ill: \(Words.name(.status, ill).lowercased()).", 0xE88A3A, id, at: nil, r)
        }
    }
    public func wield(_ s: Stroke, _ r: Realm) -> String? { let k = String(s.power.dropFirst(6)); guard let w = Self.shown.first(where: { $0.id == k }) else { return nil }; let was = on; if s.value?.isOn ?? !on.contains(k) { on.insert(k) } else { on.remove(k) }; if k == "unknown" { bearers = [] }; r.onUndo { [weak self] _ in self?.on = was }; return on.contains(k) ? "\(w.name): shown." : "\(w.name): hidden." }

    // MARK: Counting
    func count(_ r: Realm, withLand: Bool = false) { alive = [:]; for g in r.groups.values where g.ended == nil { alive[g.kind, default: []].append(g.id) }; for k in alive.keys { alive[k]!.sort { let a = r.members[$0]?.count ?? 0, b = r.members[$1]?.count ?? 0; return a != b ? a > b : $0 < $1 } }
        guard withLand else { return }; land = [:]; for o in r.land.owner where o != 0 { land[o, default: 0] += 1 }; for (v, n) in land { if let k = r.groups[v]?.parent, k != 0 { land[k, default: 0] += n } } }
    static let series: [(title: String, lines: [(id: String, name: String, colour: UInt32)])] = [
        ("The living", [("people", "People", 0x3E7BD1), ("beasts", "Animals", 0x4E9A45), ("monsters", "Monsters", 0xA35BC9)]), ("Comings and goings", [("born", "Births last month", 0x9BD45A), ("died", "Deaths last month", 0xD1493F)]), ("Places", [("villages", "Villages", 0xE88A3A), ("kingdoms", "Kingdoms", 0xF3CF55), ("houses", "Houses", 0x9A6A43)]),
        ("Beliefs and ways", [("religions", "Religions", 0xF4F1E6), ("cultures", "Cultures", 0x5FC9D6), ("languages", "Languages", 0xE889B5)]), ("The land", [("plants", "Plants", 0x2C6140), ("burning", "Burning tiles", 0xE88A3A), ("sick", "Sick ground", 0x9BD45A), ("owned", "Claimed tiles", 0x3E7BD1)]), ("How they feel", [("mood", "Average mood", 0xF3CF55)]), ("Money", [("money", "Coins", 0xF3CF55)])]
    private func sample(_ r: Realm) { count(r); var x: [String: Float] = [:], mood: Float = 0; func add(_ k: String, _ n: Float = 1) { x[k, default: 0] += n }
        for (id, s) in r.souls where r.isAlive(id) { let k = Lore.species[s.species], e = Lore.find(.species, s.species); add(k?.isSapient == true ? "people" : e?.tags.contains(.monster) == true || e?.tags.contains(.undead) == true ? "monsters" : "beasts"); mood += s.mood; add("money", Float(s.money)) }
        for t in r.land.tiles { if t.growth != .none { add("plants") }; if t.fire > 0 { add("burning") }; if t.taint > 0 { add("sick") } }; add("owned", Float(r.land.owner.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }))
        add("villages", Float(alive[.village]?.count ?? 0)); add("kingdoms", Float(alive[.kingdom]?.count ?? 0)); add("religions", Float(alive[.religion]?.count ?? 0)); add("cultures", Float(alive[.culture]?.count ?? 0)); add("languages", Float(alive[.language]?.count ?? 0)); add("houses", Float(r.structures.values.reduce(0) { $0 + ($1.health > 0 ? 1 : 0) }))
        x["mood"] = r.souls.count == r.dead.count ? 0 : (mood / Float(r.souls.count - r.dead.count) * 100).rounded(); for (k, e) in [("born", "event.born"), ("died", "died")] { let n = r.counts[e] ?? 0; x[k] = Float(n - (r.counts["told.\(k)"] ?? 0)); r.counts["told.\(k)"] = n }
        for s in Self.series { for l in s.lines { world[l.id, default: []].append(x[l.id] ?? 0); if world[l.id]!.count > 1200 { world[l.id]!.removeFirst(200) } } } }
    /// A sample a year of every group worth a graph.
    private func yearly(_ r: Realm) { count(r, withLand: true); for k in GroupKind.allCases { for g in alive[k] ?? [] { let ids = people(of: g, r); var kills = 0, mood: Float = 0, purse = 0; for id in ids { if let s = r.souls[id] { kills += s.kills; mood += s.mood; purse += s.money } }
        var y = r.groups[g]!.years; func add(_ n: String, _ v: Float) { y[n, default: []].append(v); if y[n]!.count > 400 { y[n]!.removeFirst(100) } }; add("people", Float(ids.count)); add("kills", Float(kills)); add("mood", ids.isEmpty ? 0 : (mood / Float(ids.count) * 100).rounded()); add("money", Float(r.groups[g]!.money + purse)); if k == .village || k == .kingdom { add("land", Float(land[g] ?? 0)) }; r.groups[g]!.years = y } } }

    func title(_ s: Subject, _ r: Realm) -> String { switch s { case let .being(id): name(id, r); case let .group(g): r.groups[g]?.name ?? "something gone"; case let .item(i): r.items[i]?.name ?? "something lost"; case let .structure(b): r.structures[b].map(called) ?? "a ruin"; case let .cloud(c): r.clouds[c].map { Words.name(.weather, $0.kind) } ?? "clear sky"; case let .tile(i): r.land.tiles.indices.contains(i) ? Words.name(.biome, "\(r.land[i].biome)") : "the edge"; case .world: r.plan.name } }
    /// One line on whatever is under an empty hand; with shift its village or kingdom.
    public func foretell(_ s: Stroke, _ r: Realm) -> String? { guard s.power == "look" else { return nil }; let wide = s.value?.isOn ?? false; func home(_ g: Ref) -> String? { guard let v = r.groups[g], v.ended == nil else { return nil }; let n = r.members[g]?.count ?? 0; return "\(v.name), \(n) \(n == 1 ? "person" : "people")" + (r.groups[v.parent].map { ", in \($0.name)" } ?? "") + (v.leader.map { ". Led by \(name($0, r))" } ?? "") }
        switch s.hit { case let .being(id)?: guard let x = r.souls[id] else { return nil }; if wide { return home(x[.village]) ?? "\(name(id, r)) belongs nowhere." }; return (x.name.isEmpty ? x.displayName : "\(x.displayName), \(x.displayKind.lowercased())") + (r.isAlive(id) ? x.isEgg ? ", an egg" : x.task.isEmpty ? ", \(Words.mood(x.mood))" : ": \(x.task.lowercased())" : ", dead")
        case let .structure(b)?: guard let x = r.structures[b] else { return nil }; if wide, let h = home(x.group) { return h }; return called(x) + (x.health <= 0 ? ", a ruin" : x.done < 1 ? ", \(Int(x.done * 100))% built" : x.fire > 0 ? ", on fire" : "") + (r.groups[x.group].map { ", \($0.name)" } ?? "")
        case let .group(g)?: return home(g); case let .item(i)?: return r.items[i]?.name; case let .cloud(c)?: return title(.cloud(c), r)
        default: guard let i = r.land.index(s.at) else { return nil }; if wide { return home(r.land.owner[i]) ?? "Nobody's land." }; let t = r.land[i]; return [t.cover == .none ? nil : Words.name(.cover, "\(t.cover)"), t.growth == .none ? nil : Words.name(.growth, "\(t.growth)"), t.soil.isSea || t.biome == .none ? Words.title("\(t.soil)") : Words.name(.biome, "\(t.biome)"), t.fire > 0 ? "burning" : nil].compactMap { $0 }.joined(separator: ", ") } }

    func hoverFact(_ s: Stroke, _ r: Realm, _ preview: String?, layer: Layer = .none) -> HoverFact? {
        guard s.power == "look" else { return nil }
        let inspect = "Click to inspect."
        switch s.hit {
        case let .being(id)?:
            guard let x = r.souls[id], let b = r.people.being(id) else { return nil }
            let alive = r.isAlive(id)
            let state = alive ? (x.isEgg ? "An egg" : x.task.isEmpty ? Words.title(Words.mood(x.mood)) : x.task) : "Dead"
            var reason = ""
            if !alive {
                if let remains = r.part(GoreDomain.self).remains.first(where: { $0.body == id }) {
                    reason = GoreDomain.word(remains.cause) + " · " + Words.date(remains.died)
                } else if let wound = r.lastBlow[id] { reason = "Cause of death: " + Words.plain("\(wound.cause)") + "." }
            } else {
                var facts = x.statuses.keys.sorted().prefix(3).map { Words.name(.status, $0) }
                if x.mood < -0.25 || x.statuses["angry"] != nil, let thought = x.thoughts.last(where: { $0.change < 0 }) {
                    facts.append("“\(thought.text)”")
                }
                if let love = x.lover, r.souls[love] != nil { facts.append("Loves " + name(love, r)) }
                if let foe = x.feelings.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }), foe.value < -0.7, r.souls[foe.key] != nil {
                    facts.append("Hates " + name(foe.key, r))
                }
                reason = facts.joined(separator: " · ")
            }
            var kind = x.displayKind
            if let village = r.groups[x[.village]], village.ended == nil {
                kind = (kind.isEmpty ? "" : kind + " ") + "of " + village.name
            }
            return HoverFact(subject: .being(id), kind: kind,
                             title: x.displayName, state: state, reason: reason,
                             action: "Click to inspect. Drag to pick up.", fraction: alive && b.health < 1 ? max(0, b.health) : nil)
        case let .item(id)?:
            guard let item = r.items[id] else { return nil }
            let quality = [Words.name(.material, item.material)] + item.qualities.keys.sorted().prefix(2).map { Words.name(.quality, $0) }
            var reason = item.isEverlasting ? "Never wears out." : item.wear == 0 ? "Broken. Mend it to use it." : ""
            if let last = item.past.last { reason += (reason.isEmpty ? "" : " ") + "Last held by \(last)." }
            return HoverFact(subject: .item(id), kind: Words.name(.item, item.kind), title: item.name,
                             state: quality.joined(separator: " · "), reason: reason, action: inspect, fraction: item.wear)
        case let .tile(i)?:
            guard r.land.tiles.indices.contains(i) else { return nil }
            let t = r.land[i]
            return HoverFact(subject: .tile(i), kind: "", title: t.growth == .bones ? "Bones" : title(.tile(i), r),
                             state: "", reason: "", action: t.growth == .bones ? "Drag to pick up." : inspect)
        case .structure?, nil:
            guard let i = r.land.index(s.at) else { return nil }
            let tile = r.land[i]
            var house: Structure?
            if case let .structure(id)? = s.hit { house = r.structures[id] }
            else if tile.isBuilt {
                let p = r.land.middle(i)
                for b in r.structures.values where p.x > b.low.x && p.y > b.low.y && p.x < b.high.x && p.y < b.high.y {
                    if house == nil || b.id < house!.id { house = b }
                }
            }
            if let b = house {
                let e = Lore.find(.building, b.kind) ?? Lore.find(.landmark, b.kind)
                let state = b.health <= 0 ? "Ruined" : b.fire > 0 ? "On fire" : b.done < 1 ? "\(Int(b.done * 100))% built" : b.health < 1 ? "Needs repair" : ""
                return HoverFact(subject: .structure(b.id), kind: r.groups[b.group]?.name ?? "", title: called(b),
                                 state: state, reason: e?.line ?? "",
                                 action: s.hit == nil ? "Click the tile, then its building." : inspect, fraction: max(0, b.health))
            }
            if tile.growth == .bones {
                return HoverFact(subject: .tile(i), kind: "", title: "Bones", state: "", reason: "", action: "Drag to pick up.")
            }
            let owner = r.land.owner[i]
            let group: Ref
            if case let .group(g)? = s.from { group = g }
            else if layer == .kingdoms || layer == .wars { group = r.groups[owner]?.parent ?? owner }
            else { group = owner }
            if let g = r.groups[group], g.ended == nil {
                let n = r.members[group]?.count ?? 0
                var facts = [String(n) + (n == 1 ? " person" : " people")]
                if let leader = g.leader { facts.append("Led by " + name(leader, r)) }
                if g.numbers["famine"] != nil { facts.append("Hungry") }
                return HoverFact(subject: .group(group), kind: r.groups[g.parent]?.name ?? "",
                                 title: g.name, state: facts.joined(separator: " · "), reason: layer == .wars ? preview ?? "" : "", action: inspect)
            }
            let ground = tile.soil.isSea || tile.biome == .none ? Words.title("\(tile.soil)") : Words.name(.biome, "\(tile.biome)")
            let title = tile.cover != .none ? Words.name(.cover, "\(tile.cover)") : tile.growth != .none ? Words.name(.growth, "\(tile.growth)") : ground
            return HoverFact(subject: .tile(i), kind: "", title: title, state: "", reason: "", action: "")
        default:
            guard let subject = s.hit, let preview else { return nil }
            return HoverFact(subject: subject, kind: "", title: title(subject, r), state: preview, reason: "", action: inspect)
        }
    }

    // MARK: Lists and maps
    private static let kindOf: [Layer: GroupKind] = [.kingdoms: .kingdom, .villages: .village, .alliances: .alliance, .clans: .clan, .cultures: .culture, .religions: .religion, .languages: .language, .families: .family, .makes: .make, .armies: .army, .wars: .war, .plots: .plot, .books: .book]
    public static func layer(for kind: GroupKind) -> Layer? { kindOf.first { $0.value == kind }?.key }
    private func line(_ id: BodyID, _ r: Realm, _ value: String? = nil, _ bar: Float? = nil) -> Page.Line {
        let soul = r.souls[id]!
        var line = Page.Line(name(id, r), value ?? "\(soul.renown)", bar: bar, colour: r.groups[soul[.kingdom]]?.banner.colour, link: .being(id))
        if let species = Lore.species[soul.species] {
            let body = r.people.being(id)
            line.picture = .being(body?.kind ?? species.kind, look: body?.look ?? 0, person: species.isSapient, born: soul.born)
        }
        return line
    }
    public func list(_ l: Layer, _ r: Realm) -> [Page.Line] { guard l != .none else { return [] }; count(r, withLand: l == .warmth || l == .crowds)
        if let k = Self.kindOf[l] { let all = k == .war ? r.groups.values.filter { $0.kind == .war }.map(\.id) : alive[k] ?? []; func size(_ g: Ref) -> Double { switch k { case .war: r.groups[g]!.founded; case .plot: (r.groups[g]!.numbers["progress"] ?? 0); case .book: r.groups[g]!.numbers["readers"] ?? 0; default: Double(people(of: g, r).count) } }; let sized = all.map { ($0, size($0)) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }, most = max(1, sized.first?.1 ?? 1)
            return sized.map { g, n in
                let group = r.groups[g]!
                let value = k == .war ? (group.ended.map { "ended in \(Int($0))" } ?? "since \(Int(n))") : k == .plot ? "\(Int(min(1, n) * 100))%" : k == .book ? "\(Int(n)) reads" : "\(Int(n))"
                var line = Page.Line(group.name, value, bar: k == .war ? nil : Float(n / most), colour: group.banner.colour, link: .group(g))
                line.picture = .banner(group.banner)
                return line
            }
        }
        switch l {
        case .beings:
            let ids = r.souls.keys.filter(r.isAlive).sorted {
                let a = r.souls[$0]!, b = r.souls[$1]!
                return (a.renown, a.level, $1) > (b.renown, b.level, $0)
            }
            let most = Float(max(1, ids.first.flatMap { r.souls[$0]?.renown } ?? 1))
            return ids.map { id in
                let soul = r.souls[id]!, years = max(0, Int(r.years - soul.born))
                let kind = soul.displayKind.isEmpty ? "" : " · \(soul.displayKind)"
                return line(id, r, "\(years) \(years == 1 ? "year" : "years")\(kind) · \(soul.renown) renown", Float(soul.renown) / most)
            }
        case .favourites:
            var lines = r.souls.filter { $0.value.isFavourite }.keys.sorted().map { line($0, r, r.isAlive($0) ? r.souls[$0]!.task : "dead") }
            for group in r.groups.values.filter(\.isFavourite).sorted(by: { $0.id < $1.id }) {
                var entry = Page.Line(group.name, Words.title("\(group.kind)"), colour: group.banner.colour, link: .group(group.id))
                entry.picture = .banner(group.banner); lines.append(entry)
            }
            lines += r.structures.values.filter(\.isFavourite).sorted { $0.id < $1.id }.map { Page.Line(called($0), "House", link: .structure($0.id)) }
            lines += r.items.values.filter(\.isFavourite).sorted { $0.id < $1.id }.map { Page.Line($0.name, "Thing", link: .item($0.id)) }
            return lines
        case .biomes: var n: [Biome: (Int, Int)] = [:]; for (i, t) in r.land.tiles.enumerated() where t.biome != .none && !t.soil.isSea { n[t.biome, default: (0, i)].0 += 1 }; let most = Float(max(1, n.values.map(\.0).max() ?? 1)); return n.sorted { ($0.value.0, $1.key.rawValue) > ($1.value.0, $0.key.rawValue) }.map { Page.Line(Words.name(.biome, "\($0.key)"), "\($0.value.0)", bar: Float($0.value.0) / most, colour: Self.tint($0.key.rawValue), link: .tile($0.value.1)) }
        case .sickness: let ill = r.souls.filter { !$0.value.statuses.keys.filter(HandDomain.ills.contains).isEmpty && r.isAlive($0.key) }.keys.sorted().prefix(300); return ill.map { id in line(id, r, Words.list(r.souls[id]!.statuses.keys.filter(HandDomain.ills.contains).sorted().map { Words.name(.status, $0) })) }
        case .warmth, .crowds: var heat: [Ref: Int] = [:]; if l == .warmth { for i in r.land.owner.indices where r.land.owner[i] != 0 { heat[r.land.owner[i], default: 0] += Int(r.land[i].heat) } }; let a = (alive[.village] ?? []).map { v in (v, l == .crowds ? Double(r.members[v]?.count ?? 0) / Double(max(1, land[v] ?? 1)) * 100 : Double(heat[v] ?? 0) / Double(max(1, land[v] ?? 1))) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }, most = max(1, a.map { abs($0.1) }.max() ?? 1); return a.map { Page.Line(r.groups[$0]!.name, "\(Int($1.rounded()))", bar: Float(max(0, $1) / most), colour: r.groups[$0]!.banner.colour, link: .group($0)) }
        default: return [] } }
    static func tint(_ n: UInt8) -> UInt32 { let h = Dice.hash(UInt64(n), 77); return UInt32(60 + h % 170) << 16 | UInt32(60 + h / 256 % 170) << 8 | UInt32(60 + h / 65536 % 170) }
    /// Each around everybody, a little.
    private func around(_ r: Realm, _ colour: (BodyID, Soul) -> UInt32) -> [UInt32] { var z = [UInt32](repeating: 0, count: r.land.tiles.count); for id in r.souls.keys.sorted() where r.isAlive(id) { let c = colour(id, r.souls[id]!); if c != 0, let p = r.place(id) { for i in r.land.under(p, Brush(radius: 1, shape: .square)) { z[i] = c } } }; return z }
    /// With an empty hand the war map shows the view from the court under the pointer.
    func relations(_ hover: Stroke?, _ r: Realm) -> (zones: [UInt32], hint: String)? {
        guard let hover, hover.power == "look" else { return nil }
        let home: Ref
        if case let .being(id)? = hover.hit, let s = r.souls[id], s[.kingdom] != 0 { home = s[.kingdom] }
        else { home = r.groups[r.owner(at: hover.at)]?.parent ?? 0 }
        guard let court = r.groups[home], court.kind == .kingdom, court.ended == nil else { return nil }
        var colours: [Ref: UInt32] = [:]
        for v in r.groups.values where v.kind == .village && v.ended == nil && v.parent != 0 {
            if v.parent == home { colours[v.id] = 0xF3CF55 }
            else if r.isAtWar(home, v.parent) { colours[v.id] = 0xD1493F }
            else if court.parent != 0 && r.groups[v.parent]?.parent == court.parent { colours[v.id] = 0x58BD83 }
            else { colours[v.id] = 0x7389A1 }
        }
        return (r.land.owner.map { colours[$0] ?? 0 }, "\(court.name) in gold · enemies red · allies green · neutral blue")
    }
    public func zones(_ l: Layer, _ r: Realm) -> [UInt32]? { switch l {
        case .biomes: return r.land.tiles.map { $0.biome == .none || $0.soil.isSea ? 0 : Self.tint($0.biome.rawValue) }
        case .warmth: return r.land.tiles.map { t in t.heat == 0 ? 0 : t.heat > 0 ? 0x603020 + (UInt32(min(100, Int(t.heat))) << 16) : 0x203060 + UInt32(min(100, -Int(t.heat))) }
        case .sickness: var z = around(r) { _, s in s.statuses.keys.contains(where: HandDomain.ills.contains) ? 0xD1493F : 0 }; for (i, t) in r.land.tiles.enumerated() where t.taint > 0 && z[i] == 0 { z[i] = 0x4E9A45 }; return z
        case .crowds: let w = r.land.width, side = 4, across = (w + side - 1) / side; var n = [Int](repeating: 0, count: across * ((r.land.depth + side - 1) / side)); for id in r.souls.keys { if let p = r.place(id), let i = r.land.index(p) { n[i / w / side * across + i % w / side] += 1 } }; let most = max(1, n.max() ?? 1); return r.land.tiles.indices.map { i in let c = n[i / w / side * across + i % w / side]; return c == 0 ? 0 : UInt32(80 + 175 * c / most) << 16 | UInt32(60 + 100 * c / most) << 8 | 0x40 }
        case .makes: return around(r) { _, s in s[.make] == 0 ? 0 : Self.shade(s[.make], r) }; case .favourites: return around(r) { _, s in s.isFavourite ? 0xF3CF55 : 0 }; case .beings: return around(r) { _, s in Self.tint(UInt8(truncatingIfNeeded: s.species.utf8.reduce(0) { $0 &* 31 &+ Int($1) })) }
        case .families: return around(r) { _, s in s[.family] == 0 ? 0 : Self.shade(s[.family], r) }; case .armies: return around(r) { _, s in r.groups[s[.army]].map { r.groups[$0.parent]?.banner.colour ?? $0.banner.colour } ?? 0 }; case .plots: return around(r) { _, s in s[.plot] == 0 ? 0 : 0xB58CFF }
        // Everybody at war, each side in its own colour.
        case .wars: count(r); var at = Set<Ref>(); for w in alive[.war] ?? [] { at.formUnion(r.groups[w]!.sides.joined()) }; return r.land.owner.map { v in guard v != 0, let k = r.groups[v]?.parent, at.contains(k) else { return 0 }; return r.groups[k]!.banner.colour }
        default: return nil } }
    static func shade(_ g: Ref, _ r: Realm) -> UInt32 { Self.tint(UInt8(truncatingIfNeeded: Int(g) &* 37)) }

    // MARK: Marks
    public func marks(_ r: Realm) -> [Mark] { var out: [Mark] = []; func above(_ id: BodyID, _ h: Float = 1.5) -> SIMD3<Float>? { r.people.being(id).map { $0.place + SIMD3(0, 0, h * (r.build(id)?.stature ?? 1)) } }
        if on.contains("lights") { for id in r.souls.compactMap({ $0.value.isFavourite ? $0.key : nil }).sorted() { if let p = above(id, 1.8), out.count < 60 { out.append(Mark(.favourite, at: p, text: name(id, r), colour: 0xF3CF55)) } } }
        let kinds = on.intersection(["names", "moods", "tasks", "kinds", "statuses"]); if !kinds.isEmpty { let first = r.loop.isEmpty ? r.souls.keys.sorted { let a = r.souls[$0]!, b = r.souls[$1]!; return (a.isFavourite ? 1 : 0, a.office.isEmpty ? 0 : 1, a.renown, $1) > (b.isFavourite ? 1 : 0, b.office.isEmpty ? 0 : 1, b.renown, $0) } : r.loop
            for id in first.lazy.filter({ r.isAlive($0) && !r.held.contains($0) }).prefix(80) { guard let s = r.souls[id], var p = above(id, 1.6) else { continue }; func put(_ k: Mark.Kind, _ t: String, _ c: UInt32) { if !t.isEmpty { out.append(Mark(k, at: p, text: t, colour: c)); p.z += 0.5 } }
                if kinds.contains("names") { put(.name, s.name, r.groups[s[.kingdom]]?.banner.colour ?? 0xF4F1E6) }; if kinds.contains("tasks") { put(.task, s.task, 0xF4F1E6) }; if kinds.contains("moods") { put(.mood, Words.mood(s.mood), s.mood < -0.25 ? 0xD1493F : s.mood < 0.25 ? 0xF3CF55 : 0x9BD45A) }; if kinds.contains("kinds") { put(.species, Words.species(s.species), 0x5FC9D6) }; if kinds.contains("statuses") { put(.status, s.statuses.keys.sorted().prefix(3).map { Words.name(.status, $0) }.joined(separator: ", "), 0xA35BC9) } } }
        if on.contains("unknown") { let ids = r.souls.keys.sorted(); if !ids.isEmpty { let n = Int(r.steps / 8) * 120 % ids.count; for id in ids[n..<min(ids.count, n + 120)] { if keys(of: id, r).contains(where: { !found.contains($0) }) { bearers.insert(id) } else { bearers.remove(id) } } }; for id in bearers.sorted() { guard r.souls[id] != nil else { bearers.remove(id); continue }; if let p = above(id), out.count < 200 { out.append(Mark(.status, at: p, text: "?", colour: 0x5FC9D6)) } } }
        return out }

    struct Saved: Codable { var on, found: Set<String>, earned: [String: Double], world: [String: [Float]], pending: [Event: Int]?, atStart: [String: Int]?, given: Set<String>? }
    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(Saved(on: on, found: found, earned: earned, world: world, pending: pending, atStart: atStart, given: given)) }
    public func load(_ d: Data, _ r: Realm) throws { guard !d.isEmpty else { return }; let s = try PropertyListDecoder().decode(Saved.self, from: d); (on, found, earned, world) = (s.on, s.found, s.earned, s.world); pending = s.pending ?? [:]; atStart = s.atStart ?? [:]; given = s.given ?? []; settles = nil; page = nil }
}
