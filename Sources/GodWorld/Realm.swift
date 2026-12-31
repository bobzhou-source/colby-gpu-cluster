import Foundation
import os
import simd
import VoxelEngine
import WorldSim

/// The whole of the god's world, on the simulation's queue only. Change traits, statuses, items and groups of a being through the functions here:
/// they renew its numbers and tell the others.
public final class Realm {
    /// A year of the realm in seconds, twelve months. A day is two years long: a sky that raced along with the months would only flicker.
    public static let year = 60.0, month = 5.0, day = 120.0, format = 1
    public internal(set) var time = 0.0, steps: UInt64 = 0
    public var years: Double { time / Self.year }
    /// 0...24; it begins in the morning.
    public var hour: Double { (time / Self.day * 24 + 8).truncatingRemainder(dividingBy: 24) }
    public var isNight: Bool { age == .blackout || hour < 6 || hour >= 20 }
    /// Every fourth night, and every night under twin moons.
    public var isFullMoon: Bool { isNight && (age == .twinMoons || nights % 4 == 3) }
    public internal(set) var nights = 0, isBloodMoon = false
    public var plan: WorldPlan, dice: Dice, land: Land
    public internal(set) var age = Age.morning; public var ages = AgeClock()
    public var souls: [BodyID: Soul] = [:], groups: [Ref: Group] = [:], items: [Ref: Item] = [:], structures: [Ref: Structure] = [:], clouds: [Ref: Cloud] = [:]
    /// Who belongs to a group, in the order they came. Changed by `join` and by death.
    public internal(set) var members: [Ref: [BodyID]] = [:]
    public internal(set) var laws: [String: Bool]
    /// Only valid during `begin`, `step`, `wield` and `describe`.
    public internal(set) unowned var people: any Populace
    public internal(set) var truth = Truth(), events: [SimEvent] = []
    /// What was told in the step before, and what is told now.
    public internal(set) var tidings: [Tiding] = []; var told: [Tiding] = []
    public internal(set) var history: [Happening] = []
    /// Whom the god steers, and how, see `Desk.drive`.
    public var driven: [BodyID] = []; public internal(set) var drive = Drive()
    public var news = CompanionNews()
    /// How often each entry's rules came true: links that exist only on paper stay at nothing.
    public internal(set) var tally: [String: Int] = [:]
    /// Lasting counts of the world, such as "killed by.wolf".
    public var counts: [String: Int] = [:]

    let parts: [any Domain]
    static let kinds: [any Domain.Type] = [LandDomain.self, SkyDomain.self, BodyDomain.self, LifeDomain.self, HorrorDomain.self, GoreDomain.self, TownsDomain.self, StatesDomain.self, RuinDomain.self, GiftsDomain.self, HandDomain.self, TalesDomain.self]
    public static let powers: [Power] = kinds.flatMap { $0.powers }, lawBook: [Law] = kinds.flatMap { $0.laws }
    /// What the parts offer to windows that stand before or beside the world.
    public static func setUp(_ power: String, _ now: Value?) -> Page? { kinds.lazy.compactMap { $0.setUp(power, now) }.first }
    public static var knobs: [(key: String, name: String)] { kinds.flatMap { $0.knobs } }
    public static var switches: [(key: String, name: String)] { kinds.flatMap { $0.switches } }
    public static func sketch(_ plan: WorldPlan, side: Int) -> [UInt32] { kinds.lazy.map { $0.sketch(plan, side: side) }.first { !$0.isEmpty } ?? [] }
    public static let partNames = kinds.map { $0.name }
    private let byName: [String: any Domain]
    private var nextInstance = CompanionNews.numbers.lowerBound; var nextRef: Ref = 1
    var builds: [BodyID: Build] = [:], dead: Set<BodyID> = [], lastBlow: [BodyID: (by: BodyID?, cause: Wound)] = [:], rota: [[BodyID]] = .init(repeating: [], count: 30), wasNight = false, wasFull = false
    var undone: [Before] = []

    public init(land: Land, people: any Populace, plan: WorldPlan) {
        (self.land, self.people, self.plan) = (land, people, plan); dice = Dice(seed: plan.seed); laws = Dictionary(uniqueKeysWithValues: Self.lawBook.map { ($0.id, $0.isOnAtFirst) })
        parts = Self.kinds.map { $0.init() }; byName = Dictionary(uniqueKeysWithValues: parts.map { (type(of: $0).name, $0) }) }
    /// Another part, when an event will not do: `r.part(LandDomain.self)`.
    public func part<D: Domain>(_ d: D.Type) -> D { byName[d.name] as! D }

    // MARK: Telling
    public func isLaw(_ id: String) -> Bool { laws[id] ?? false }
    public func setLaw(_ id: String, _ on: Bool) { guard laws[id] != nil, laws[id] != on else { return }; laws[id] = on; tell(Tiding(.ruled, word: id)) }
    public func setAge(_ a: Age) { guard a != age else { return }; age = a; tell(Tiding(.aged, word: a.rawValue)); record("\(a.title) begins.", 0xF3CF55, in: .disasters) }
    public func tell(_ t: Tiding) { told.append(t) }
    public func record(_ text: String, _ colour: UInt32 = 0xF4F1E6, at p: SIMD2<Float>? = nil, in section: Happening.Section = .places, of subject: Subject? = nil) { let h = Happening(year: years, text: text, colour: colour, place: p, section: section, subject: subject); history.append(h)
        if case let .group(g)? = subject { groups[g]?.milestones.append(h) }; if history.count > 3000 { history.removeFirst(500) } }
    /// Numbers for new instances, and for new groups, items and everything else a `Ref` names.
    public func instance() -> InstanceID { defer { nextInstance += 1 }; return nextInstance }
    public func ref() -> Ref { defer { nextRef += 1 }; return nextRef }

    // MARK: Beings
    /// Brings a new being to life with its soul; the usual way to make anybody. Nil where nobody can stand or the world is full.
    @discardableResult public func create(_ species: String, at p: SIMD2<Float>, shape: ((inout Soul) -> Void)? = nil) -> BodyID? {
        guard let s = Lore.species[species], let at = people.footing(near: p), let id = people.spawn(s.kind, at: at, look: UInt16(truncatingIfNeeded: dice.next())) else { return nil }
        var soul = Soul(species: species); soul.born = years; soul.traits = Set(s.traits); soul.sex = s.birth == .live || s.birth == .eggs ? (dice.roll() < 0.5 ? .female : .male) : .none; shape?(&soul); enrol(id, soul); tell(Tiding(.born, id, at: p)); return id }
    func enrol(_ id: BodyID, _ soul: Soul) { souls[id] = soul; rota[Int(id.index) % 30].append(id); builds[id] = nil; for k in GroupKind.allCases where soul[k] != 0 { members[soul[k], default: []].append(id) } }
    /// Its body is gone: so is the soul. Groups remain, even without anybody.
    func forget(_ id: BodyID) { guard let s = souls.removeValue(forKey: id) else { return }; for k in GroupKind.allCases where s[k] != 0 { members[s[k]]?.removeAll { $0 == id } }
        for i in s.items.values { if items[i]?.isFavourite == true, let t = s.lastTile { items[i]?.holder = .ground(t) } else if case .being(id)? = items[i]?.holder { items[i] = nil } }
        rota[Int(id.index) % 30].removeAll { $0 == id }; builds[id] = nil; dead.remove(id); lastBlow[id] = nil; driven.removeAll { $0 == id } }
    /// Takes somebody out of the world at once, without a death.
    public func erase(_ id: BodyID) { people.remove(id); forget(id) }
    public func place(_ id: BodyID) -> SIMD2<Float>? { people.being(id).map { SIMD2($0.place.x, $0.place.y) } }
    public func isAlive(_ id: BodyID) -> Bool { souls[id] != nil && !dead.contains(id) }
    public func has(_ id: BodyID, _ trait: TraitID) -> Bool { souls[id]?.traits.contains(trait) ?? false }
    public func has(status: StatusID, _ id: BodyID) -> Bool { souls[id]?.statuses[status].map { $0 > time } ?? false }
    public func has(_ id: BodyID, tag: Tag) -> Bool { build(id)?.tags.contains(tag) ?? false }
    public func stats(_ id: BodyID) -> Stats { build(id)?.stats ?? .plain }
    /// The way to hurt somebody: remembers who did it, so that death can be told. `amount`: health as in `Stats`; armour counts, except against sickness, hunger, age and the god's hand.
    public func harm(_ id: BodyID, _ amount: Float, _ cause: Wound, by other: BodyID? = nil, push: SIMD3<Float> = .zero) { guard amount > 0, isAlive(id), let b = build(id) else { return }
        let bare: Set<Wound> = [.sickness, .hunger, .age, .drowning, .hand, .curse], share = amount * (bare.contains(cause) ? 1 : 1 / (1 + max(0, b.stats[.armour]) / 50)) / max(1, b.stats[.health])
        lastBlow[id] = (other, cause); people.hurt(id, share, push: push, cause: cause); tell(Tiding(.hurt, id, by: other, at: place(id), amount: share, cause: cause)); if let x = people.being(id), x.isDead || x.health <= 0 { died(id) } }
    public func mend(_ id: BodyID, _ amount: Float, by other: BodyID? = nil) { guard amount > 0, let b = build(id) else { return }; people.heal(id, amount / max(1, b.stats[.health])); if dead.remove(id) != nil || other != nil { tell(Tiding(.healed, id, by: other, at: place(id), amount: amount)) } }
    func died(_ id: BodyID) { guard let s = souls[id], dead.insert(id).inserted else { return }; let blow = lastBlow[id], p = place(id); tell(Tiding(.died, id, by: blow?.by, at: p, cause: blow?.cause)); counts["died", default: 0] += 1; counts["died.\(blow.map { "\($0.cause)" } ?? "age")", default: 0] += 1
        if let k = blow?.by, souls[k] != nil { souls[k]!.kills += 1; tell(Tiding(.killed, id, by: k, at: p, cause: blow?.cause)) }
        // What was carried through life has its say at the end.
        for t in s.traits.sorted() { if let e = Lore.find(.trait, t), !e.ending.isEmpty { note(e.key); for x in e.ending { act(x, Moment(me: id, other: blow?.by, at: p, key: e.key)) } } } }

    public func gain(_ id: BodyID, _ trait: TraitID) { guard souls[id] != nil, !souls[id]!.traits.contains(trait) else { return }; for o in Lore.find(.trait, trait)?.against ?? [] { souls[id]!.traits.remove(o) }; souls[id]!.traits.insert(trait); renew(id) }
    public func lose(_ id: BodyID, _ trait: TraitID) { if souls[id]?.traits.remove(trait) != nil { renew(id) } }
    /// Again: as long as the longer of the two. `for` 0 or less: until it is cured.
    public func afflict(_ id: BodyID, _ status: StatusID, for seconds: Double) { guard isAlive(id) else { return }; let isNew = souls[id]!.statuses[status] == nil; for o in Lore.find(.status, status)?.against ?? [] { souls[id]!.statuses[o] = nil }
        souls[id]!.statuses[status] = seconds <= 0 ? .greatestFiniteMagnitude : max(souls[id]!.statuses[status] ?? 0, time + seconds); if isNew { renew(id) } }
    /// Ends it early, without its ending.
    public func cure(_ id: BodyID, _ status: StatusID) { if souls[id]?.statuses.removeValue(forKey: status) != nil { renew(id) } }
    /// Becomes another kind and stays itself: name, traits, family and all.
    public func turn(_ id: BodyID, into species: String, forSeconds s: Double = 0, by other: BodyID? = nil) { guard let k = Lore.species[species], let was = souls[id]?.species, was != species, let b = people.being(id) else { return }
        people.turn(id, into: k.kind, look: b.look); souls[id]!.was = souls[id]!.was ?? was; souls[id]!.turnsBack = s > 0 ? time + s : nil; if souls[id]!.was == species { souls[id]!.was = nil }
        for t in Lore.species[was]?.traits ?? [] where !k.traits.contains(t) { souls[id]!.traits.remove(t) }; souls[id]!.traits.formUnion(k.traits); souls[id]!.species = species; renew(id); tell(Tiding(.turned, id, by: other, at: place(id), word: was)) }
    public func remember(_ id: BodyID, _ m: Memory) { guard souls[id] != nil else { return }; souls[id]!.memories.append(m); if souls[id]!.memories.count > 12, let i = souls[id]!.memories.indices.min(by: { souls[id]!.memories[$0].weight < souls[id]!.memories[$1].weight }) { souls[id]!.memories.remove(at: i) } }
    public func cheer(_ id: BodyID, _ change: Float, _ thought: String) { guard souls[id] != nil else { return }; souls[id]!.mood = max(-1, min(1, souls[id]!.mood + change)); if souls[id]!.thoughts.last?.text != thought { souls[id]!.thoughts.append(.init(text: thought, change: change, year: years)); if souls[id]!.thoughts.count > 12 { souls[id]!.thoughts.removeFirst() } } }
    public func feel(_ id: BodyID, for other: BodyID, _ change: Float) { guard id != other, souls[id] != nil else { return }; souls[id]!.feelings[other] = max(-1, min(1, (souls[id]!.feelings[other] ?? 0) + change))
        if souls[id]!.feelings.count > 12, let least = souls[id]!.feelings.min(by: { (abs($0.value), $0.key) < (abs($1.value), $1.key) }) { souls[id]!.feelings[least.key] = nil } }
    /// What `a` thinks of `b`, -1...1: what it lived through with it, what it thinks of its like, and what their groups think of each other.
    public func regard(_ a: BodyID, _ b: BodyID) -> Float { guard let x = souls[a], let y = souls[b], let i = build(a), let j = build(b) else { return 0 }; var n = x.feelings[b] ?? 0; for (t, v) in i.regard where j.tags.contains(t) { n += v }
        if x.lover == b || x.friend == b { n += 0.5 }; if x[.family] != 0, x[.family] == y[.family] { n += 0.4 }; if x[.kingdom] != 0, x[.kingdom] == y[.kingdom] { n += 0.2 } else if isAtWar(x[.kingdom], y[.kingdom]) { n -= 0.8 }
        if x[.religion] != 0, x[.religion] == y[.religion] { n += 0.1 }; return max(-1, min(1, n)) }

    // MARK: Groups, things, buildings
    @discardableResult public func found(_ kind: GroupKind, _ name: String, by id: BodyID? = nil, shape: ((inout Group) -> Void)? = nil) -> Ref { let n = ref(); var g = Group(id: n, kind: kind); g.name = name; g.founded = years; g.leader = id; g.founder = id.flatMap { souls[$0]?.name } ?? ""; if let p = id.flatMap(place) { g.middle = p }; shape?(&g); groups[n] = g; tell(Tiding(.founded, id, at: g.middle, word: "\(kind)", subject: .group(n))); return n }
    /// 0 leaves.
    public func join(_ id: BodyID, _ kind: GroupKind, _ g: Ref) { guard let was = souls[id]?[kind], was != g else { return }; if was != 0 { members[was]?.removeAll { $0 == id }; if groups[was]?.leader == id { groups[was]!.leader = nil }; tell(Tiding(.left, id, at: place(id), subject: .group(was))) }
        souls[id]!.groups[kind.rawValue] = g; if g != 0 { members[g, default: []].append(id); tell(Tiding(.joined, id, at: place(id), subject: .group(g))) }; renew(id); if kind == .kingdom || kind == .army { people.enlist(id, camp: UInt16(truncatingIfNeeded: souls[id]![.kingdom])) } }
    /// It is over; its name stays in the books.
    public func end(_ g: Ref) { guard groups[g] != nil, groups[g]!.ended == nil else { return }; let k = groups[g]!.kind; for id in members[g] ?? [] { join(id, k, 0) }; groups[g]!.ended = years; tell(Tiding(.ended, at: groups[g]!.middle, word: "\(k)", subject: .group(g))) }
    public func setTrait(_ g: Ref, _ trait: String, _ on: Bool) { guard groups[g] != nil else { return }; if on { if let k = groups[g]!.kind.traits { groups[g]!.traits.subtract(Lore.find(k, trait)?.against ?? []) }; groups[g]!.traits.insert(trait) } else { groups[g]!.traits.remove(trait) }; for id in members[g] ?? [] { renew(id) } }
    public func isAtWar(_ a: Ref, _ b: Ref) -> Bool { a != 0 && b != 0 && a != b && wars.contains(SIMD2(min(a, b), max(a, b))) }
    /// Pairs of kingdoms at war. The states part keeps it.
    public internal(set) var wars: Set<SIMD2<Ref>> = []
    public func setWar(_ a: Ref, _ b: Ref, _ on: Bool) { let k = SIMD2(min(a, b), max(a, b)); if on { wars.insert(k) } else { wars.remove(k) }; people.setWar(UInt16(truncatingIfNeeded: a), UInt16(truncatingIfNeeded: b), on) }
    public func give(_ item: Ref, to id: BodyID) { guard var i = items[item], souls[id] != nil else { return }; if case let .being(o) = i.holder { souls[o]?.items[i.slot] = nil; renew(o) }; if let old = souls[id]!.items[i.slot], let t = place(id).flatMap(land.index) { items[old]?.holder = .ground(t) }
        i.holder = .being(id); i.past.append(souls[id]!.name); if i.past.count > 12 { i.past.removeFirst() }; items[item] = i; souls[id]!.items[i.slot] = item; renew(id) }
    public func owner(at p: SIMD2<Float>) -> Ref { land.index(p).map { land.owner[$0] } ?? 0 }
    /// Harm to a house, nest or tower; at nothing it falls and is told as `ruined`.
    public func batter(_ s: Ref, _ share: Float, by id: BodyID? = nil) { guard var x = structures[s], x.health > 0 else { return }; x.health -= share; structures[s] = x; if x.health <= 0 { tell(Tiding(.ruined, id, at: x.middle, word: x.kind, subject: .structure(s))) } }

    // MARK: Running
    func begin() { for p in parts { p.begin(self) } }
    var halted: Set<String> = []
    func step(_ dt: Double) { time += dt; steps += 1; tidings = told; told = []; live(dt); for p in parts where halted.isEmpty || !halted.contains(type(of: p).name) { p.step(self) } }
    func wield(_ s: Stroke) -> String? { let k = String(s.power.prefix { $0 != "." }); guard let d = byName[k] else { return nil }; let b = beforehand(s); defer { afterwards(b, s) }; return d.wield(s, self) }
    func page(_ s: Subject) -> Page { let all = parts.flatMap { $0.describe(s, self) }; var p = Page(s, "", "", all)
        switch s { case let .being(id): if let x = souls[id] { p.title = x.name; p.subtitle = Lore.find(.species, x.species)?.name ?? x.species; p.portrait = Lore.species[x.species]?.kind; p.isFavourite = x.isFavourite; p.isTouched = x.isTouched; if let y = people.being(id) { p.place = SIMD2(y.place.x, y.place.y); p.portrait = y.kind; p.look = y.look } }
            case let .group(g): if let x = groups[g] { p.place = x.middle == .zero ? x.leader.flatMap { people.being($0) }.map { SIMD2($0.place.x, $0.place.y) } : x.middle; p.title = x.name; p.subtitle = x.motto; p.banner = x.banner; p.isFavourite = x.isFavourite; p.isTouched = x.isTouched }
            case let .item(i): if let x = items[i] { p.title = x.name; p.subtitle = x.material; p.isFavourite = x.isFavourite; p.isTouched = x.isTouched }
            case let .structure(b): if let x = structures[b] { p.place = x.middle; let e = Lore.find(.building, x.kind) ?? Lore.find(.landmark, x.kind); p.title = x.name.isEmpty ? e?.name ?? x.kind : x.name; p.subtitle = e?.line ?? ""; p.isFavourite = x.isFavourite }
            case let .cloud(c): p.place = clouds[c].map { SIMD2($0.at.x, $0.at.y) }; p.title = clouds[c].flatMap { Lore.find(.weather, $0.kind)?.name } ?? ""
            case let .tile(i): if i < land.tiles.count { p.place = land.middle(i); p.title = Lore.find(.biome, "\(land[i].biome)")?.name ?? "\(land[i].soil)"; p.subtitle = Lore.find(.cover, "\(land[i].cover)")?.name ?? "" }
            case .world: p.title = plan.name; p.subtitle = "Year \(Int(years))" }
        return p }

    // MARK: Undo
    /// What a stroke is about to change. Time that has passed since is not taken back.
    struct Before { var firstRef: Ref
        /// How much had been told already: births before it are not its own.
        var told = 0
        /// Groups, items, buildings and clouds that came with it.
        var made: Set<Ref> = []
        var tiles: [Int: Tile] = [:], souls: [BodyID: (Soul, SIMD3<Float>, BodyKind, UInt16)] = [:], groups: [Ref: Group] = [:], items: [Ref: Item] = [:], structures: [Ref: Structure] = [:], born: [BodyID] = [] }
    func beforehand(_ s: Stroke) -> Before { var b = Before(firstRef: nextRef, told: told.count); land.before = [:]
        for id in s.beings + (s.from.flatMap { if case let .being(i) = $0 { [i] } else { nil } } ?? []) { if let x = souls[id], let y = people.being(id) { b.souls[id] = (x, y.place, y.kind, y.look); for i in x.items.values { b.items[i] = items[i] } } }
        for x in [s.hit, s.from] { switch x { case let .group(g)?: b.groups[g] = groups[g]; case let .item(i)?: b.items[i] = items[i]; case let .structure(i)?: b.structures[i] = structures[i]; default: break } }
        return b }
    func afterwards(_ was: Before, _ s: Stroke) { var b = was; b.tiles = land.before ?? [:]; land.before = nil; b.born = told.dropFirst(b.told).filter { $0.event == .born }.compactMap(\.who); b.made = Set((b.firstRef..<nextRef).filter { groups[$0] != nil || items[$0] != nil || structures[$0] != nil || clouds[$0] != nil })
        guard !b.tiles.isEmpty || !b.souls.isEmpty || !b.born.isEmpty || !b.groups.isEmpty || !b.items.isEmpty || !b.structures.isEmpty || !b.made.isEmpty else { return }
        // A drag is one deed.
        if !s.isFirst, var l = undone.popLast() { l.tiles.merge(b.tiles) { a, _ in a }; l.souls.merge(b.souls) { a, _ in a }; l.groups.merge(b.groups) { a, _ in a }; l.items.merge(b.items) { a, _ in a }; l.structures.merge(b.structures) { a, _ in a }; l.born += b.born; l.made.formUnion(b.made); undone.append(l) } else { undone.append(b); if undone.count > 30 { undone.removeFirst() } } }
    func undo() -> String { guard let b = undone.popLast() else { return "There is nothing to take back." }
        for (i, t) in b.tiles.sorted(by: { $0.key < $1.key }) { land.edit(i) { $0 = t } }; for id in b.born { erase(id) }
        for n in b.made.sorted() { if let g = groups[n] { for id in members[n] ?? [] { join(id, g.kind, 0) }; groups[n] = nil; members[n] = nil }
            if let i = items.removeValue(forKey: n), case let .being(id) = i.holder { souls[id]?.items[i.slot] = nil; renew(id) }; structures[n] = nil; clouds[n] = nil }
        for (id, x) in b.souls.sorted(by: { $0.key < $1.key }) where people.being(id) != nil && souls[id] != nil { for k in GroupKind.allCases where souls[id]![k] != x.0[k] { join(id, k, x.0[k]) }; if people.being(id)!.kind != x.2 { people.turn(id, into: x.2, look: x.3) }; souls[id] = x.0; people.place(id, at: x.1); renew(id) }
        groups.merge(b.groups) { $1 }; items.merge(b.items) { $1 }; structures.merge(b.structures) { $1 }; for g in b.groups.keys { for id in members[g] ?? [] { renew(id) } }; return "Taken back." }

    // MARK: Keeping
    struct Saved: Codable { var format: Int, plan: WorldPlan, time: Double, nights: Int, dice: Dice, age: Age, ages: AgeClock, laws: [String: Bool], tiles, owner: Data, origin: SIMD2<Float>, width, depth: Int, history: [Happening], nextRef: Ref, beings: [Kept], groups: [Ref: Group], items: [Ref: Item], structures: [Ref: Structure], clouds: [Ref: Cloud], wars: [SIMD2<Ref>], counts: [String: Int], parts: [String: Data] }
    struct Kept: Codable { var id: BodyID, kind: UInt8, look: UInt16, at: SIMD3<Float>, health: Float, soul: Soul }
    /// Numbers of bodies change when a world is opened again: parts translate theirs by this in `load`.
    public internal(set) var reborn: [BodyID: BodyID] = [:]
    func saved() throws -> Data { let beings = souls.keys.sorted().compactMap { id in people.being(id).map { Kept(id: id, kind: $0.kind.rawValue, look: $0.look, at: $0.place, health: $0.health, soul: souls[id]!) } }
        return try PropertyListEncoder.binary.encode(Saved(format: Self.format, plan: plan, time: time, nights: nights, dice: dice, age: age, ages: ages, laws: laws, tiles: land.tiles.withUnsafeBytes { Data($0) }, owner: land.owner.withUnsafeBytes { Data($0) }, origin: land.origin, width: land.width, depth: land.depth, history: history, nextRef: nextRef, beings: beings, groups: groups, items: items, structures: structures, clouds: clouds, wars: wars.sorted { ($0.x, $0.y) < ($1.x, $1.y) }, counts: counts, parts: Dictionary(uniqueKeysWithValues: try parts.map { (type(of: $0).name, try $0.save(self)) }))) }
    static func read(_ d: Data) throws -> (Saved, Land) { let s = try PropertyListDecoder().decode(Saved.self, from: d); let n = s.width * s.depth
        guard s.format == format, s.tiles.count == n * MemoryLayout<Tile>.stride, s.owner.count == n * 4 else { throw CocoaError(.fileReadCorruptFile) }
        let tiles = [Tile](unsafeUninitializedCapacity: n) { b, c in s.tiles.copyBytes(to: UnsafeMutableRawBufferPointer(b)); c = n }
        var l = Land(origin: s.origin, width: s.width, depth: s.depth, tiles: tiles); l.owner = [Ref](unsafeUninitializedCapacity: n) { b, c in s.owner.copyBytes(to: UnsafeMutableRawBufferPointer(b)); c = n }; return (s, l) }
    /// Into a realm just made with the same land, see `Desk.open`.
    func open(_ s: Saved, _ l: Land) throws { for row in 0..<people.rows { if let b = people.being(row) { people.remove(b.id) } }; for id in Array(souls.keys) { forget(id) }
        (plan, time, nights, dice, age, ages, history, nextRef, counts) = (s.plan, s.time, s.nights, s.dice, s.age, s.ages, s.history, s.nextRef, s.counts); laws.merge(s.laws) { $1 }; (members, told, tidings, undone, reborn) = ([:], [], [], [], [:])
        land = l; for i in l.tiles.indices where l[i] != Tile() { land.redraw(i) }
        for b in s.beings { guard let kind = BodyKind(rawValue: b.kind), let id = people.spawn(kind, at: b.at, look: b.look) else { continue }; reborn[b.id] = id }
        func now(_ x: BodyID?) -> BodyID? { x.flatMap { reborn[$0] } }
        for b in s.beings { guard let id = reborn[b.id] else { continue }; var t = b.soul; (t.mother, t.father, t.lover, t.friend) = (now(t.mother), now(t.father), now(t.lover), now(t.friend)); t.feelings = Dictionary(uniqueKeysWithValues: t.feelings.compactMap { k, v in now(k).map { ($0, v) } }); for i in t.memories.indices { t.memories[i].other = now(t.memories[i].other) }
            enrol(id, t); for p in Part.allCases where t.lost & p.mark != 0 { people.sever(id, p, velocity: .zero) }; if b.health < 1 { people.hurt(id, 1 - b.health, push: .zero, cause: .hand) }; if b.health <= 0 { dead.insert(id) } }
        groups = s.groups.mapValues { var g = $0; (g.leader, g.heir) = (now(g.leader), now(g.heir)); if case let .being(x)? = g.target { g.target = now(x).map { .being($0) } }; return g }
        items = s.items.compactMapValues { var i = $0; if case let .being(x) = i.holder { guard let y = now(x) else { return nil }; i.holder = .being(y) }; return i }
        structures = s.structures.mapValues { var b = $0; b.residents = b.residents.compactMap(now); return b }; clouds = s.clouds; wars = []; for w in s.wars { setWar(w.x, w.y, true) }
        for (id, x) in souls where x[.kingdom] != 0 { people.enlist(id, camp: UInt16(truncatingIfNeeded: x[.kingdom])) }
        for p in parts { if let d = s.parts[type(of: p).name] { try p.load(d, self) } }; told = [] }
}
extension PropertyListEncoder { static var binary: PropertyListEncoder { let e = PropertyListEncoder(); e.outputFormat = .binary; return e } }
