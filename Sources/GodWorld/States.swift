import Foundation
import simd
import VoxelEngine
import WorldSim

/// Why somebody is loyal, or how a kingdom feels about another: the sum decides, the lines are shown.
public typealias Reason = (text: String, weight: Float)

/// Kingdoms and what holds them together: rulers, borders, war, plots, clans, cultures, faiths, tongues and books.
public final class StatesDomain: Domain {
    public static let name = "states", powers: [Power] = Offices.powers, laws: [Law] = Offices.laws, urges: [Urge] = Offices.urges + [murderUrge]
    public static let entries: [Entry] = Customs.all.map(\.entry) + Schemes.entries + Library.kinds + Offices.entries + Offices.activities
    public init() {}

    // Kept: how tongues sound, how cultures name things, who ruled, until when a truce lasts, where wars were won.
    var tongues: [Ref: Sounds] = [:], recipes: [Ref: [Int: [String]]] = [:], rulers: [Ref: [String]] = [:], truces: [SIMD2<Ref>: Double] = [:]
    // Worked out again from the realm.
    var alive: [GroupKind: [Ref]] = [:], armyOf: [Ref: Ref] = [:], area: [Ref: Int] = [:], touching: Set<SIMD2<Ref>> = [], shore: [Int32] = [], isListed = false
    var shelves: [Ref: [Ref]] = [:], temples: [Ref: SIMD2<Float>] = [:], yards: [Ref: SIMD2<Float>] = [:]
    /// A matching neighbour may change the map shade once, not every time the border moves.
    var shades: [Ref: (banner: UInt32, map: UInt32)] = [:]
    var stepsSincePlan = 0, perStep = 1, chores: [(Chore, Ref)] = [], news: [Tiding] = [], busy: [BodyID: (urge: String, since: Double, seen: Double)] = [:], foes: [BodyID: (BodyID, Double)] = [:], waiting: Set<Ref> = [], painter: Ref = 0, lap = 1.0, lapped = -1.0
    /// Armies use the same routes and ships as settlers.
    var waitingForShip: Set<Ref> = []
    /// Villages with a ferry of their own: their armies cross water.
    var harbours: Set<Ref> = []
    enum Chore { case kingdom, village, war, plot, belief, clan, family, alliance, book }

    public func begin(_ r: Realm) { r.namer = { [unowned self, unowned r] k, id in self.name(k, by: id, r) } }
    struct Kept: Codable { var tongues: [Ref: Sounds], recipes: [Ref: [Int: [String]]], rulers: [Ref: [String]], truces: [[Double]] }
    public func save(_ r: Realm) throws -> Data { try PropertyListEncoder.binary.encode(Kept(tongues: tongues, recipes: recipes, rulers: rulers, truces: truces.sorted { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }.map { [Double($0.key.x), Double($0.key.y), $0.value] })) }
    public func load(_ d: Data, _ r: Realm) throws { let k = try PropertyListDecoder().decode(Kept.self, from: d); (tongues, recipes, rulers) = (k.tongues, k.recipes, k.rulers); truces = Dictionary(k.truces.map { (SIMD2(Ref($0[0]), Ref($0[1])), $0[2]) }) { a, _ in a }; begin(r); list(r); shore = []; area = [:]; chores = []; busy = [:]; foes = [:]; waiting = []; waitingForShip = []; news = []; lapped = -1; lap = 1 }

    // MARK: Asking
    func num(_ g: Ref, _ k: String, _ r: Realm) -> Double { r.groups[g]?.numbers[k] ?? 0 }
    func lives(_ g: Ref, _ r: Realm) -> Bool { g != 0 && r.groups[g] != nil && r.groups[g]!.ended == nil }
    func all(_ k: GroupKind) -> [Ref] { alive[k] ?? [] }
    func folk(_ g: Ref, _ r: Realm) -> [BodyID] { (r.members[g] ?? []).filter { r.isAlive($0) } }
    func isAdult(_ id: BodyID, _ r: Realm) -> Bool { r.isAlive(id) && r.souls[id].map { $0.isGrown && !$0.isEgg } ?? false }
    func adults(_ g: Ref, _ r: Realm) -> [BodyID] { (r.members[g] ?? []).filter { isAdult($0, r) } }
    /// Can hold an office, a thought and a pen.
    func thinks(_ id: BodyID, _ r: Realm) -> Bool { r.souls[id].map { s in Lore.species[s.species]?.isSapient ?? false || s[.village] != 0 } ?? false && r.thinker?(id) ?? true }
    func ruler(_ g: Ref, _ r: Realm) -> BodyID? { r.groups[g]?.leader.flatMap { r.isAlive($0) ? $0 : nil } }
    func pair(_ a: Ref, _ b: Ref) -> SIMD2<Ref> { SIMD2(min(a, b), max(a, b)) }
    public func villages(of k: Ref, _ r: Realm) -> [Ref] { all(.village).filter { r.groups[$0]?.parent == k } }
    public func kingdoms(of alliance: Ref, _ r: Realm) -> [Ref] { all(.kingdom).filter { r.groups[$0]?.parent == alliance } }
    public func wars(of k: Ref, _ r: Realm) -> [Ref] { all(.war).filter { r.groups[$0]!.sides.contains { $0.contains(k) } } }
    public func armies(of k: Ref, _ r: Realm) -> [Ref] { all(.army).filter { r.groups[$0]?.parent == k } }
    public func books(in v: Ref, _ r: Realm) -> [Ref] { (shelves[v] ?? []).filter { lives($0, r) && r.groups[$0]!.parent == v } }
    public func official(_ k: GroupKind, of g: Ref, _ r: Realm) -> Ref { let x = Ref(num(g, "\(k)", r)); return lives(x, r) ? x : 0 }
    public func soldiers(_ k: Ref, _ r: Realm) -> Int { armies(of: k, r).reduce(0) { $0 + (r.members[$1]?.count ?? 0) } }
    /// Soldiers count double, villages five.
    public func power(_ k: Ref, _ r: Realm) -> Float { Float(soldiers(k, r) * 2 + (r.members[k]?.count ?? 0) + villages(of: k, r).count * 5) }
    /// The kingdoms by power, the strongest first.
    // A diplomatic round compares all the kingdoms. Count each village and army once,
    // without keeping a stale index across changes of ownership or combat losses.
    struct Standings {
        var villages: [Ref: [Ref]] = [:], strength: [Ref: Int] = [:], rank: [Ref] = []
    }
    func standings(_ r: Realm) -> Standings {
        var table = Standings()
        for k in all(.kingdom) { table.strength[k] = r.members[k]?.count ?? 0 }
        for v in all(.village) {
            let k = r.groups[v]!.parent
            table.villages[k, default: []].append(v)
            table.strength[k, default: 0] += 5
        }
        for a in all(.army) { table.strength[r.groups[a]!.parent, default: 0] += 2 * (r.members[a]?.count ?? 0) }
        let scores = table.strength
        table.rank = all(.kingdom).sorted { (scores[$1]!, $0) < (scores[$0]!, $1) }
        return table
    }
    func ranking(_ r: Realm) -> [Ref] { standings(r).rank }
    public func villageLimit(_ k: Ref, _ r: Realm) -> Int { guard let id = boss(k, r) else { return 2 }; let s = r.stats(id); return max(1, Int(s[.villageLimit] + s[.stewardship] / 5)) }
    func way(_ w: Way, _ k: GroupKind, of g: Ref, _ r: Realm) -> Double { let x = official(k, of: g, r); return Customs.way(w, k, r.groups[x]?.traits ?? []) }
    /// A number the culture of a village or kingdom has a say in.
    public func way(_ w: Way, _ g: Ref, _ r: Realm) -> Double { w == .loyalty || w == .tax || w == .tribute ? Customs.way(w, .kingdom, r.groups[r.groups[g]?.kind == .village ? r.groups[g]!.parent : g]?.traits ?? []) : way(w, .culture, of: g, r) }
    public func ways(_ g: Ref, _ r: Realm) -> Set<String> { r.groups[official(.culture, of: g, r)]?.traits ?? [] }
    /// Shares of what somebody has earned: from the villager to the village leader, and from him to the king.
    public func tax(_ k: Ref, _ r: Realm) -> Double { share(k, r.groups[k]?.numbers["taxed"], way(.tax, k, r), r) }
    public func tribute(_ k: Ref, _ r: Realm) -> Double { share(k, r.groups[k]?.numbers["tributed"], way(.tribute, k, r), r) }
    /// What was ordered, or the king's whim, and the custom. A whim that has become the custom does not count twice: the stronger of the two does.
    private func share(_ k: Ref, _ fixed: Double?, _ custom: Double, _ r: Realm) -> Double {
        let whim = num(k, "levy", r), pull = whim * custom > 0 ? (abs(whim) > abs(custom) ? whim : custom) : whim + custom
        return min(1, max(0, fixed.map { $0 + custom } ?? 0.5 + pull))
    }
    public func smithing(in v: Ref, _ r: Realm) -> (ways: Set<String>, extra: Int) { let w = ways(v, r); return (w.filter { $0.hasPrefix("forge.") }, Int(way(.smithing, v, r))) }
    public func arts(of id: BodyID, _ r: Realm) -> [String] { [] }
    func title(_ g: Ref, _ r: Realm) -> String { r.groups[g]?.name ?? "nobody" }
    func called(_ id: BodyID?, _ r: Realm) -> String { id.map(r.say) ?? "somebody" }
    /// A house in a sentence. Older ones, and those you named, may carry the word already.
    func house(_ g: Ref, _ r: Realm) -> String { let n = title(g, r), l = n.lowercased()
        return l.hasPrefix("house ") || l.hasPrefix("the house ") ? n : l.hasPrefix("of the ") ? "the House of the " + n.dropFirst(7) : "House " + n }
    func middle(_ g: Ref, _ r: Realm) -> SIMD2<Float> { guard let x = r.groups[g] else { return .zero }; return x.kind == .village ? x.middle : r.groups[x.seat]?.middle ?? x.middle }
    func isNear(_ v: Ref, _ u: Ref, _ r: Realm) -> Bool { touching.contains(pair(v, u)) || simd_distance(middle(v, r), middle(u, r)) < 26 }
    func areNeighbours(_ a: Ref, _ b: Ref, _ r: Realm) -> Bool { let x = villages(of: a, r), y = villages(of: b, r); return x.contains { v in y.contains { isNear(v, $0, r) } } }
    /// Which piece of dry land a village stands on; 0: nobody has looked yet.
    func coast(_ v: Ref, _ r: Realm) -> Int32 { coast(middle(v, r), r) }
    func coast(_ p: SIMD2<Float>, _ r: Realm) -> Int32 { guard let i = r.land.index(p), i < shore.count else { return 0 }; return shore[i] }

    // MARK: Names
    /// A name in the tongue and by the customs of whoever founds it.
    public func name(_ k: GroupKind, by id: BodyID?, _ r: Realm) -> String { let s = id.flatMap { r.souls[$0] }, c = s?[.culture] ?? 0, l = s?[.language] ?? 0, kind = s?.species ?? "human"
        let sounds = tongues[l] ?? Sounds.sets[Naming.people(kind).sounds]
        switch k { case .war: return Wording.war("", s?.name ?? "somebody", "Elsewhere", &r.dice); case .alliance: return Wording.league(&r.dice)
            default: let first = recipes[c] ?? Naming.recipes(for: kind, &r.dice); return Naming.make(first[k.rawValue] ?? first[GroupKind.make.rawValue]!, sounds, sex: s?.sex ?? .none, &r.dice) } }
    func christen(_ id: BodyID, _ r: Realm) { guard r.souls[id]?.name.isEmpty == true, Lore.species[r.souls[id]!.species]?.isSapient == true else { return }; r.souls[id]!.name = name(.make, by: id, r) }
    /// Whatever a new group lacks: name, motto, banner.
    func complete(_ g: Ref, _ r: Realm) { guard let x = r.groups[g], x.kind != .make else { return }; if x.name.isEmpty || x.kind == .family && num(g, "named", r) == 0 { let n = name(x.kind, by: x.leader, r); r.groups[g]!.name = n; if x.kind == .family { r.groups[g]!.numbers["named"] = 1 } }
        if x.motto.isEmpty, [.kingdom, .clan, .alliance, .village].contains(x.kind) { r.groups[g]!.motto = Wording.motto(x.kind, &r.dice) }
        if x.banner == Banner() {
            let flying = all(x.kind).compactMap { $0 == g ? nil : r.groups[$0]?.banner.colour }
            var flag = Heraldry.new(beside: Array(flying.suffix(40)), &r.dice)
            if x.kind == .kingdom {
                let colours: [UInt32] = [0xD9574A, 0xE3B23C, 0x4C8FD9, 0xA873D1, 0x5FB87A, 0xE58BB0, 0x46B8B8, 0xB98A5A]
                let ground: [UInt32] = r.land.index(middle(g, r)).map { i -> [UInt32] in
                    var local = [LandDomain.colour(r.land[i])]
                    r.land.around(i) { local.append(LandDomain.colour(r.land[$0])) }
                    return local
                } ?? []
                let recent = flying.suffix(colours.count - 1)
                // Prefer a fresh colour, but never at the cost of losing it in the terrain.
                func score(_ c: UInt32) -> Float {
                    let contrast = ground.lazy.map { Heraldry.apart(c, $0) }.min() ?? 1
                    let last = recent.lastIndex(of: c)
                    let novelty = last.map { Float(recent.endIndex - $0 - 1) / Float(colours.count) } ?? 1
                    return min(0.38, contrast) + min(contrast / 0.30, 1) * 0.12 * novelty - Heraldry.apart(c, flag.colour) * 0.04
                }
                flag.colour = colours.max { score($0) < score($1) }!
                if Heraldry.apart(flag.colour, flag.second) < 0.25 { flag.second = 0x2A211C }
            }
            r.groups[g]!.banner = flag
        }
        if x.kind == .culture, recipes[g] == nil { recipes[g] = Naming.recipes(for: x.leader.flatMap { r.souls[$0]?.species } ?? "human", &r.dice); tell(ways: g, r) }; if x.kind == .language, tongues[g] == nil { tongues[g] = Sounds.sets[Naming.people(x.leader.flatMap { r.souls[$0]?.species } ?? "human").sounds] } }
    /// Towns read the building customs of a culture as numbers.
    func tell(ways c: Ref, _ r: Realm) { guard let t = r.groups[c]?.traits else { return }; func w(_ x: Way) -> Double { Customs.way(x, .culture, t) }; let plan = t.compactMap { Customs.ways["culture." + $0]?[.plan] }.min { (x: Double, y: Double) -> Bool in func key(_ p: Double) -> Double { p < 2 || p > 15 ? p + 100 : p }; return key(x) < key(y) } ?? 0
        r.groups[c]!.numbers.merge(["build.dense": w(.housing), "build.roads": w(.roads), "build.towers": w(.towers), "build.statues": w(.statues), "build.plan": plan, "build.scale": max(1, w(.scale)), "build.claims": w(.claims), "build.workAge": w(.workAge)]) { $1 } }

    // MARK: Running
    func list(_ r: Realm) { alive = [:]; armyOf = [:]; for g in r.groups.values where g.ended == nil { alive[g.kind, default: []].append(g.id) }; for k in alive.keys { alive[k]!.sort() }; for a in all(.army) { if let v = r.groups[a]?.seat { armyOf[v] = a } }; shelves = Dictionary(grouping: all(.book)) { r.groups[$0]?.parent ?? 0 }; isListed = true }
    public func step(_ r: Realm) {
        stepsSincePlan += 1
        if !isListed || r.tidings.contains(where: { $0.event == .founded || $0.event == .ended }) { list(r) }
        if shore.isEmpty, !all(.village).isEmpty { census(r) }
        for t in r.tidings { hear(t, r) }
        if r.tidings.contains(where: { $0.event == .month }) { plan(r) }
        // A month's work, spread over it.
        if !chores.isEmpty { for _ in 0..<perStep { guard let (c, g) = chores.popLast() else { break }; if lives(g, r) { work(c, g, r) } } }
        if !news.isEmpty { let n = min(news.count, 80); for t in news.suffix(n) where t.who.map(r.isAlive) ?? t.other.map(r.isAlive) ?? false { r.tell(t) }; news.removeLast(n) }
        let slot = Ref(r.steps % 30); if slot == 0 { if lapped >= 0 { lap = r.time - lapped }; lapped = r.time }
        for v in all(.village) where v % 30 == slot { watch(v, r) }; for a in all(.army) where a % 30 == slot && lives(a, r) { muster(a, r) } }
    private func plan(_ r: Realm) { census(r); let m = Int(r.time / Realm.month); chores = []; for id in busy.keys where !r.isAlive(id) { busy[id] = nil }; for id in foes.keys where !r.isAlive(id) { foes[id] = nil }
        // Taken from the end: kingdoms first.
        if m % 3 == 0 { for g in all(.family) { chores.append((.family, g)) } }; for g in all(.book) where Ref(m % 12) == g % 12 { chores.append((.book, g)) }
        for k in [GroupKind.culture, .religion, .language] { for g in all(k) { chores.append((.belief, g)) } }; for g in all(.clan) { chores.append((.clan, g)) }; for g in all(.plot) { chores.append((.plot, g)) }; for g in all(.alliance) { chores.append((.alliance, g)) }; for g in all(.war) { chores.append((.war, g)) }; for g in all(.village) { chores.append((.village, g)) }; for g in all(.kingdom) { chores.append((.kingdom, g)) }
        let slots = max(1, stepsSincePlan * 4 / 5); stepsSincePlan = 0
        perStep = max(1, (chores.count + slots - 1) / slots); if m % 12 == 0 { sample(r) } }
    private func work(_ c: Chore, _ g: Ref, _ r: Realm) { switch c { case .kingdom: govern(g, r); case .village: tend(g, r); case .war: wage(g, r); case .plot: brew(g, r); case .belief: believe(g, r); case .clan: gather(g, r); case .family: visit(g, r); case .alliance: league(g, r); case .book: gatherDust(g, r) } }
    /// Who has how much land and who touches whom; once a year, which land hangs together.
    func census(_ r: Realm) { area = [:]; touching = []; temples = [:]; yards = [:]; harbours = []; for s in r.structures.values.sorted(by: { $0.id < $1.id }) where s.group != 0 && s.done >= 1 && s.health > 0 { if s.kind == "temple", temples[s.group] == nil { temples[s.group] = s.middle } else if s.kind == "barracks", yards[s.group] == nil { yards[s.group] = s.middle } else if s.kind == "ferryBoat" { harbours.insert(s.group) } }; let o = r.land.owner, w = r.land.width; var i = 0, last: Ref = 0, run = 0
        while i < o.count { let a = o[i]; if a != last { if last != 0 { area[last, default: 0] += run }; last = a; run = 0 }; run += 1
            if a != 0 { if (i + 1) % w != 0, o[i + 1] != 0, o[i + 1] != a { touching.insert(pair(a, o[i + 1])) }; if i + w < o.count, o[i + w] != 0, o[i + w] != a { touching.insert(pair(a, o[i + w])) } }; i += 1 }
        if last != 0 { area[last, default: 0] += run }; if shore.isEmpty || Int(r.time / Realm.month) % 12 == 0 { islands(r) } }
    private func islands(_ r: Realm) { let n = r.land.tiles.count; shore = .init(repeating: 0, count: n); var label: Int32 = 0, stack: [Int] = []; func dry(_ i: Int) -> Bool { let t = r.land[i]; return !t.soil.isSea && t.soil != .summit }
        for s in 0..<n where shore[s] == 0 && dry(s) { label += 1; shore[s] = label; stack = [s]; while let i = stack.popLast() { r.land.around(i) { if shore[$0] == 0, dry($0) { shore[$0] = label; stack.append($0) } } } } }
    private func sample(_ r: Realm) { for k in [GroupKind.kingdom, .village, .clan, .culture, .religion, .language, .alliance] { for g in all(k) { let m = r.members[g] ?? []
            var people = m.count, land = 0; if k == .alliance { people = 0; for x in kingdoms(of: g, r) { people += r.members[x]?.count ?? 0 } }; if k == .village { land = area[g] ?? 0 } else if k == .kingdom { for v in villages(of: g, r) { land += area[v] ?? 0 } }
            for (n, x) in [("people", Float(people)), ("land", Float(land)), ("money", Float(r.groups[g]!.money)), ("kills", Float(num(g, "kills", r)))] { r.groups[g]!.years[n, default: []].append(x); if r.groups[g]!.years[n]!.count > 400 { r.groups[g]!.years[n]!.removeFirst(100) } } } }
        // Small things that are long over go out of the books.
        for (id, g) in r.groups { if let e = g.ended, !g.isFavourite, [.plot, .family, .army].contains(g.kind), r.years - e > (g.kind == .family ? 60 : 12) { r.groups[id] = nil; r.members[id] = nil } } }
    /// Tells every citizen, a few dozen a step. News have no subject; the one tiding that has is the event itself.
    func spread(_ e: Event, to g: [Ref], by isDoer: Bool, _ r: Realm) { for k in g { for id in r.members[k] ?? [] { news.append(isDoer ? Tiding(e, nil, by: id, word: "news") : Tiding(e, id, word: "news")) } } }

    private func hear(_ t: Tiding, _ r: Realm) { if t.word == "news" { return }; switch t.event {
        case .founded: if case let .group(g)? = t.subject, lives(g, r) { complete(g, r); if r.groups[g]!.kind == .village { arrive(g, byYou: t.isYours, r) } }
        case .ended: if case let .group(g)? = t.subject, r.groups[g]?.kind == .village { for b in books(in: g, r) { lose(b, "went down with \(title(g, r))", r) }; if let a = armyOf[g], lives(a, r) { r.end(a) } } else if case let .group(a)? = t.subject, r.groups[a]?.kind == .army { waiting.remove(a); waitingForShip.remove(a) }
        case .joined: guard let id = t.who else { return }; if t.word == "city" { christen(id, r) }; if case let .group(g)? = t.subject, r.groups[g]?.kind == .village { sync(id, r) }
        case .left: if let id = t.who, case let .group(g)? = t.subject { departed(id, g, r) }
        case .born: if let id = t.who { newborn(id, r) }
        case .died: if let id = t.who { fallen(id, t.other, r) }
        case .talked: if let a = t.who, let b = t.other { talk(a, b, r) }
        case .mated, .fellInLove: if let a = t.who, let b = t.other { across(a, b, t.event, r) }; if let a = t.who, let b = t.other, r.dice.roll() < 0.35 { let k = r.dice.pick([GroupKind.religion, .culture, .language])!; win(a, by: b, k, 0.5, r) }
        case .slept: if let id = t.who, let p = t.at { dream(id, p, r) }
        case .grew: if let id = t.who, let m = r.souls[id]?.mother ?? r.souls[id]?.father, let s = r.souls[m], has(id, .culture, "handeddown", r) { r.souls[id]!.level = max(r.souls[id]!.level, 1 + s.level / 2); r.renew(id) }
        case .levelled: if let id = t.who, t.word != "extra", has(id, .culture, "extralesson", r) { r.souls[id]!.level += 1; r.renew(id); r.tell(Tiding(.levelled, id, at: t.at, word: "extra")) }
        case .hurt: if let id = t.who, let by = t.other { offer(id, by, r) }
        case .disaster: if let p = t.at { omen(at: p, isYours: t.isYours, r) }
        case .blast: if t.word == "meteor" || t.word == "pebble", let p = t.at { for v in all(.village) where simd_distance(r.groups[v]!.middle, p) < 16 { set(v, "star", r.years, r) } }
        case .spell: if let id = t.other, let f = r.souls[id]?[.religion], r.groups[f]?.traits.contains("bloodbond") == true, r.souls[id]![.clan] == 0 { r.afflict(id, "stunned", for: 4); r.cheer(id, -0.2, "The words asked for my surname."); r.harm(id, 8, .curse) }
        case .ruined: lostHouse(t, r); if case let .structure(s)? = t.subject { for b in all(.book) where r.groups[b]?.seat == s { lose(b, "burnt with the shelf it stood on", r) } }
        case .captured: if case let .group(v)? = t.subject, r.groups[v]?.kind == .village, lives(v, r) { bondCapture(v, r) }
        case .ate: if t.word == "kin" || t.word == "famine" { tableMeal(t, r) }
        default: break } }
    func has(_ id: BodyID, _ k: GroupKind, _ trait: String, _ r: Realm) -> Bool { r.souls[id].flatMap { r.groups[$0[k]]?.traits.contains(trait) } ?? false }
    func set(_ g: Ref, _ k: String, _ v: Double?, _ r: Realm) { r.groups[g]?.numbers[k] = v }

    // MARK: Belonging
    /// Whoever lives in a village is its king's subject and picks up what everybody there does.
    func sync(_ id: BodyID, _ r: Realm) { guard let s = r.souls[id], s[.village] != 0, let v = r.groups[s[.village]] else { return }
        if v.parent != 0, s[.kingdom] != v.parent, s.office != "king" { r.join(id, .kingdom, v.parent) }; if s[.army] != 0, r.groups[s[.army]]?.seat != v.id { r.join(id, .army, 0) }
        for k in [GroupKind.culture, .language, .religion] where s[k] == 0 { let o = official(k, of: v.id, r); if o != 0, thinks(id, r) { r.join(id, k, o) } } }
    private func newborn(_ id: BodyID, _ r: Realm) { guard r.isAlive(id), let s = r.souls[id] else { return }; let up = [s.mother, s.father].compactMap { $0 }.filter { r.souls[$0] != nil }
        for k in [GroupKind.village, .kingdom, .culture, .language, .religion] where r.souls[id]![k] == 0 { if let g = up.lazy.compactMap({ r.souls[$0]![k] }).first(where: { lives($0, r) }) { r.join(id, k, g) } }
        // Rulers' blood: the king's clan before a leader's, and any clan before none.
        if !up.isEmpty { let p = up.filter { r.souls[$0]![.clan] != 0 }.sorted { (seniority($0, r), $1) > (seniority($1, r), $0) }.first, c = p.map { r.souls[$0]![.clan] } ?? 0; if c != s[.clan] { r.join(id, .clan, c != 0 && hasRoom(c, r) ? c : 0) } }
        sync(id, r); christen(id, r) }
    private func seniority(_ id: BodyID, _ r: Realm) -> Int { switch r.souls[id]?.office { case "king": 3; case "leader", "heir": 2; case "chief": 1; default: 0 } }
    func hasRoom(_ clan: Ref, _ r: Realm) -> Bool { let x = Int(Customs.way(.limit, .clan, r.groups[clan]?.traits ?? [])); return (r.members[clan]?.count ?? 0) < (x == 0 ? 40 : x) }
    /// What the blood of this clan does when one of them dies. Nil: nothing out of the ordinary.
    func spill(_ clan: Ref, _ r: Realm) -> (harm: Float, reach: Float)? { guard clan != 0, let g = r.groups[clan] else { return nil }; let b = Customs.way(.blast, .clan, g.traits); return b > 1 ? (160, 5) : b > 0 ? (60, 2.5) : nil }
    private func fallen(_ id: BodyID, _ by: BodyID?, _ r: Realm) { guard let s = r.souls[id] else { return }; let p = r.place(id)
        if let b = spill(s[.clan], r), let p { r.tell(Tiding(.blast, id, by: id, at: p, amount: b.harm, radius: b.reach, subject: .group(s[.clan]))) }
        if let by, let o = r.souls[by] { if s[.kingdom] != o[.kingdom] { for w in all(.war) { let x = r.groups[w]!.sides; if let i = x.firstIndex(where: { $0.contains(s[.kingdom]) }), let j = x.firstIndex(where: { $0.contains(o[.kingdom]) }), i != j { r.groups[w]!.numbers["dead\(i)", default: 0] += 1; set(s[.kingdom], "blow.\(o[.kingdom])", r.years, r) } } }
            for k in [GroupKind.kingdom, .clan, .village, .religion, .culture] where o[k] != 0 { r.groups[o[k]]?.numbers["kills", default: 0] += 1 }
            // A family does not forget.
            if s[.family] != 0 { for x in (r.members[s[.family]] ?? []).prefix(12) where x != by && r.knowsKiller(by, of: id, witness: x) { r.feel(x, for: by, -0.5) } } }
        switch s.office { case "king": let k = s[.kingdom]; if r.groups[k]?.leader == id || r.groups[k]?.leader == nil { if r.groups[k]?.leader == id { nameHeir(k, r) }; r.groups[k]?.leader = nil; office(id, "", r); let killer = by.flatMap { r.souls[$0] }?.called; r.record(killer.map { "\($0) killed \(s.name), king of \(title(k, r))." } ?? "King \(s.name) of \(title(k, r)) is dead.", 0xD1493F, at: p, in: .rulers, of: .group(k)); close(k, killer.map { "was slain by \($0)" } ?? "died", r); set(k, "vacant", r.years, r); r.tell(Tiding(.dethroned, id, by: by, at: p, subject: .group(k)))
                if let by, let o = r.souls[by]?[.kingdom], o != 0, o != k { r.souls[by]?.renown += 60; grudge(k, against: o, "killed our king", r) } }
            case "leader": if let v = Optional(s[.village]), r.groups[v]?.leader == id { r.groups[v]!.leader = nil }
            case "captain": r.groups[s[.army]]?.leader = nil
            default: break } }
    /// Something one kingdom will hold against another for years.
    func grudge(_ k: Ref, against o: Ref, _ what: String, _ r: Realm) { set(k, "grudge.\(what).\(o)", r.years, r) }

    // MARK: Offices
    func office(_ id: BodyID, _ o: String, _ r: Realm) { guard r.souls[id] != nil, r.souls[id]!.office != o else { return }; r.souls[id]!.office = o; if !o.isEmpty, o != "captain", r.souls[id]![.army] != 0 { r.join(id, .army, 0) }; if !o.isEmpty, o != "captain", r.souls[id]!.job == "soldier" { r.souls[id]!.job = "" }; r.renew(id) }
    func close(_ k: Ref, _ how: String, _ r: Realm) { if let n = rulers[k]?.indices.last { rulers[k]![n] += " to \(Int(r.years)): \(how)" } }
    public func crown(_ id: BodyID, _ k: Ref, _ r: Realm, _ how: String = "is crowned") { guard lives(k, r), isHere(id, r), r.groups[k]!.leader != id || r.souls[id]!.office != "king" else { return }
        if let old = r.groups[k]!.leader, old != id, r.souls[old] != nil { office(old, "", r); if r.isAlive(old) { close(k, "was put aside", r); r.tell(Tiding(.dethroned, old, by: id, at: r.place(old), subject: .group(k))) } }
        if let o = r.souls[id]?[.kingdom], o != 0, o != k, r.groups[o]?.leader == id { abdicate(o, "left for another crown", r) }
        if let v = r.souls[id]?[.village], r.groups[v]?.leader == id { r.groups[v]!.leader = nil }
        r.join(id, .kingdom, k); let seat = r.groups[k]!.seat; if seat != 0, r.souls[id]![.village] != seat { r.join(id, .village, seat) }
        r.groups[k]!.leader = id; if r.groups[k]!.heir == id { r.groups[k]!.heir = nil; set(k, "heirByGod", nil, r) }; office(id, "king", r); set(k, "crowned", r.years, r); set(k, "vacant", nil, r); set(k, mark(id), nil, r); christen(id, r)
        if r.souls[id]![.clan] == 0 { newClan(id, r) }; let c = r.souls[id]![.clan], was = Ref(num(k, "clan", r)); var over = ""; if c != was { set(k, "clan", Double(c), r); set(c, "throned", 1, r); if was != 0 { over = " The throne goes from \(house(was, r)) to \(house(c, r))." } }
        rulers[k, default: []].append("\(r.souls[id]!.name), year \(Int(r.years))"); r.tell(Tiding(.crowned, id, at: r.place(id), word: r.souls[id]!.name, subject: .group(k)))
        r.record(r.dice.pick(["\(r.souls[id]!.name) \(how) in \(title(k, r)). The hat fits.", "\(title(k, r)) has a new king: \(r.souls[id]!.name).", "\(r.souls[id]!.name) \(how). \(title(k, r)) claps."])! + over, 0xF3CF55, at: middle(k, r), in: .rulers, of: .group(k)) }
    func isHere(_ id: BodyID, _ r: Realm) -> Bool { r.isAlive(id) && r.souls[id]?.isCivicFree == true }
    func abdicate(_ k: Ref, _ how: String, _ r: Realm) { guard let id = r.groups[k]?.leader else { return }; nameHeir(k, r); office(id, "", r); r.groups[k]!.leader = nil; close(k, how, r); set(k, "vacant", r.years, r); r.tell(Tiding(.dethroned, id, at: r.place(id), subject: .group(k))); r.record("King \(called(id, r)) of \(title(k, r)) \(how).", 0xE8C79A, at: middle(k, r), in: .rulers, of: .group(k)) }
    func appoint(_ id: BodyID, _ v: Ref, _ r: Realm) { if let old = r.groups[v]?.leader, old != id { office(old, "", r) }; r.join(id, .village, v); if r.groups[v]!.parent != 0 { r.join(id, .kingdom, r.groups[v]!.parent) }; r.groups[v]!.leader = id; office(id, "leader", r); set(v, "led", r.years, r); if r.souls[id]![.clan] == 0 { newClan(id, r) } }
    /// The best of them by the customs of this culture; without one, the oldest.
    func best(_ c: [BodyID], by culture: Ref, _ r: Realm) -> BodyID? { let t = r.groups[culture]?.traits ?? []; var c = c
        c.removeAll { r.souls[$0]?.isCivicFree != true }
        if t.contains("sons"), c.contains(where: { r.souls[$0]?.sex == .male }) { c.removeAll { r.souls[$0]?.sex != .male } }; if t.contains("daughters"), c.contains(where: { r.souls[$0]?.sex == .female }) { c.removeAll { r.souls[$0]?.sex != .female } }
        func score(_ id: BodyID) -> Float { guard let s = r.souls[id] else { return -.infinity }; let age = Float(r.years - s.born) / 200, rank: Float = t.contains("talkers") ? r.stats(id)[.diplomacy] : t.contains("famous") ? Float(s.renown) : t.contains("richest") ? Float(s.money) : t.contains("fighters") ? r.stats(id)[.warfare] : 0; return rank + (t.contains("youngest") ? -age : age) }
        return c.map { ($0, score($0)) }.max { ($0.1, $1.0) < ($1.1, $0.0) }?.0 }
    /// Nobody of a ruling house at hand: a throw of merit. The god's favourites throw three times.
    func merit(_ c: [BodyID], _ r: Realm) -> BodyID? { var top: Float = -1, won: BodyID?; for id in c where r.souls[id]?.isCivicFree == true { let s = r.stats(id), x = 3 + s[.diplomacy] + s[.warfare] + s[.stewardship]; for _ in 0..<(r.souls[id]!.isFavourite ? 3 : 1) { let n = r.dice.roll() * x; if n > top { (top, won) = (n, id) } } }; return won }
    /// Who would be king if this one fell down the stairs now: the king's own child, unless custom wants the best of the house.
    public func heir(of k: Ref, _ r: Realm) -> BodyID? { if num(k, "heirByGod", r) == 1, let h = r.groups[k]?.heir, isHere(h, r), r.souls[h]?[.kingdom] == k, r.groups[k]?.leader != h { return h }
        let king = r.groups[k]?.leader, culture = official(.culture, of: k, r)
        func may(_ id: BodyID) -> Bool { isHere(id, r) && id != king && r.souls[id]?[.kingdom] == k && r.souls[id]!.office != "king" && !isDisgraced(id, in: k, r) }
        // The throne is empty: what was settled while there was a king still stands.
        if king == nil, let h = r.groups[k]?.heir, may(h) { return h }
        let house = r.members[Ref(num(k, "clan", r))] ?? []
        if let king, ways(k, r).isDisjoint(with: ["talkers", "famous", "richest", "fighters"]) {
            let family = r.souls[king].map { r.members[$0[.family]] ?? [] } ?? []
            if let child = best((house + family).filter { (r.souls[$0]?.mother == king || r.souls[$0]?.father == king) && may($0) }, by: culture, r) { return child }
        }
        let all = house.filter(may), grown = all.filter { isAdult($0, r) }; return best(grown.isEmpty ? all : grown, by: culture, r) }
    /// Settles who comes next while the king, or his body, is still there to ask.
    func nameHeir(_ k: Ref, _ r: Realm) { guard let h = heir(of: k, r) else { return }; r.groups[k]!.heir = h; if r.souls[h]?.office == "" { office(h, "heir", r) } }

    // MARK: Kingdoms
    /// A village that belongs to nobody declares itself a kingdom, with ways, words and a ruling house of its own.
    func newKingdom(_ v: Ref, _ r: Realm) { let grown = adults(v, r).filter { thinks($0, r) }; guard let id = ruler(v, r).flatMap({ grown.contains($0) ? $0 : nil }) ?? merit(grown, r) else { return }
        for k in [GroupKind.culture, .language] where r.souls[id]![k] == 0 { think(up: k, by: id, r) }
        let k = r.found(.kingdom, name(.kingdom, by: id, r), by: id) { $0.seat = v }; r.groups[v]!.parent = k; isListed = false; list(r); complete(k, r); adoptWays(k, of: id, r); adoptWays(v, of: id, r)
        for x in r.members[v] ?? [] { r.join(x, .kingdom, k); sync(x, r) }; crown(id, k, r, "puts on a hat and calls it a crown"); r.record("The kingdom of \(title(k, r)) was founded in \(title(v, r)).", r.groups[k]!.banner.colour, at: middle(v, r), in: .places, of: .group(k)) }
    /// A daughter village: the mother kingdom's ways, its settlers' subjects.
    func settle(_ v: Ref, _ r: Realm) { let k = r.groups[v]!.parent; guard lives(k, r) else { r.groups[v]!.parent = 0; if !isCamp(v, r) { newKingdom(v, r) }; return }; for x in [GroupKind.culture, .language, .religion] { set(v, "\(x)", Double(official(x, of: k, r)), r) }; set(v, "joined", r.years, r); if let id = r.groups[v]!.leader, r.souls[id]?.office != "king" { appoint(id, v, r) }; for x in r.members[v] ?? [] { sync(x, r) } }
    func adoptWays(_ g: Ref, of id: BodyID, _ r: Realm) { guard let s = r.souls[id] else { return }; for x in [GroupKind.culture, .language, .religion] where s[x] != 0 && s[x] != Ref(num(g, "\(x)", r)) { set(g, "\(x)", Double(s[x]), r) } }
    /// Every month: is there a king, is there a capital, who comes next, what do we think of the others.
    private func govern(_ k: Ref, _ r: Realm) { let vs = villages(of: k, r), every = all(.village).count
        if every >= 4, vs.count * 10 >= every * 7 { if r.groups[k]?.numbers["alone"] == nil { set(k, "alone", r.years, r) } } else { set(k, "alone", nil, r) }
        guard !vs.isEmpty else { // In exile: weak, proud, and not for ever.
            if r.groups[k]!.numbers["exiled"] == nil { set(k, "exiled", r.years, r); r.groups[k]!.seat = 0; refreshWars(r) }; if folk(k, r).isEmpty || ruler(k, r) == nil || r.years - num(k, "exiled", r) > 6 { fall(k, r) } else { exile(k, r) }; return }
        set(k, "exiled", nil, r); if !vs.contains(r.groups[k]!.seat) { newSeat(k, r) }
        if ruler(k, r) == nil || r.souls[r.groups[k]!.leader!]?[.kingdom] != k { if r.groups[k]!.numbers["vacant"] == nil { set(k, "vacant", r.years, r); r.groups[k]!.leader = nil }; if r.years - num(k, "vacant", r) > 0.2 { succeed(k, r) } }
        guard lives(k, r) else { return }
        if let id = ruler(k, r) { let h = heir(of: k, r), was = r.groups[k]!.heir; if h != was { set(k, "heirByGod", nil, r); if let was, r.souls[was]?.office == "heir" { office(was, "", r) }; r.groups[k]!.heir = h }; if let h, r.souls[h]?.office == "" { office(h, "heir", r) }
            if r.souls[id]![.clan] != 0 { set(k, "clan", Double(r.souls[id]![.clan]), r) }
            // Sooner or later the realm does as the king does.
            if r.dice.roll() < 0.1 { adoptWays(k, of: id, r) }; mindRegent(k, r); if r.dice.roll() < 0.3 { scheme(by: boss(k, r) ?? id, r) }; if Int(r.time / Realm.month) % 12 == 0 { r.souls[id]!.experience += 6; r.souls[id]!.renown += 2 } }
        reign(k, vs, r); guard lives(k, r) else { return }
        // Opinions are used by plots and leagues, not by every possible pair each month.
        // Expire this kingdom's assessments; feeling() fills them when consulted.
        r.groups[k]!.regard.removeAll(keepingCapacity: true) }
    /// The most crowded village left becomes the capital, and the king moves.
    func newSeat(_ k: Ref, _ r: Realm) { guard let v = villages(of: k, r).max(by: { (r.members[$0]?.count ?? 0, $1) < (r.members[$1]?.count ?? 0, $0) }) else { return }; r.groups[k]!.seat = v; if let id = ruler(k, r), r.souls[id]?[.village] != v { if r.groups[v]?.leader == id { r.groups[v]!.leader = nil }; r.join(id, .village, v) }; r.record("\(title(v, r)) is the capital of \(title(k, r)) now.", 0xE8C79A, at: middle(v, r), in: .places, of: .group(k)) }
    /// A king is dead or gone.
    func succeed(_ k: Ref, _ r: Realm) { let vs = villages(of: k, r), ways = ways(k, r), mayBreak = r.isLaw("states.rebellions")
        if let h = heir(of: k, r) { let clan = Ref(num(k, "clan", r)), heirs = (r.members[clan] ?? []).filter { isAdult($0, r) && r.souls[$0]?.isCivicFree == true && r.souls[$0]?[.kingdom] == k && $0 != h }
            crown(h, k, r, "inherits the crown"); set(k, "heirByGod", nil, r); if ways.contains("splitbrain"), mayBreak, vs.count > 1, !heirs.isEmpty { shatter(k, heirs, r) }; return }
        let leaders = vs.compactMap { ruler($0, r) }
        if vs.count == 1 || ways.contains("unbroken") || !mayBreak { if let id = merit(leaders, r) ?? merit(adults(k, r).filter { thinks($0, r) }, r) { crown(id, k, r, "was chosen as king") }; return }
        // Nobody of the old house is left and nobody agrees who comes next: every village for itself.
        r.record("\(title(k, r)) has no king and no heir. It comes apart like wet bread.", 0xD1493F, at: middle(k, r), in: .places, of: .group(k)); let seat = r.groups[k]!.seat, pieces = [k] + vs.filter { $0 != seat }.map { breakAway([$0], from: k, by: nil, r) }; divided(pieces, r); if let id = ruler(seat, r) ?? merit(adults(seat, r).filter { thinks($0, r) }, r) { crown(id, k, r, "keeps the empty throne company") } }
    /// The heirs share it out: a village each, the old crown keeps at least as many as any of them.
    private func shatter(_ k: Ref, _ heirs: [BodyID], _ r: Realm) { let seat = r.groups[k]!.seat; var free = villages(of: k, r).filter { $0 != seat }, shares: [(BodyID, [Ref])] = []; r.record("The heirs of \(house(Ref(num(k, "clan", r)), r)) divided the kingdom of \(title(k, r)).", 0xE88A3A, at: middle(k, r), in: .places, of: .group(k))
        for h in heirs.prefix(4) where !free.isEmpty { let own = free.firstIndex { r.groups[$0]?.leader == h || r.souls[h]?[.village] == $0 } ?? 0; shares.append((h, [free.remove(at: own)])) }
        var n = 0, kept = 1; while !free.isEmpty, !shares.isEmpty { if kept <= (shares.map(\.1.count).max() ?? 0) { kept += 1; free.removeFirst(); continue }; shares[n % shares.count].1.append(free.removeFirst()); n += 1 }
        divided([k] + shares.map { breakAway($0.1, from: k, by: $0.0, r) }, r) }
    /// A crown in pieces is no revolt, but whoever was brought up on split crowns knows the feeling.
    private func divided(_ pieces: [Ref], _ r: Realm) {
        let rules = (lore("culture.splitbrain")?.rules ?? []).filter { $0.when == .to(.rebelled) }
        for g in pieces where g != 0 { for id in folk(g, r) where has(id, .culture, "splitbrain", r) { for rule in rules { r.follow(rule, Moment(me: id, other: nil, at: r.place(id), key: "culture.splitbrain")) } } }
    }
    /// These villages leave as one new kingdom.
    @discardableResult func breakAway(_ vs: [Ref], from k: Ref, by id: BodyID?, _ r: Realm) -> Ref { guard let seat = vs.first, let who = id ?? ruler(seat, r) ?? merit(adults(seat, r).filter { thinks($0, r) }, r) ?? folk(seat, r).first(where: { r.souls[$0]?.isCivicFree == true }), isHere(who, r) else { return 0 }
        let n = r.found(.kingdom, name(.kingdom, by: who, r), by: who) { $0.seat = seat }; isListed = false; list(r); complete(n, r); for x in [GroupKind.culture, .language, .religion] { set(n, "\(x)", Double(official(x, of: seat, r)), r) }; set(n, "mother", Double(k), r)
        for v in vs { move(v, to: n, r) }; crown(who, n, r); return n }
    /// A village changes hands with everybody in it. The old king runs.
    func move(_ v: Ref, to k: Ref, _ r: Realm) { let old = r.groups[v]!.parent; guard old != k else { return }; r.groups[v]!.parent = k; set(v, "joined", r.years, r); for n in ["sulk", "taken", "wound", "home"] { set(v, n, nil, r) }; set(v, "capture", nil, r); set(v, "captor", nil, r); let king = r.groups[old]?.leader
        if let a = armyOf[v], lives(a, r) { r.groups[a]!.banner = r.groups[k]!.banner; r.groups[a]!.parent = k; r.groups[a]!.target = nil }; if let king, r.souls[king]?[.village] == v { let next = villages(of: old, r).filter { $0 != v }.first ?? 0; if next == 0, r.dice.roll() < 0.3 { abdicate(old, "has thrown the crown into a hedge", r) } else { r.join(king, .village, next); r.record("King \(called(king, r)) has fled \(title(v, r)) through the kitchen.", 0xE8C79A, at: middle(v, r), in: .rulers, of: .group(old)) } }
        for id in r.members[v] ?? [] where id != king || r.souls[id]?.office != "king" { if r.souls[id]?.office == "heir" { office(id, "", r) }; r.join(id, .kingdom, k); sync(id, r) }
        if lives(old, r), r.groups[old]!.seat == v { r.groups[old]!.seat = 0; newSeat(old, r) } }
    /// The end of a kingdom.
    func fall(_ k: Ref, _ r: Realm) { guard lives(k, r) else { return }; r.record("\(title(k, r)) is no more. Its flag is a tablecloth now.", 0xD1493F, at: r.groups[k]!.middle, in: .places, of: .group(k)); if let id = r.groups[k]!.leader { office(id, "", r); close(k, "had nothing left to rule", r) }; if let h = r.groups[k]!.heir, r.souls[h]?.office == "heir" { office(h, "", r) }; let conflicts = wars(of: k, r); leave(k, r); for a in armies(of: k, r) { r.end(a) }; for v in villages(of: k, r) { r.groups[v]!.parent = 0 }; r.groups[k]!.parent = 0; r.end(k); isListed = false; list(r); for w in conflicts where lives(w, r) { wage(w, r) }; refreshWars(r) }

    // MARK: Villages
    private func tend(_ v: Ref, _ r: Realm) { let k = r.groups[v]!.parent; if !lives(k, r) { r.groups[v]!.parent = 0; if isCamp(v, r) { camp(v, r) } else { newKingdom(v, r) }; civicMonth(v, adults(v, r), r); return }; mend(v, k, r); let grown = adults(v, r), isTaken = num(v, "capture", r) > 0
        defer { if lives(v, r) { civicMonth(v, grown, r) } }
        if ruler(v, r) == nil || r.souls[r.groups[v]!.leader!]?[.village] != v { r.groups[v]!.leader = nil; if !isTaken, grown.count >= 4 { choose(v, grown, r) } }
        for id in grown where r.dice.roll() < 0.12 { sync(id, r) }
        if let id = ruler(v, r) { if r.dice.roll() < 0.1 { adoptWays(v, of: id, r) }; if r.dice.roll() < 0.3 { scheme(by: id, r) } }
        let faith = official(.religion, of: v, r); if faith != 0 { let old = folk(v, r).filter { r.souls[$0]?.office == "priest" }; for id in old where r.souls[id]![.religion] != faith { office(id, "", r) }; if !old.contains(where: { r.souls[$0]?.office == "priest" }), let id = grown.filter({ r.souls[$0]![.religion] == faith && r.souls[$0]!.isCivicFree && r.souls[$0]!.office.isEmpty && r.souls[$0]!.job != "soldier" && !isDisgraced($0, in: k, r) }).max(by: { (r.souls[$0]![.belief], $1) < (r.souls[$1]![.belief], $0) }) { office(id, "priest", r) } }
        // A writer among the clans.
        if let id = r.dice.pick(grown.filter { r.souls[$0]![.clan] != 0 }), r.dice.roll() < 0.12 { scheme(by: id, r) }
        let why = loyalty(v, r), sum = why.reduce(0) { $0 + $1.weight }; set(v, "loyalty", Double(sum), r); hire(v, grown, r); steal(v, r); if (Int(r.time / Realm.month) + Int(v)) % 12 == 0 { taxDay(v, r); reward(v, r) }
        // Unhappy for a decade and nobody dared a plot: one day the letters simply go unanswered.
        if sum < -25, v != r.groups[k]!.seat { set(v, "sulk", num(v, "sulk", r) + 1 / 12, r); if num(v, "sulk", r) > 10, r.isLaw("states.rebellions"), !isTaken { let n = breakAway([v], from: k, by: nil, r); if n != 0 { partBadly(n, from: k, r); r.tell(Tiding(.rebelled, ruler(n, r), by: ruler(k, r), at: middle(v, r), subject: .group(n))); spread(.rebelled, to: [k], by: false, r); spread(.rebelled, to: [n], by: true, r); r.record("\(title(v, r)) has stopped answering letters from \(title(k, r)). It is a kingdom now, apparently.", 0xE88A3A, at: middle(v, r), in: .places, of: .group(n)) } } } else { set(v, "sulk", nil, r) } }
    private func reward(_ v: Ref, _ r: Realm) { if let id = ruler(v, r) { r.souls[id]!.experience += 3; r.souls[id]!.renown += 1 } }
    private func choose(_ v: Ref, _ grown: [BodyID], _ r: Realm) { let k = r.groups[v]!.parent, c = Ref(num(k, "clan", r)), free = grown.filter { r.souls[$0]!.office != "king" && r.souls[$0]!.office != "priest" && thinks($0, r) && !isDisgraced($0, in: k, r) }, culture = official(.culture, of: v, r)
        let royal = c == 0 ? [] : (r.members[c] ?? []).filter { isAdult($0, r) && r.souls[$0]?[.kingdom] == k && ["", "heir"].contains(r.souls[$0]!.office) && !isDisgraced($0, in: k, r) }; let own = royal.filter { r.souls[$0]?[.village] == v }
        if let id = best(own, by: culture, r) ?? best(free.filter { r.souls[$0]![.clan] != 0 }, by: culture, r) ?? best(royal.filter { r.groups[k]?.heir != $0 }, by: culture, r) ?? merit(free, r) { appoint(id, v, r) } }
    /// Citizens hand their share to the village, the village to the crown; whoever holds a purse keeps a little of it, or a lot. Heavy rates are held against the king.
    private func taxDay(_ v: Ref, _ r: Realm) { let k = r.groups[v]!.parent, lead = ruler(v, r), king = ruler(k, r), rate = tax(k, r), up = tribute(k, r); var got = 0; let isCapital = r.groups[k]!.seat == v, to = lead ?? (isCapital ? king : nil)
        for id in r.members[v] ?? [] { guard let s = r.souls[id], s.loot > 0 else { continue }; let share = to == nil || id == king ? 0 : Int(Double(s.loot) * rate); r.souls[id]!.loot = 0; r.souls[id]!.money += s.loot - share; got += share; if share > 0 { r.cheer(id, rate > 0.65 ? -0.12 : rate < 0.35 ? 0.02 : -0.04, rate > 0.65 ? "They took nearly all of it." : "Tax day."); if let king { if rate > 0.65 { r.feel(id, for: king, -0.05) } else if rate < 0.35 { r.feel(id, for: king, 0.03) } } } }
        if let king, let lead, lead != king, up > 0.65 { r.feel(lead, for: king, -0.05) }; payArmy(v, k, r)
        guard let to, got > 0 else { return }; let on = king == nil ? 0 : Int(Double(got) * up); r.groups[v]!.money += skim(got - on, by: to, r); if let king, on > 0 { r.groups[k]!.money += skim(on, by: king, r) }; r.tell(Tiding(.gave, lead ?? to, by: king, at: middle(v, r), amount: Float(got), word: "tax")) }
    /// At war, the stronger side moves the fence at night.
    private func steal(_ v: Ref, _ r: Realm) { guard r.isLaw("states.steal"), let a = armyOf[v] else { return }; let k = r.groups[v]!.parent, mine = r.members[a]?.count ?? 0; guard mine > 0, let u = touching.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }).lazy.compactMap({ $0.x == v ? $0.y : $0.y == v ? $0.x : nil }).first(where: { r.isAtWar(k, r.groups[$0]?.parent ?? 0) && (armyOf[$0].flatMap { r.members[$0]?.count } ?? 0) < mine }) else { return }
        var left = Int(3 * way(.claims, v, r)); for i in r.land.owner.indices where r.land.owner[i] == u && simd_distance(r.land.middle(i), middle(u, r)) > 3 { var isEdge = false; r.land.around(i) { if r.land.owner[$0] == v { isEdge = true } }; if isEdge { r.land.owner[i] = v; left -= 1; if left == 0 { break } } } }
}
