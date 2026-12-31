import Foundation
import os
import simd
import VoxelEngine
import WorldSim

/// The whole of the god's world. On the simulation's queue only.
public final class Realm {
    /// A year of the realm in seconds.
    public static let year = 60.0
    public internal(set) var time = 0.0, steps: UInt64 = 0
    public var years: Double { time / Self.year }
    public var dice: Dice, land: Land, age = Age.morning
    public var souls: [BodyID: Soul] = [:]
    /// Written by the gifts part.
    public var stats: [BodyID: Stats] = [:]
    public internal(set) var laws: [String: Bool]
    /// Only valid during `begin`, `step`, `wield` and `describe`.
    public internal(set) unowned var people: any Populace
    public internal(set) var truth = Truth(), events: [SimEvent] = []
    /// What the others told in the step before, and what is told now.
    public internal(set) var tidings: [Tiding] = []; var told: [Tiding] = []
    public internal(set) var history: [Happening] = []
    public var news = CompanionNews()
    public let life: LifeDomain, terrain: LandDomain, peoples: PeoplesDomain, ruin: RuinDomain, gifts: GiftsDomain
    var parts: [any Domain] { [terrain, life, gifts, peoples, ruin] }
    static let kinds: [any Domain.Type] = [LandDomain.self, LifeDomain.self, PeoplesDomain.self, RuinDomain.self, GiftsDomain.self]
    public static let powers: [Power] = kinds.flatMap { $0.powers }, lawBook: [Law] = kinds.flatMap { $0.laws }
    private var nextInstance = CompanionNews.numbers.lowerBound, nextRef: Ref = 1

    public init(land: Land, people: any Populace, seed: UInt64) {
        (self.land, self.people) = (land, people); dice = Dice(seed: seed); laws = Dictionary(uniqueKeysWithValues: Self.lawBook.map { ($0.id, $0.isOnAtFirst) })
        (life, terrain, peoples, ruin, gifts) = (.init(), .init(), .init(), .init(), .init()) }
    public func isLaw(_ id: String) -> Bool { laws[id] ?? false }
    public func setLaw(_ id: String, _ on: Bool) { guard laws[id] != nil, laws[id] != on else { return }; laws[id] = on; tell(.ruled(law: id)) }
    public func tell(_ t: Tiding) { told.append(t) }
    public func record(_ text: String, _ colour: UInt32 = 0xF4F1E6, at p: SIMD2<Float>? = nil) { history.append(.init(year: years, text: text, colour: colour, place: p)); if history.count > 2000 { history.removeFirst(500) } }
    /// Numbers for new instances, and for new villages, clans and everything else a `Ref` names.
    public func instance() -> InstanceID { defer { nextInstance += 1 }; return nextInstance }
    public func ref() -> Ref { defer { nextRef += 1 }; return nextRef }
    /// Brings a new being to life with its soul; the usual way to make anybody. Nil where nobody can stand or the world is full.
    @discardableResult public func create(_ species: String, at p: SIMD2<Float>, shape: ((inout Soul) -> Void)? = nil) -> BodyID? {
        guard let s = LifeDomain.species[species], let at = people.footing(near: p), let id = people.spawn(s.kind, at: at, look: UInt16(truncatingIfNeeded: dice.next())) else { return nil }
        var soul = Soul(species: species); soul.born = years; soul.traits = Set(s.traits); shape?(&soul); souls[id] = soul; tell(.born(id)); return id }
    public func has(_ id: BodyID, _ trait: TraitID) -> Bool { souls[id]?.traits.contains(trait) ?? false }
    public func has(status: StatusID, _ id: BodyID) -> Bool { souls[id]?.statuses[status].map { $0 > time } ?? false }
    public func afflict(_ id: BodyID, _ status: StatusID, for seconds: Double) { souls[id]?.statuses[status] = time + seconds; tell(.changed(id)) }

    func begin() { for p in parts { p.begin(self) } }
    func step(_ dt: Double) { time += dt; steps += 1; tidings = told; told = []; for p in parts { p.step(self) } }
    func wield(_ s: Stroke) -> String? { let k = s.power.prefix { $0 != "." }; return parts.first { type(of: $0).name == k }?.wield(s, self) }
    func page(_ s: Subject) -> Page { let all = parts.flatMap { $0.describe(s, self) }
        var title = "", subtitle = ""; if case let .being(id) = s, let soul = souls[id] { title = soul.name; subtitle = LifeDomain.species[soul.species]?.name ?? soul.species } else if let first = all.first { title = first.title }
        return Page(s, title, subtitle, all) }

    struct Saved: Codable { var time: Double, dice: Dice, age: Age, laws: [String: Bool], tiles: [Tile], width, depth: Int, history: [Happening], nextRef: Ref, beings: [Kept], parts: [String: Data] }
    struct Kept: Codable { var id: BodyID, kind: UInt8, look: UInt16, at: SIMD3<Float>, health: Float, soul: Soul }
    /// Called with everybody's bodies there. Numbers of bodies change when a world is opened again: parts translate theirs by `reborn`.
    public internal(set) var reborn: [BodyID: BodyID] = [:]
    func saved() throws -> Data { let beings = souls.keys.sorted().compactMap { id in people.being(id).map { Kept(id: id, kind: $0.kind.rawValue, look: $0.look, at: $0.place, health: $0.health, soul: souls[id]!) } }
        return try PropertyListEncoder.binary.encode(Saved(time: time, dice: dice, age: age, laws: laws, tiles: land.tiles, width: land.width, depth: land.depth, history: history, nextRef: nextRef, beings: beings, parts: Dictionary(uniqueKeysWithValues: try parts.map { (type(of: $0).name, try $0.save(self)) }))) }
    func open(_ d: Data) throws { let s = try PropertyListDecoder().decode(Saved.self, from: d); guard s.width == land.width, s.depth == land.depth else { throw CocoaError(.fileReadCorruptFile) }
        for row in 0..<people.rows { if let b = people.being(row) { people.remove(b.id) } }
        (time, dice, age, history, nextRef, souls, stats, reborn) = (s.time, s.dice, s.age, s.history, s.nextRef, [:], [:], [:]); laws.merge(s.laws) { $1 }
        for (i, t) in s.tiles.enumerated() { land.edit(i) { $0 = t } }
        for b in s.beings { guard let kind = BodyKind(rawValue: b.kind), let id = people.spawn(kind, at: b.at, look: b.look) else { continue }; reborn[b.id] = id; souls[id] = b.soul }
        for (id, soul) in souls { var t = soul; (t.mother, t.father, t.lover) = (soul.mother.flatMap { reborn[$0] }, soul.father.flatMap { reborn[$0] }, soul.lover.flatMap { reborn[$0] }); souls[id] = t; if let b = s.beings.first(where: { reborn[$0.id] == id }), b.health < 1 { people.hurt(id, 1 - b.health, push: .zero, cause: .crush) } }
        for p in parts { if let d = s.parts[type(of: p).name] { try p.load(d, self) } } }
}
extension PropertyListEncoder { static var binary: PropertyListEncoder { let e = PropertyListEncoder(); e.outputFormat = .binary; return e } }

/// What the app sends in and reads out. Any thread. This is all the app knows of the god's world.
public final class Desk: Companion, @unchecked Sendable { // `realm` belongs to the simulation's queue, the rest is behind the lock
    /// What the windows show. Renewed four times a second.
    public struct View: Sendable { public var year = 0.0, age = Age.morning, laws: [String: Bool] = [:], history: [Happening] = [], said: String?, page: Page?, list: [Page.Line] = [], marks: [Mark] = []
        /// Colour per tile of the chosen layer, with the map's place, or empty. `statistics`: a sample every ten seconds.
        public var zones: [UInt32] = [], origin = SIMD2<Float>.zero, width = 0
        public var counts: [String: Int] = [:], statistics: [String: [Int]] = [:], failure: String? }
    struct Mail { var strokes: [Stroke] = [], laws: [(String, Bool)] = [], age: Age?, open: Data?, wantsSave = false, saved: Data?, haste = 1.0, look: Subject?, layer = Layer.none, view = View() }
    private let mail = OSAllocatedUnfairLock(uncheckedState: Mail()); private var realm: Realm?, owed = 0.0; private let map: Land, seed: UInt64
    public init(map: Land, seed: UInt64) { (self.map, self.seed) = (map, seed) }
    public var haste: Double { mail.withLockUnchecked { $0.haste } }
    public func setHaste(_ x: Double) { mail.withLockUnchecked { $0.haste = min(10, max(0, x)) } }
    public func wield(_ s: Stroke) { mail.withLockUnchecked { $0.strokes.append(s) } }
    public func setLaw(_ id: String, _ on: Bool) { mail.withLockUnchecked { $0.laws.append((id, on)) } }
    public func setAge(_ a: Age) { mail.withLockUnchecked { $0.age = a } }
    public func look(at s: Subject?) { mail.withLockUnchecked { $0.look = s; if s == nil { $0.view.page = nil } } }
    public func show(_ l: Layer) { mail.withLockUnchecked { $0.layer = l } }
    public var view: View { mail.withLockUnchecked { $0.view } }
    /// Ask, then poll `takeSaved` until it is there.
    public func requestSave() { mail.withLockUnchecked { $0.wantsSave = true } }
    public func takeSaved() -> Data? { mail.withLockUnchecked { m in defer { m.saved = nil }; return m.saved } }
    public func open(_ d: Data) { mail.withLockUnchecked { $0.open = d } }

    public func step(_ people: any Populace, truth: Truth, events: [SimEvent], dt: Double) -> CompanionNews {
        let m = mail.withLockUnchecked { m in defer { (m.strokes, m.laws, m.age, m.open, m.wantsSave) = ([], [], nil, nil, false) }; return m }
        let r = realm ?? Realm(land: map, people: people, seed: seed); r.people = people; r.truth = truth; r.events = events; r.news = CompanionNews()
        if realm == nil { realm = r; r.begin() }
        var said: String?, failure: String?, saved: Data?
        do { if let d = m.open { try r.open(d) } } catch { failure = "This world could not be opened: \(error.localizedDescription)" }
        for (id, on) in m.laws { r.setLaw(id, on) }; if let a = m.age, a != r.age { r.age = a; r.tell(.aged(a)); r.record("\(a.title) begins.", 0xF3CF55) }
        for s in m.strokes { said = r.wield(s) ?? said }
        if dt > 0 { r.step(dt) }
        do { if m.wantsSave { saved = try r.saved() } } catch { failure = "This world could not be saved: \(error.localizedDescription)" }
        if r.steps % 8 == 0 || dt == 0 { let all = r.parts.map { $0.plumes(r) }; r.news.plumes = all.flatMap(\.plumes); r.news.lights = all.flatMap(\.lights)
            let page = m.look.map(r.page), list = r.parts.flatMap { $0.list(m.layer, r) }, zones = r.parts.lazy.compactMap { $0.zones(m.layer, r) }.first ?? [], marks = r.parts.flatMap { $0.marks(r) }
            var counts: [String: Int] = ["souls": r.souls.count]; for s in r.souls.values { counts[s.species, default: 0] += 1 }
            mail.withLockUnchecked { b in b.view.year = r.years; b.view.age = r.age; b.view.laws = r.laws; b.view.history = Array(r.history.suffix(200)); if b.look == m.look { b.view.page = page }; b.view.list = list; b.view.zones = zones; b.view.marks = marks
                b.view.origin = r.land.origin; b.view.width = r.land.width; b.view.counts = counts; if r.steps % 296 == 0 { for (k, n) in counts { b.view.statistics[k, default: []].append(n) } } } }
        if said != nil || failure != nil || saved != nil { mail.withLockUnchecked { b in b.view.said = said ?? b.view.said; b.view.failure = failure ?? b.view.failure; b.saved = saved ?? b.saved } }
        return r.news }
}
