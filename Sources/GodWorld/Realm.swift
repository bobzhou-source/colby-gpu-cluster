import Foundation
import os
import simd
import VoxelEngine
import WorldSim

/// The whole of the god's world, on the simulation's queue only. Change traits, statuses, items and groups of a being through the functions here:
/// they renew its numbers and tell the others.
public final class Realm {
    /// Keep the calendar of saved worlds: 30 ticks per unit, five units per month.
    /// Births, work, weather, needs and status deadlines all use this clock.
    public static let year = 60.0, month = year / 12, day = year, format = 1
    static let framesPerTick: UInt64 = 2
    public static let secondsPerYear = seconds(year)
    static func seconds(_ units: Double) -> Double { units * Double(framesPerTick) }
    static func duration(_ seconds: Double) -> Double { seconds / Double(framesPerTick) }
    private var subframe: UInt64 = 0
    var frames: UInt64 { steps * Self.framesPerTick + subframe }
    var seconds: Double { Self.seconds(time) + Double(subframe) / 30 }
    private var sunrise = 8.0
    public internal(set) var time = 0.0, steps: UInt64 = 0
    public var years: Double { time / Self.year }
    /// 0...24; it begins in the morning.
    public var hour: Double { (time / Self.day * 24 + sunrise).truncatingRemainder(dividingBy: 24) }
    /// Where the sun is, independent of the calendar clock during a held sky.
    public var skyHour: Double { switch age { case .blackout: 0; case .longNoon: 12; default: hour } }
    public var isNight: Bool { !(6..<20).contains(skyHour) }
    /// Every fourth night, and every night under twin moons.
    public var isFullMoon: Bool { isNight && (age == .twinMoons || nights % 4 == 3) }
    public internal(set) var nights = 0, isBloodMoon = false
    public var plan: WorldPlan, dice: Dice, land: Land
    var placeArt: (any PlaceArt)?
    public internal(set) var age = Age.morning; public var ages = AgeClock()
    public var souls: [BodyID: Soul] = [:], groups: [Ref: Group] = [:], structures: [Ref: Structure] = [:], clouds: [Ref: Cloud] = [:]
    public var items: [Ref: Item] = [:] { didSet { itemsChanged = true } }
    var itemsChanged = false
    /// Who belongs to a group, in the order they came. Changed by `join` and by death.
    public internal(set) var members: [Ref: [BodyID]] = [:]
    public internal(set) var laws: [String: Bool] { didSet { refreshUrges() } }
    var eligible: [Choice] = [], expiring: [StatusID] = []
    var lawRevision: UInt64 = 0
    var common: [UInt64] = [], candidates: [UInt64] = [], multipliers: [Float] = []
    var pursuing: [UrgeID: any Domain] = [:]
    private func refreshUrges() {
        pursuing.removeAll(keepingCapacity: true); lawRevision &+= 1
        for p in parts { let kind = type(of: p)
            if laws["hand.run." + kind.name] == false { continue }
            for u in kind.urges { pursuing[u.id] = p }
        }
        indexWishes()
    }
    /// Only valid during `begin`, `step`, `wield` and `describe`.
    public internal(set) var people: any Populace
    var landings: [Impact] = [], hulls: [InstanceID: Ref] = [:]
    public internal(set) var truth = Truth(), events: [SimEvent] = []
    /// What was told in the step before, and what is told now.
    public internal(set) var tidings: [Tiding] = []; var told: [Tiding] = []
    public internal(set) var history: [Happening] = []
    /// Whom the god steers, and how, see `Desk.drive`.
    public var driven: [BodyID] = []; public internal(set) var drive = Drive()
    /// Those who hang from the god's hand or sit in his basket: they neither think nor hunger. And what his window shows, and his loop.
    public var held: Set<BodyID> = []; public internal(set) var watched: Subject?, loop: [BodyID] = []
    public var news = CompanionNews()
    var giantArt: (any GiantArt)?, large: Set<BodyID> = []
    let changes = Changes()
    /// Outfits whose figures were made already, see `Figures.dress`.
    var worn: Set<UInt32> = []
    /// How often each entry's rules came true: links that exist only on paper stay at nothing.
    public internal(set) var tally: [String: Int] = [:]
    /// Lasting counts of the world, such as "killed by.wolf".
    public var counts: [String: Int] = [:]

    /// What one part asks another without waiting for it to be written: set in `begin` and `load`. A name in the tongue of whoever founds something; a meal of a good, with all it does; whether somebody can think, and so settle and work.
    public var namer: ((GroupKind, BodyID?) -> String)?, feeder: ((BodyID, Good) -> Void)?, thinker: ((BodyID) -> Bool)?
    public func christen(_ k: GroupKind, by id: BodyID?) -> String { if let n = namer?(k, id), !n.isEmpty { return n }; let a = ["Lamp", "Copper", "Moss", "Kettle", "Fan", "Bell", "Clover", "Button", "Pepper", "Thimble", "Amber", "Willow"], b = ["wick", "ford", "bury", "gate", "haven", "stead", "row", "bridge", "end", "side"]; return dice.pick(a)! + dice.pick(b)! }

    let parts: [any Domain]
    static let kinds: [any Domain.Type] = [LandDomain.self, SkyDomain.self, BodyDomain.self, LifeDomain.self, HorrorDomain.self, GoreDomain.self, TownsDomain.self, StatesDomain.self, RuinDomain.self, GiftsDomain.self, HandDomain.self, TalesDomain.self]
    public static let powers: [Power] = kinds.flatMap { $0.powers }, lawBook: [Law] = kinds.flatMap { $0.laws }
    /// What the parts offer to windows that stand before or beside the world.
    public static func setUp(_ power: String, _ now: Value?) -> Page? { kinds.lazy.compactMap { $0.setUp(power, now) }.first }
    public static var knobs: [(key: String, name: String)] { kinds.flatMap { $0.knobs } }
    public static var switches: [(key: String, name: String)] { kinds.flatMap { $0.switches } }
    public static func sketch(_ plan: WorldPlan, side: Int) -> [UInt32] { kinds.lazy.map { $0.sketch(plan, side: side) }.first { !$0.isEmpty } ?? [] }
    private let byName: [String: any Domain]
    private var nextInstance = CompanionNews.numbers.lowerBound; var nextRef: Ref = 1
    var nextWitness: [BodyID: Double] = [:]
    /// Whom your deeds hurt last, so that a death soon after is yours too.
    private var yourBlows: [BodyID: (deed: Int, time: Double)] = [:]
    var builds: [BodyID: Build] = [:], dead: Set<BodyID> = [], lastBlow: [BodyID: (by: BodyID?, cause: Wound)] = [:], rota: [[BodyID]] = .init(repeating: [], count: 30), wasNight = false, wasFull = false
    var undone: [Before] = [], before: Before?, renamed: [BodyID: BodyID] = [:], isDragged = false
    private var future: [Replay] = [], replaying = false
    var undoName: String? { undone.last.map { $0.replay.title(count: $0.born.count) } }
    var redoName: String? { future.last?.name }

    public init(land: Land, people: any Populace, plan: WorldPlan) {
        (self.land, self.people, self.plan) = (land, people, plan); dice = Dice(seed: plan.seed); laws = Dictionary(uniqueKeysWithValues: Self.lawBook.map { ($0.id, $0.isOnAtFirst) })
        parts = Self.kinds.map { $0.init() }; byName = Dictionary(uniqueKeysWithValues: parts.map { (type(of: $0).name, $0) }); refreshUrges(); (people as? CrowdWorld)?.seeShots(self) }
    /// Another part, when an event will not do: `r.part(LandDomain.self)`.
    public func part<D: Domain>(_ d: D.Type) -> D { byName[d.name] as! D }

    // MARK: Telling
    public func isLaw(_ id: String) -> Bool { laws[id] ?? false }
    public func setLaw(_ id: String, _ on: Bool) { guard laws[id] != nil, laws[id] != on else { return }; heed(.world); laws[id] = on; tell(Tiding(.ruled, word: id)) }
    public func setAge(_ a: Age) { guard a != age else { return }; heed(.world); age = a; ages.left = part(SkyDomain.self).duration(a); builds.removeAll(keepingCapacity: true); tell(Tiding(.aged, word: a.rawValue)); record("A new age began: \(a.title).", 0xF3CF55, in: .disasters) }
    var audit: Audit?, trial: Trial?
    /// The number of the deed of yours that is being done or still at work, nil when the world acts by itself.
    /// A meteor that falls later keeps the number it was called with and lands inside `inYourName`.
    public var deed: Int? { before?.deed ?? continued }
    private var continued: Int?
    /// Runs something that goes on after your stroke as part of it: what is told, harmed and remembered is yours. Nil: as if the world did it.
    public func inYourName<T>(_ deed: Int?, _ f: () -> T) -> T { let was = continued; continued = deed; defer { continued = was }; return f() }
    public func tell(_ t: Tiding) { var t = t; if t.deed == nil { t.deed = deed }; told.append(t); audit?.hear(t, self); if changes.enabled { changes.hear(t, self) } }
    /// Writes something down: in the story of the world, or only with whoever it concerns, see `Happening.Reach`. `also`: a second group that keeps it.
    public func record(_ text: String, _ colour: UInt32 = 0xF4F1E6, at p: SIMD2<Float>? = nil, in section: Happening.Section = .places, of subject: Subject? = nil, as reach: Happening.Reach = .world, also other: Ref = 0) {
        var section = section, isAside = false
        switch reach {
        case .world: break
        case .own: isAside = true
        case let .first(kind):
            let key = "told." + kind; isAside = counts[key] != nil
            if !isAside { counts[key] = 1; onUndo { $0.counts[key] = nil } }
        }
        if isAside, case let .being(id)? = subject, souls[id]?.isFavourite == true { isAside = false; section = .favourites }
        if isAside, case let .group(g)? = subject, groups[g]?.isFavourite == true { isAside = false }
        var h = Happening(year: years, text: text.first?.isLowercase == true ? text.capitalizedFirst : text, colour: colour, place: p, section: section, subject: subject)
        if isAside { h.isAside = true }
        if case let .being(id)? = subject {
            if let b = people.being(id) {
                h.portrait = b.kind.rawValue
                if b.look != 0 { h.look = b.look }
            } else if let s = souls[id] { h.portrait = Lore.species[s.species]?.kind.rawValue }
            if let b = builds[id] {
                if b.coat != 0 { h.coat = b.coat }
                if b.metal != 0 { h.metal = b.metal }
            }
        } else if case let .group(id)? = subject { h.banner = groups[id]?.banner }
        h.deed = deed
        if before != nil {
            let (year, text, deed) = (h.year, h.text, h.deed)
            onUndo { r in if let i = r.history.lastIndex(where: { $0.year == year && $0.text == text && $0.deed == deed && $0.subject == subject }) { r.history.remove(at: i) } }
            if let subject, case .group = subject { heed(subject) }
            if other != 0 { heed(.group(other)) }
        }
        history.append(h)
        // An alarm is called out even when nobody will talk of it next year.
        if section == .disasters || section == .favourites || (section == .god && colour == 0xF3CF55 && subject == nil && p == nil) {
            part(TalesDomain.self).announce(h)
        }
        var keepers: [Ref] = other == 0 ? [] : [other]
        if case let .group(g)? = subject, g != other { keepers.append(g) }
        for g in keepers { groups[g]?.milestones.append(h); if (groups[g]?.milestones.count ?? 0) > 400 { groups[g]?.milestones.removeFirst(100) } }
        guard history.count > 3000 else { return }
        // What only concerned somebody long ago makes way before the story of the world does.
        var spare = 500
        history.removeAll { old in guard spare > 0, !old.isNews else { return false }; spare -= 1; return true }
        if spare > 0 { history.removeFirst(spare) }
    }
    /// Numbers for new instances, and for new groups, items and everything else a `Ref` names.
    public func instance() -> InstanceID { defer { nextInstance += 1 }; return nextInstance }
    public func ref() -> Ref { defer { nextRef += 1 }; before?.made.append(nextRef); return nextRef }

    // MARK: Beings
    // Automatic arrivals share one live headcount, including eggs. Deliberate placements are not births.
    private var simulating = false
    /// You are setting somebody down: it arrives, and no mother had it.
    var placing = false
    func hasRoom(for species: Species) -> Bool { guard simulating else { return true }; let life = part(LifeDomain.self); return life.census[species.id, default: 0] + life.away[species.id, default: 0] < species.limit }
    /// Brings a new being to life with its soul; the usual way to make anybody. Nil where nobody can stand or the world is full.
    @discardableResult public func create(_ species: String, at p: SIMD2<Float>, shape: ((inout Soul) -> Void)? = nil) -> BodyID? {
        create(species, at: p, arrival: nil, shape: shape)
    }
    func create(_ species: String, at p: SIMD2<Float>, arrival: SpawnPlan?, shape: ((inout Soul) -> Void)?) -> BodyID? {
        guard let s = Lore.species[species], hasRoom(for: s) else { return nil }
        let id: BodyID
        if let a = arrival, let world = people as? CrowdWorld {
            guard a.failure == nil, let born = world.arrive(s.kind, at: a.place, look: a.look, yaw: a.yaw) else { return nil }
            id = born
        } else {
            // The real crowd chooses a footing for this kind, not always a dry bank.
            let ground = land.index(p).map { SIMD3(p, Float(land[$0].rise) * 0.25) }
            let start = people is CrowdWorld ? ground : people.footing(near: p) ?? (s.habitat == .land ? nil : ground)
            guard let at = start, let born = people.spawn(s.kind, at: at, look: arrival?.look ?? Figures.look(UInt16(truncatingIfNeeded: dice.next()), s.kind)) else { return nil }
            id = born
        }
        var soul = Soul(species: species); soul.born = years; soul.traits = Set(s.traits)
        soul.sex = arrival?.sex ?? (s.birth == .live || s.birth == .eggs ? (dice.roll() < 0.5 ? .female : .male) : .none)
        shape?(&soul); enrol(id, soul); tell(Tiding(.born, id, by: soul.mother, at: p, word: placing || (before != nil && soul.mother == nil) ? "placed" : "")); return id }
    func enrol(_ id: BodyID, _ soul: Soul) { before?.born.append(id); souls[id] = soul; part(LifeDomain.self).census[soul.species, default: 0] += 1
        if GiantPose.usesRig(soul.species) { large.insert(id) }
        // A founder’s constitution belongs to it, not the row assigned on reload or undo.
        if soul.immunityGene == nil { let gene = immunityGene(id); souls[id]!.immunityGene = gene }
        rota[Int(id.index) % 30].append(id); builds[id] = nil; for k in GroupKind.allCases where soul[k] != 0 { members[soul[k], default: []].append(id) } }
    /// Its body is gone: so is the soul. Groups remain, even without anybody.
    func forget(_ id: BodyID) { guard let s = souls.removeValue(forKey: id) else { return }; lostBodies = true
        large.remove(id)
        if !dead.contains(id) {
            part(LifeDomain.self).census[s.species, default: 0] -= 1
            lastResident(s[.village], "its last resident disappeared")
        }
        for k in GroupKind.allCases where s[k] != 0 { members[s[k]]?.removeAll { $0 == id } }
        for i in s.items.values { guard case .being(id)? = items[i]?.holder else { continue }; if items[i]?.isLasting == true, let t = s.lastTile { if items[i] != nil { items[i]!.holder = .ground(t) } } else { items[i] = nil } }
        rota[Int(id.index) % 30].removeAll { $0 == id }; builds[id] = nil; dead.remove(id); lastBlow[id] = nil; nextWitness[id] = nil; yourBlows[id] = nil; held.remove(id); driven.removeAll { $0 == id } }
    // A founder can lead several groups without belonging to them. Sweep once per
    // batch, not once per casualty, after undo has had a chance to remap bodies.
    private var lostBodies = false
    private func clearVacancies() {
        guard lostBodies else { return }; lostBodies = false
        var cancelled: [Ref] = []
        for (n, g) in groups {
            if let id = g.leader, souls[id] == nil { heed(.group(n)); groups[n]?.leader = nil }
            if let id = g.heir, souls[id] == nil { heed(.group(n)); groups[n]?.heir = nil }
            if case let .being(id)? = g.target, souls[id] == nil {
                heed(.group(n)); groups[n]?.target = nil
                if g.kind == .plot && g.ended == nil { cancelled.append(n) }
            }
        }
        for n in cancelled.sorted() { part(StatesDomain.self).drop(n, "The target is gone", self) }
        for (n, s) in structures where s.residents.contains(where: { souls[$0] == nil }) {
            heed(.structure(n)); structures[n]?.residents.removeAll { souls[$0] == nil }
        }
    }
    /// Takes somebody out of the world at once, without a death.
    public func erase(_ id: BodyID) { heed(.being(id)); people.remove(id); forget(id) }
    public func place(_ id: BodyID) -> SIMD2<Float>? { people.being(id).map { SIMD2($0.place.x, $0.place.y) } }
    public func isAlive(_ id: BodyID) -> Bool { souls[id] != nil && !dead.contains(id) }
    public func has(_ id: BodyID, _ trait: TraitID) -> Bool { souls[id]?.traits.contains(trait) ?? false }
    public func has(status: StatusID, _ id: BodyID) -> Bool { souls[id]?.statuses[status].map { $0 > time } ?? false }
    public func has(_ id: BodyID, tag: Tag) -> Bool {
        if let b = builds[id] { return b.tags.contains(tag) }
        // Tags only accumulate. Looking for nearby people should not force a complete
        // equipment and stats rebuild just because somebody started laughing.
        if let species = souls[id]?.species, Lore.byKind[.species]?[species]?.tags.contains(tag) == true { return true }
        return build(id)?.tags.contains(tag) ?? false
    }
    public func stats(_ id: BodyID) -> Stats { build(id)?.stats ?? .plain }
    /// The way to hurt somebody: remembers who did it, so that death can be told. `amount`: health as in `Stats`; armour counts, except against sickness, hunger, age and the god's hand.
    public func harm(_ id: BodyID, _ amount: Float, _ cause: Wound, by other: BodyID? = nil, push: SIMD3<Float> = .zero) { harm(id, amount, cause, by: other, push: push, isReaction: false) }
    func harm(_ id: BodyID, _ amount: Float, _ cause: Wound, by other: BodyID?, push: SIMD3<Float> = .zero, isReaction: Bool) { guard isAlive(id), !has(status: "shielded", id), let b = build(id) else { return }; heed(.being(id))
        // Somebody else's spark is a meal to whoever lives on current. Water still puts it out.
        if cause == .shock, let other, other != id, souls[id]!.traits.contains("currentfed") { souls[id]![.current] += amount / max(1, b.stats[.health]); return }
        let amount = other.map { part(GiftsDomain.self).met(id, amount, cause, by: $0, self) } ?? amount; guard amount > 0 else { return }
        let bare: Set<Wound> = [.sickness, .hunger, .age, .drowning, .hand, .curse], share = amount * (bare.contains(cause) ? 1 : 1 / (1 + max(0, b.stats[.armour]) / 50)) / max(1, b.stats[.health])
        lastBlow[id] = (other, cause); if let deed { yourBlows[id] = (deed, time) }; people.hurt(id, share, push: push, cause: cause); var hit = Tiding(.hurt, id, by: other, at: place(id), amount: share, cause: cause); hit.isReaction = isReaction; tell(hit); if let x = people.being(id), x.isDead || x.health <= 0 { died(id) } }
    public func mend(_ id: BodyID, _ amount: Float, by other: BodyID? = nil) { guard amount > 0, let b = build(id) else { return }; heed(.being(id)); let share = amount / max(1, b.stats[.health]); people.heal(id, share); let revived = dead.remove(id) != nil; if revived { part(LifeDomain.self).census[souls[id]!.species, default: 0] += 1 }; if revived || other != nil { tell(Tiding(.healed, id, by: other, at: place(id), amount: share)) } }
    func died(_ id: BodyID) { guard let s = souls[id], dead.insert(id).inserted else { return }; part(LifeDomain.self).census[s.species, default: 0] -= 1; let blow = lastBlow[id], p = place(id)
        lastResident(s[.village], finalLoss(id, blow?.by, blow?.cause))
        var end = Tiding(.died, id, by: blow?.by, at: p, cause: blow?.cause)
        if blow?.by == nil, blow?.cause != .age, let y = yourBlows[id], time - y.time < 10 { end.deed = y.deed }
        tell(end); counts["died", default: 0] += 1; counts["died.\(blow.map { "\($0.cause)" } ?? "age")", default: 0] += 1
        if let k = blow?.by, souls[k] != nil { souls[k]!.kills += 1; tell(Tiding(.killed, id, by: k, at: p, cause: blow?.cause)) }
        // What was carried through life has its say at the end.
        for t in s.traits.sorted() { if let e = Lore.find(.trait, t), !e.ending.isEmpty { note(e.key); for x in e.ending { act(x, Moment(me: id, other: blow?.by, at: p, key: e.key)) } } } }

    public func gain(_ id: BodyID, _ trait: TraitID) { guard souls[id] != nil, !souls[id]!.traits.contains(trait) else { return }; heed(.being(id)); for o in Lore.find(.trait, trait)?.against ?? [] { souls[id]!.traits.remove(o) }; souls[id]!.traits.insert(trait); renew(id)
        if trait == "loyal" { changes.show(.oath, id, self) }
        if trait == "vampirism", souls[id]?.species != "vampire" { changes.show(.vampire, id, self) } }
    public func lose(_ id: BodyID, _ trait: TraitID) { heed(.being(id)); if souls[id]?.traits.remove(trait) != nil { renew(id) } }
    /// Again: as long as the longer of the two. `for` 0 or less: until it is cured.
    public func afflict(_ id: BodyID, _ status: StatusID, for seconds: Double) { guard isAlive(id) else { return }; var duration = seconds
        if let i = Illnesses.byStatus[status] {
            if has(id, "immune") || has(id, i.immunity) || souls[id]?.statuses[status] != nil { return }
            if seconds > 0 { duration = illnessDuration(id, status, seconds) }
        }
        heed(.being(id))
        let until = seconds <= 0 ? Double.greatestFiniteMagnitude : time + duration
        func apply(_ s: inout Soul, against: [String]) -> (new: Bool, cancelled: Bool) {
            let old = s.statuses[status]
            var changed = false
            for other in against where s.statuses[other] != nil { s.statuses[other] = nil; changed = true }
            if old == nil || old! < until { s.statuses[status] = until }
            return (old == nil, changed)
        }
        let against = Lore.byKind[.status]?[status]?.against ?? []
        let change = apply(&souls[id]!, against: against)
        if change.new { changes.onset(status, id, self) }
        if change.cancelled { renew(id) } else if change.new { changeStatus(id, status, adding: true) }
    }
    /// Ends it early, without its ending.
    public func cure(_ id: BodyID, _ status: StatusID) { guard souls[id]?.statuses[status] != nil else { return }; heed(.being(id)); souls[id]?.statuses[status] = nil; changeStatus(id, status, adding: false)
        // Whoever was healed of it is as safe from it as whoever sat it out.
        if let i = Illnesses.byStatus[status] { gain(id, i.immunity) } }
    /// Becomes another kind and stays itself: name, traits, family and all.
    public func turn(_ id: BodyID, into species: String, forSeconds s: Double = 0, by other: BodyID? = nil) { guard let k = Lore.species[species], let was = souls[id]?.species, was != species, let b = people.being(id) else { return }; heed(.being(id))
        if GiantPose.usesRig(species) { large.insert(id) } else { large.remove(id) }
        if !dead.contains(id) { let life = part(LifeDomain.self); life.census[was, default: 0] -= 1; life.census[species, default: 0] += 1 }
        changes.turn(b, into: k.kind, species, self)
        if souls[id]!.was == nil { souls[id]!.was = was; souls[id]!.wasLook = b.look }
        let back = souls[id]!.was == species
        people.turn(id, into: k.kind, look: back ? souls[id]!.wasLook ?? b.look : b.look)
        souls[id]!.turnsBack = s > 0 ? time + s : nil
        // Whoever comes back finds its place free. The next headcount is too late for that, so it counts at once.
        if s > 0, !dead.contains(id), let own = souls[id]!.was { part(LifeDomain.self).away[own, default: 0] += 1 }
        if back { souls[id]!.was = nil; souls[id]!.wasLook = nil }
        for t in Lore.species[was]?.traits ?? [] where !k.traits.contains(t) { souls[id]!.traits.remove(t) }; souls[id]!.traits.formUnion(k.traits); souls[id]!.species = species; renew(id); _ = build(id); tell(Tiding(.turned, id, by: other, at: place(id), word: was)) }
    public func remember(_ id: BodyID, _ m: Memory) { guard souls[id] != nil else { return }; heed(.being(id)); souls[id]!.memories.append(m); if souls[id]!.memories.count > 12, let i = souls[id]!.memories.indices.min(by: { souls[id]!.memories[$0].weight < souls[id]!.memories[$1].weight }) { souls[id]!.memories.remove(at: i) } }
    /// A lasting memory in its own words.
    public func remember(_ id: BodyID, _ what: String, about: BodyID?, at p: SIMD2<Float>?, weight: Double) {
        var m = Memory(event: .discovered, other: about, name: about.flatMap { souls[$0]?.name } ?? "", year: years, weight: Float(weight)); m.what = what; m.at = p
        keep(id, m)
    }
    /// The same again is one memory, fresher.
    func keep(_ id: BodyID, _ m: Memory) {
        if let i = souls[id]?.memories.firstIndex(where: { $0.what == m.what && $0.other == m.other && $0.isYours == m.isYours }) { heed(.being(id)); souls[id]!.memories.remove(at: i) }
        remember(id, m)
    }
    /// It saw or felt something of yours: `amount` -1 terror ... +1 devotion, `word` how it would put it, such as "A hand from the sky healed Ann".
    /// Everybody takes it differently; whoever is already sure is moved less. Writes one memory and moves belief.
    /// False if it is nobody's business, or the same thing happened to it a moment ago: rain from a brush is one rain.
    @discardableResult public func witness(_ id: BodyID, _ amount: Double, _ word: String) -> Bool { witness(id, amount, word, about: nil, at: place(id)) }
    @discardableResult func witness(_ id: BodyID, _ amount: Double, _ word: String, about: BodyID?, at p: SIMD2<Float>?) -> Bool {
        guard amount != 0, isAlive(id), let s = souls[id], has(id, tag: .person), !s.memories.contains(where: { $0.isYours && $0.what == word && $0.other == about && years - $0.year < 1.0 / 12 }) else { return false }
        let was = s.awe ?? 0; var x = amount
        if x < 0 { if s.traits.contains("coward") { x *= 1.6 }; if s.traits.contains("brave") { x *= 0.6 } } else if s[.religion] != 0 { x *= 1.3 }
        if s.traits.contains("strongminded") { x *= 0.5 }; if !s.isGrown { x *= 1.3 }
        if was * x > 0 { x *= 1 - abs(was) }
        let now = max(-1, min(1, was + x)), moved = now - was
        heed(.being(id)); souls[id]!.awe = now
        // Any deed is a proof. Only from those you were good to does cruelty take their faith.
        souls[id]![.belief] += Float(amount > 0 || was <= 0.15 ? abs(moved) * 0.5 : moved)
        var m = Memory(event: .touched, other: about, name: about.flatMap { souls[$0]?.name } ?? "", year: years, weight: Float(min(1, 0.6 + abs(amount) * 0.4)))
        (m.what, m.at, m.deed, m.awe) = (word, p, deed, moved); keep(id, m); return true
    }
    /// What the teller thinks of you, told over a fence. True if there was something to tell and it was news.
    @discardableResult public func retell(_ teller: BodyID, _ listener: BodyID) -> Bool {
        guard let a = souls[teller], let awe = a.awe, abs(awe) > 0.15, isAlive(listener), let b = souls[listener], has(listener, tag: .person) else { return false }
        guard let m = a.memories.filter({ $0.isYours && $0.what != nil }).max(by: { ($0.weight, $0.year) < ($1.weight, $1.year) }), let what = m.what, m.other != listener, !b.memories.contains(where: { $0.what == what && $0.other == m.other }) else { return false }
        // Second hand counts for less, and every mouth takes something off.
        let weight = m.weight * 0.6; guard weight > 0.25 else { return false }
        let trust = Double(0.15 + 0.15 * max(0, regard(listener, teller))) * (b.traits.contains("strongminded") ? 0.4 : 1), was = b.awe ?? 0, now = max(-1, min(1, was + (awe - was) * trust))
        heed(.being(listener)); souls[listener]!.awe = now; souls[listener]![.belief] += Float(abs(now - was) * 0.5)
        var n = Memory(event: .touched, other: m.other, name: m.name, year: years, weight: weight); (n.what, n.at, n.deed, n.awe) = (what, m.at, m.deed, now - was); remember(listener, n); return true
    }
    /// What nobody saw after all, because you took it back.
    private func unsee(_ deed: Int) {
        history.removeAll { $0.deed == deed }; part(HandDomain.self).forget(deed: deed, self)
        for g in Array(groups.keys) where groups[g]!.milestones.contains(where: { $0.deed == deed }) { groups[g]!.milestones.removeAll { $0.deed == deed } }
        for id in Array(souls.keys) { guard let s = souls[id], s.memories.contains(where: { $0.deed == deed }) else { continue }
            let back = s.memories.reduce(0) { $0 + ($1.deed == deed ? $1.awe ?? 0 : 0) }; souls[id]!.memories.removeAll { $0.deed == deed }
            let now = (s.awe ?? 0) - back; souls[id]!.awe = abs(now) < 0.01 && !souls[id]!.memories.contains(where: \.isYours) ? nil : max(-1, min(1, now)) }
    }
    public func cheer(_ id: BodyID, _ change: Float, _ thought: String) {
        guard souls[id] != nil else { return }
        heed(.being(id))
        func apply(_ s: inout Soul, _ year: Double) {
            s.mood = max(-1, min(1, s.mood + change))
            if s.thoughts.last?.text != thought {
                s.thoughts.append(.init(text: thought, change: change, year: year))
                if s.thoughts.count > 12 { s.thoughts.removeFirst() }
            }
        }
        let year = years; apply(&souls[id]!, year)
    }
    public func feel(_ id: BodyID, for other: BodyID, _ change: Float, isBlow: Bool = false) { guard id != other, let soul = souls[id] else { return }; heed(.being(id))
        let was: Float = soul.feelings[other] ?? 0, now: Float = max(-1, min(1, was + change)), sore: Float = soul.bruises?[other] ?? 0; souls[id]!.feelings[other] = now
        if isBlow || sore > 0 {
            // Kindness heals the bruise first. A real wrong lies under it, also when the anger was already as great as it gets.
            let left: Float; if isBlow { left = sore + was - now } else if change > 0 { left = sore - change } else { left = max(-1, was + sore + change) - now }
            var bruises = soul.bruises ?? [:]; bruises[other] = left > 0 ? left : nil; souls[id]!.bruises = bruises.isEmpty ? nil : bruises
        }
        if souls[id]!.feelings.count > 12, let least = souls[id]!.feelings.min(by: { (abs($0.value), $0.key) < (abs($1.value), $1.key) }) { souls[id]!.feelings[least.key] = nil; souls[id]!.bruises?[least.key] = nil } }
    /// What `a` thinks of `b`, -1...1: what it lived through with it, what it thinks of its like, and what their groups think of each other.
    public func regard(_ a: BodyID, _ b: BodyID) -> Float { guard let x = souls[a], let y = souls[b], let i = build(a), let j = build(b) else { return 0 }; if x.friend == b, has(status: "encore", a) { return 1 }; var n = x.feelings[b] ?? 0; for (t, v) in i.regard where j.tags.contains(t) { n += v }
        if x.lover == b || x.friend == b { n += 0.5 }; if x[.family] != 0, x[.family] == y[.family] { n += 0.4 }; if x[.kingdom] != 0, x[.kingdom] == y[.kingdom] { n += 0.2 } else if isAtWar(x[.kingdom], y[.kingdom]) { n -= 0.8 }
        if x[.religion] != 0, x[.religion] == y[.religion] { n += 0.1 }; return max(-1, min(1, n)) }

    // MARK: Groups, things, buildings
    @discardableResult public func found(_ kind: GroupKind, _ name: String, by id: BodyID? = nil, shape: ((inout Group) -> Void)? = nil) -> Ref { let n = ref(); var g = Group(id: n, kind: kind); g.name = name; g.founded = years; g.leader = id; g.founder = id.flatMap { souls[$0]?.name } ?? ""; if let p = id.flatMap(place) { g.middle = p }; shape?(&g); groups[n] = g; tell(Tiding(.founded, id, at: g.middle, word: "\(kind)", subject: .group(n))); return n }
    /// 0 leaves.
    public func join(_ id: BodyID, _ kind: GroupKind, _ g: Ref) { guard let was = souls[id]?[kind], was != g else { return }; heed(.being(id)); heed(.group(was)); heed(.group(g)); if was != 0 { members[was]?.removeAll { $0 == id }
            if kind == .village {
                souls[id]?.bond = nil; souls[id]?.tableYear = nil
                if isAlive(id) { lastResident(was, "its last resident moved away") }
            }
            if groups[was]?.leader == id { groups[was]!.leader = nil }; tell(Tiding(.left, id, at: place(id), subject: .group(was))) }
        souls[id]!.groups[kind.rawValue] = g; if g != 0 { members[g, default: []].append(id); tell(Tiding(.joined, id, at: place(id), subject: .group(g))) }; renew(id); if kind == .kingdom || kind == .army { people.enlist(id, camp: UInt16(truncatingIfNeeded: souls[id]![.kingdom])) } }
    /// It is over; its name stays in the books.
    public func end(_ g: Ref) { guard groups[g] != nil, groups[g]!.ended == nil else { return }; heed(.group(g)); let k = groups[g]!.kind; for id in members[g] ?? [] { join(id, k, 0) }; groups[g]!.ended = years; tell(Tiding(.ended, at: groups[g]!.middle, word: "\(k)", subject: .group(g))) }
    public func setTrait(_ g: Ref, _ trait: String, _ on: Bool) { guard groups[g] != nil else { return }; heed(.group(g)); if on { if let k = groups[g]!.kind.traits { groups[g]!.traits.subtract(Lore.find(k, trait)?.against ?? []) }; groups[g]!.traits.insert(trait) } else { groups[g]!.traits.remove(trait) }; for id in members[g] ?? [] { renew(id) } }
    public func isAtWar(_ a: Ref, _ b: Ref) -> Bool { a != 0 && b != 0 && a != b && wars.contains(SIMD2(min(a, b), max(a, b))) }
    /// Pairs of kingdoms at war. The states part keeps it.
    public internal(set) var wars: Set<SIMD2<Ref>> = []
    public func setWar(_ a: Ref, _ b: Ref, _ on: Bool) { if before != nil, before!.wars == nil { before!.wars = wars }; let k = SIMD2(min(a, b), max(a, b)); if on { wars.insert(k) } else { wars.remove(k) }; people.setWar(UInt16(truncatingIfNeeded: a), UInt16(truncatingIfNeeded: b), on) }
    public func give(_ item: Ref, to id: BodyID) { guard var i = items[item], souls[id] != nil else { return }; heed(.item(item)); heed(.being(id)); if case let .being(o) = i.holder, souls[o]?.items[i.slot] == item { heed(.being(o)); souls[o]?.items[i.slot] = nil; renew(o) }; if let old = souls[id]!.items[i.slot], let t = place(id).flatMap(land.index) { heed(.item(old)); if items[old] != nil { items[old]!.holder = .ground(t) } }
        i.holder = .being(id); i.past.append(souls[id]!.name); if i.past.count > 12 { i.past.removeFirst() }; items[item] = i; souls[id]!.items[i.slot] = item; renew(id) }
    public func owner(at p: SIMD2<Float>) -> Ref { land.index(p).map { land.owner[$0] } ?? 0 }
    /// Harm to a house, nest or tower; at nothing it falls and is told as `ruined`.
    public func batter(_ s: Ref, _ share: Float, by id: BodyID? = nil) { guard var x = structures[s], x.health > 0 else { return }; heed(.structure(s)); x.health -= share; structures[s] = x; if x.health <= 0 { tell(Tiding(.ruined, id, at: x.middle, word: x.kind, subject: .structure(s))) } }

    // MARK: Running
    /// One part asks another to do what its power would, inside the same stroke: `r.ask(Stroke("towns.raise", at: p))`.
    func ask(_ s: Stroke) -> String? { byName[String(s.power.prefix { $0 != "." })]?.wield(s, self) }
    /// Whoever is there when a world is made was set down, not born.
    func begin() { placing = true; for p in parts { p.begin(self) }; placing = false; part(TalesDomain.self).open(self) }
    /// Optional per-step measurements in nanoseconds, on the simulation queue.
    var profileMind: ((String, UInt64) -> Void)?
    var measure: ((String, UInt64) -> Void)?
    /// The crowd runs at 30 Hz. Between calendar ticks, process input and impacts
    /// immediately; their tidings join the next tick's batch, including across saves.
    func advance(_ dt: Double) {
        subframe += 1
        if subframe == Self.framesPerTick { subframe = 0; step(dt); return }
        simulating = true; defer { simulating = false }
        resolveShots(); hear()
        if laws["hand.run.land"] != false { part(LandDomain.self).physics(self) }
        if laws["hand.run.gifts"] != false { part(GiftsDomain.self).physics(self) }
        if laws["hand.run.life"] != false { let life = part(LifeDomain.self); life.command(self); life.advanceGiants(self) }
        if laws["hand.run.ruin"] != false { part(RuinDomain.self).physics(self) }
        if laws["hand.run.hand"] != false { part(HandDomain.self).physics(self) }
        clearVacancies()
    }
    func step(_ dt: Double) { simulating = true; defer { simulating = false }; time += dt; steps += 1; tidings = told; told = []
        var start: UInt64 = 0
        resolveShots()
        live(dt)
        
        for p in parts where laws["hand.run." + type(of: p).name] ?? true {
            if measure != nil { start = DispatchTime.now().uptimeNanoseconds }
            p.step(self)
            if let measure { measure(type(of: p).name, DispatchTime.now().uptimeNanoseconds - start) }
        }
        clearVacancies() }
    // The last sample of a painted line is a release, not another dab. A crane needs it to put its load down.
    private static let paint = Set(powers.lazy.filter { ($0.use == .brush || $0.use == .basket) && $0.id != "hand.magnet" }.map(\.id))
    func wield(_ input: Stroke) -> String? {
        var s = input
        if s.power == "ruin.wake" || (s.power == "hand.favourite" && s.hit == nil && s.chosen.isEmpty),
           let house = structures.values.lazy.filter({ $0.health > 0 && all(s.at .>= $0.low) && all(s.at .< $0.high) }).min(by: { $0.id < $1.id }) {
            s.hit = .structure(house.id)
        }
        if s.isLast, !s.isFirst, Self.paint.contains(s.power) { return nil }
        // Only the lift and its eventual landing change the world. Intermediate samples
        // must not attach the current selection to an unrelated edit made in flight.
        if !s.isFirst, s.power == "hand.lift" || s.power == "hand.magnet" {
            let hand = part(HandDomain.self)
            if s.isLast, let lift = hand.lift, let i = undone.lastIndex(where: { $0.lift === lift }) {
                undone[i].replay.dabs.append((s, dice))
            }
            return hand.magnet(s, self)
        }
        let k = String(s.power.prefix { $0 != "." }); guard let d = byName[k] else { return nil }; beforehand(s); defer { afterwards(s) }; return d.wield(s, self) }
    func page(_ s: Subject) -> Page { let all = parts.flatMap { $0.describe(s, self) }; var p = Page(s, "", "", all)
        switch s { case let .being(id): if let x = souls[id] { p.title = x.displayName; p.subtitle = x.displayKind; p.portrait = Lore.species[x.species]?.kind; p.isFavourite = x.isFavourite; p.isTouched = x.isTouched; if let b = build(id) { p.coat = b.coat; p.metal = b.metal }; if let y = people.being(id) { p.place = SIMD2(y.place.x, y.place.y); p.portrait = y.kind; p.look = y.look } }
            case let .group(g): if let x = groups[g] { p.place = x.middle == .zero ? x.leader.flatMap { people.being($0) }.map { SIMD2($0.place.x, $0.place.y) } : x.middle; p.title = x.name; p.subtitle = x.motto; p.banner = x.banner; p.isFavourite = x.isFavourite; p.isTouched = x.isTouched }
            case let .item(i): if let x = items[i] { p.title = x.name; p.subtitle = Words.name(.material, x.material); p.isFavourite = x.isFavourite; p.isTouched = x.isTouched
                switch x.holder { case let .being(b): p.place = place(b); case let .ground(t): p.place = land.middle(t); case let .group(g): p.place = groups[g]?.middle } }
            case let .structure(b): if let x = structures[b] { p.place = x.middle; let e = Lore.find(.building, x.kind) ?? Lore.find(.landmark, x.kind); p.title = x.name.isEmpty ? e?.name ?? Words.title(x.kind) : x.name; p.subtitle = e?.line ?? ""; p.isFavourite = x.isFavourite }
            case let .cloud(c): p.place = clouds[c].map { SIMD2($0.at.x, $0.at.y) }; p.title = clouds[c].flatMap { Lore.find(.weather, $0.kind)?.name } ?? ""
            case let .tile(i): if land.tiles.indices.contains(i) { p.place = land.middle(i); p.isTouched = land[i].isTouched; p.title = Lore.find(.biome, "\(land[i].biome)")?.name ?? Words.title("\(land[i].soil)"); p.subtitle = Lore.find(.cover, "\(land[i].cover)")?.name ?? "" }
            case .world: p.title = plan.name; p.subtitle = "Year \(Int(years))" }
        if s != .world { p.summary = summary(of: s, page: p) }
        return p }

    // MARK: Undo
    /// Keep commands rather than a second copy of the world. Redo re-enters the same powers, at
    /// the current date, with the original dice. It must not turn the simulation clock back.
    struct Replay {
        var dabs: [(stroke: Stroke, dice: Dice)] = []
        var world: (laws: [String: Bool], age: Age, ages: AgeClock)?
        var born: [BodyID] = [], made: [Ref] = []
        private static let names = Dictionary(Realm.powers.lazy.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var name: String { title(count: born.count) }
        func title(count: Int) -> String {
            guard let s = dabs.first?.stroke else { return "Change" }
            if s.power == "world" { return "World rules and ages" }
            if s.power == "hand.lift" { return "Move" }
            let name = Self.names[s.power] ?? Words.title(String(s.power.split(separator: ".").last ?? "Change"))
            if s.power.hasPrefix("hand.spawn."), count > 1 { return "\(count) \(name.lowercased())" }
            return name
        }
        mutating func replace(_ old: Subject, with new: Subject) {
            for i in dabs.indices {
                if dabs[i].stroke.hit == old { dabs[i].stroke.hit = new }
                if dabs[i].stroke.from == old { dabs[i].stroke.from = new }
                if case let .being(a) = old, case let .being(b) = new {
                    for j in dabs[i].stroke.chosen.indices where dabs[i].stroke.chosen[j] == a { dabs[i].stroke.chosen[j] = b }
                }
            }
        }
    }
    func redo() -> String {
        renamed = [:]
        guard let next = future.popLast() else { return "There is nothing to redo." }
        let current = dice
        replaying = true; isDragged = false
        defer { replaying = false; dice = current }
        var result: String?
        let previous = undone.count
        for (s, roll) in next.dabs {
            dice = roll
            if let w = next.world, s.power == "world" {
                beforehand(s)
                for (id, on) in w.laws where laws[id] != on { setLaw(id, on) }
                setAge(w.age); ages = w.ages; afterwards(s)
            } else { result = wield(s) ?? result }
        }
        guard undone.count > previous, let done = undone.last else { return result ?? "That change no longer applies." }
        for (a, b) in zip(next.born, done.born) where a != b {
            renamed[a] = b
            for i in future.indices { future[i].replace(.being(a), with: .being(b)) }
        }
        for (a, b) in zip(next.made, done.made) where a != b {
            for i in future.indices {
                future[i].replace(.group(a), with: .group(b)); future[i].replace(.structure(a), with: .structure(b))
                future[i].replace(.item(a), with: .item(b)); future[i].replace(.cloud(a), with: .cloud(b))
            }
        }
        return result ?? "Redone: \(next.name)."
    }
    /// What a stroke changed, as it was. Time that has passed since is not taken back.
    struct Before { var pendingStep: UInt64 = 0, pendingStart = 0, pendingEnd = 0, deed = 0
        var replay = Replay()
        final class Lift {
            var parts: [BodyID] = [], gear: [Ref] = [], bones: [Int] = []
            var landed = false
            func reversible(_ r: Realm, _ change: Before) -> Bool {
                for id in parts where (r.people as? CrowdWorld)?.loosePart(Int(id.index))?.id != id { return false }
                for (id, old) in change.souls where !old.fell {
                    guard let soul = r.souls[id], soul.species == old.soul.species,
                          r.people.being(id) != nil, r.isAlive(id) == (old.health > 0) else { return false }
                }
                if landed {
                    for id in gear where r.items[id] == nil { return false }
                    for i in bones where r.land[i].growth != .bones { return false }
                }
                return true
            }
        }
        var lift: Lift?
        struct Body { var soul: Soul, place: SIMD3<Float>, kind: BodyKind, look: UInt16, health: Float, after: Float = 0, fell = false }
        var tiles: [Int: Tile] = [:], owners: [Int: Ref] = [:], souls: [BodyID: Body] = [:], groups: [Ref: Group] = [:], items: [Ref: Item] = [:], structures: [Ref: Structure] = [:], clouds: [Ref: Cloud] = [:], born: [BodyID] = [], made: [Ref] = [], wars: Set<SIMD2<Ref>>?, owner: [Ref] = [], skipped = 0.0, also: [(Realm) -> Void] = []
        var world: (plan: WorldPlan, laws: [String: Bool], age: Age, ages: AgeClock)?
        var isEmpty: Bool { tiles.isEmpty && owners.isEmpty && souls.isEmpty && groups.isEmpty && items.isEmpty && structures.isEmpty && clouds.isEmpty && born.isEmpty && made.isEmpty && wars == nil && world == nil && skipped == 0 && also.isEmpty }
        /// The earlier of two strokes of one drag knows how it was.
        mutating func add(_ o: Before) { if o.pendingStep != pendingStep { (pendingStep, pendingStart) = (o.pendingStep, o.pendingStart) }; pendingEnd = o.pendingEnd; tiles.merge(o.tiles) { a, _ in a }; owners.merge(o.owners) { a, _ in a }; souls.merge(o.souls) { var x = $0; (x.after, x.fell) = ($1.after, $0.fell || $1.fell); return x }; groups.merge(o.groups) { a, _ in a }; items.merge(o.items) { a, _ in a }; structures.merge(o.structures) { a, _ in a }; clouds.merge(o.clouds) { a, _ in a }; born += o.born; made += o.made; wars = wars ?? o.wars; world = world ?? o.world; skipped += o.skipped; also += o.also; tidy() }
        /// What came with the stroke goes with it: how it was a moment later is of no use.
        mutating func tidy() { for n in made { groups[n] = nil; items[n] = nil; structures[n] = nil; clouds[n] = nil }; for id in born { souls[id] = nil } } }
    /// Call it before a stroke changes something by hand, so that it can be taken back. The functions above do it themselves; outside a stroke it does nothing.
    public func heed(_ s: Subject) { guard before != nil else { return }; switch s {
        case let .being(id): guard before!.souls[id] == nil, let x = souls[id], let y = people.being(id) else { return }; before!.souls[id] = .init(soul: x, place: y.place, kind: y.kind, look: y.look, health: y.health); for i in x.items.values { heed(.item(i)) }
        case let .group(g): if before!.groups[g] == nil, let x = groups[g] { before!.groups[g] = x }
        case let .item(i): if before!.items[i] == nil, let x = items[i] { before!.items[i] = x }
        case let .structure(i): if before!.structures[i] == nil, let x = structures[i] { before!.structures[i] = x }
        case let .cloud(c): if before!.clouds[c] == nil, let x = clouds[c] { before!.clouds[c] = x }
        case .world: if before!.world == nil { before!.world = (plan, laws, age, ages) }
        case .tile: break } }
    /// What a part keeps outside `Realm`, put back when the stroke is taken back.
    public func onUndo(_ f: @escaping (Realm) -> Void) { before?.also.append(f) }
    /// The calendar goes on, or back, and nobody's clock notices.
    func skip(_ s: Double) { time += s; before?.skipped += s; for id in souls.keys { souls[id]!.statuses = souls[id]!.statuses.mapValues { $0 > 1e9 ? $0 : $0 + s }; souls[id]!.rests = souls[id]!.rests.mapValues { $0 + s }; if let t = souls[id]!.turnsBack { souls[id]!.turnsBack = t + s } } }
    func beforehand(_ s: Stroke) {
        before = Before(pendingStep: steps, pendingStart: told.count, owner: land.owner)
        // A drag is one deed. The number outlives the save, so no later deed is taken for an earlier one.
        if !s.isFirst, isDragged, let last = undone.last { before!.deed = last.deed } else { counts["hand.deeds", default: 0] += 1; before!.deed = counts["hand.deeds"]! }
        before?.replay.dabs.append((s, dice))
        land.before = [:]; for id in s.beings { heed(.being(id)) }; for x in [s.hit, s.from] { if let x { heed(x) } }
    }
    func afterwards(_ s: Stroke, landing: Before.Lift? = nil) { if lostBodies { clearVacancies() }; guard var b = before else { return }; let owner = b.owner; b.owner = []; before = nil; b.pendingEnd = told.count; b.tidy(); b.tiles = land.before ?? [:]; land.before = nil
        if land.owner != owner { for i in owner.indices where land.owner[i] != owner[i] { b.owners[i] = owner[i] } }
        for id in b.souls.keys { let y = people.being(id); b.souls[id]!.after = y?.health ?? 0; b.souls[id]!.fell = souls[id] == nil || (b.souls[id]!.health > 0 && dead.contains(id)) }
        // What people make of it is not part of the stroke: taking it back must not put every onlooker back on its spot.
        inYourName(b.deed) { part(HandDomain.self).noticed(b, s, self) }
        if let landing {
            landing.landed = true
            if let k = undone.lastIndex(where: { $0.lift === landing }) { undone[k].add(b) }
            return
        }
        // A drag is one deed, even if its first touch changed nothing.
        if s.isFirst { isDragged = false }; guard !b.isEmpty else { return }; defer { isDragged = true }
        if !replaying { future.removeAll() }
        if s.power == "world" { b.replay.world = (laws, age, ages) }
        if !s.isFirst, isDragged, !undone.isEmpty {
            undone[undone.count - 1].replay.dabs += b.replay.dabs
            undone[undone.count - 1].add(b)
        } else { undone.append(b); if undone.count > 30 { undone.removeFirst() } }
    }
    /// Goes as if it had never stood: whoever has moved in, was made there or was on the way to it since knows nothing of it any more.
    func vanish(_ n: Ref) { guard structures[n] != nil else { return }; part(TownsDomain.self).clear(n, self)
        for (id, s) in souls where s.maker == n { heed(.being(id)); souls[id]!.maker = 0 }
        for (g, x) in groups where x.target == .structure(n) { heed(.group(g)); groups[g]!.target = nil } }
    func undo() -> String { renamed = [:]; guard let b = undone.popLast() else { return "There is nothing to take back." }
        if let lift = b.lift, !lift.reversible(self, b) {
            isDragged = false
            return "What you moved has changed. The lift can no longer be undone."
        }
        var replay = b.replay
        replay.born = b.born; replay.made = b.made
        if b.lift == nil || replay.dabs.last?.stroke.isLast == true { future.append(replay) }
        changes.cancel()
        isDragged = false; if b.pendingStep == steps, b.pendingStart < b.pendingEnd, b.pendingEnd <= told.count { told.removeSubrange(b.pendingStart..<b.pendingEnd) }; for f in b.also.reversed() { f(self) }; unsee(b.deed); if b.skipped != 0 { skip(-b.skipped) }
        for n in b.made { if let x = structures[n]?.picture, x != 0 { news.scene.append(.remove(x)) }; vanish(n) }
        for (i, t) in b.tiles.sorted(by: { $0.key < $1.key }) { land.edit(i) { $0 = t } }; for (i, o) in b.owners { land.owner[i] = o }
        let new = Set(b.born); for id in b.born { erase(id) }
        for n in b.made { if groups[n] != nil { end(n); groups[n] = nil; members[n] = nil; history.removeAll { $0.subject == .group(n) } }
            if let i = items.removeValue(forKey: n), case let .being(id) = i.holder, souls[id]?.items[i.slot] == n { souls[id]?.items[i.slot] = nil; renew(id) }
            clouds[n] = nil }
        groups.merge(b.groups) { $1 }; items.merge(b.items) { $1 }
        // Whatever fell or was razed has no picture any more: whoever built it draws those without one.
        for (n, original) in b.structures.sorted(by: { $0.key < $1.key }) { var x = original; if let now = structures[n], now.health > 0 { x.picture = now.picture } else { if x.picture != 0 { news.scene.append(.remove(x.picture)) }; x.picture = 0; tell(Tiding(.built, at: x.middle, word: x.kind, subject: .structure(n))) }; structures[n] = x }
        clouds.merge(b.clouds) { $1 }
        for (old, x) in b.souls.sorted(by: { $0.key < $1.key }) where !new.contains(old) { var id = old
            if souls[old] == nil || people.being(old) == nil { guard x.fell, let n = people.reopen(x.kind, at: x.place, look: x.look, health: x.health) else { continue }; if souls[old] != nil { forget(old) }; var s = x.soul; s.groups = .zero; enrol(n, s); if x.health <= 0 { dead.insert(n) }; rename(old, n); id = n } else if x.fell { dead.remove(id); people.heal(id, x.health) }
            let s = b.souls[old]!.soul; for k in GroupKind.allCases where souls[id]![k] != s[k] { join(id, k, s[k]) }
            if people.being(id)!.kind != x.kind || people.being(id)!.look != x.look { people.turn(id, into: x.kind, look: x.look) }
            for p in Part.allCases { if people.lost(id) & p.mark != 0, s.lost & p.mark == 0 { people.restore(id, p) } else if people.lost(id) & p.mark == 0, s.lost & p.mark != 0 { people.sever(id, p, velocity: .zero) } }
            if !x.fell { if x.after < x.health { people.heal(id, x.health - x.after) } else if x.after > x.health { people.hurt(id, x.after - x.health, push: .zero, cause: .hand); if x.health <= 0 { dead.insert(id) } } }
            if GiantPose.usesRig(s.species) { large.insert(id) }
            var t = s; if !renamed.isEmpty { t = swap(t, renamed) }; souls[id] = t; people.place(id, at: x.place); renew(id) }
        if !b.souls.isEmpty { part(LifeDomain.self).count(self) }
        // Leaving and joining moved crowns about.
        for (n, g) in b.groups { groups[n] = swap(g, renamed) }; for (n, i) in b.items { items[n] = swap(i, renamed) }
        if let w = b.wars { for x in wars.subtracting(w) { setWar(x.x, x.y, false) }; for x in w.subtracting(wars) { setWar(x.x, x.y, true) } }
        if let w = b.world { (plan, laws, age, ages) = w; builds.removeAll(keepingCapacity: true) }
        for g in b.groups.keys { for id in members[g] ?? [] { renew(id) } }; if !b.groups.isEmpty || !b.structures.isEmpty || !b.made.isEmpty { part(TownsDomain.self).rezone(self, restoring: true); part(StatesDomain.self).list(self) }; return "Taken back." }
    /// Somebody who came back has a new number: everything that spoke of the old one speaks of it.
    func rename(_ a: BodyID, _ b: BodyID) { renamed[a] = b
        for n in undone.indices { undone[n].replay.replace(.being(a), with: .being(b)) }
        for n in future.indices { future[n].replace(.being(a), with: .being(b)) }
        if watched == .being(a) { watched = .being(b) }
        for i in loop.indices where loop[i] == a { loop[i] = b }
        part(GoreDomain.self).remap(a, b); part(HandDomain.self).remap(a, b); for i in history.indices where history[i].subject == .being(a) { history[i].subject = .being(b) }; for id in souls.keys { souls[id] = swap(souls[id]!, [a: b]) }; for g in groups.keys { groups[g] = swap(groups[g]!, [a: b]) }; for i in items.keys { items[i] = swap(items[i]!, [a: b]) }; for s in structures.keys { if let k = structures[s]!.residents.firstIndex(of: a) { structures[s]!.residents[k] = b } }
        for n in undone.indices { if let x = undone[n].souls.removeValue(forKey: a) { undone[n].souls[b] = x }; undone[n].born = undone[n].born.map { $0 == a ? b : $0 }; undone[n].souls = undone[n].souls.mapValues { var x = $0; x.soul = swap(x.soul, [a: b]); return x }; undone[n].groups = undone[n].groups.mapValues { swap($0, [a: b]) }; undone[n].structures = undone[n].structures.mapValues { var x = $0; if let i = x.residents.firstIndex(of: a) { x.residents[i] = b }; return x }; undone[n].items = undone[n].items.mapValues { swap($0, [a: b]) } } }
    private func swap(_ s: Soul, _ m: [BodyID: BodyID]) -> Soul { guard !m.isEmpty else { return s }; var s = s; func now(_ x: BodyID?) -> BodyID? { x.map { m[$0] ?? $0 } }; (s.mother, s.father, s.lover, s.friend) = (now(s.mother), now(s.father), now(s.lover), now(s.friend)); for (a, b) in m { if let v = s.feelings.removeValue(forKey: a) { s.feelings[b] = v } }; for i in s.memories.indices { s.memories[i].other = now(s.memories[i].other) }; s.remapCivic(now); return s }
    private func swap(_ g: Group, _ m: [BodyID: BodyID]) -> Group { guard !m.isEmpty else { return g }; var g = g; g.leader = g.leader.map { m[$0] ?? $0 }; g.heir = g.heir.map { m[$0] ?? $0 }; if case let .being(x)? = g.target { g.target = .being(m[x] ?? x) }; g.remapVoices { $0.map { m[$0] ?? $0 } }; return g }
    private func swap(_ i: Item, _ m: [BodyID: BodyID]) -> Item { guard case let .being(x) = i.holder, let y = m[x] else { return i }; var i = i; i.holder = .being(y); return i }

    // MARK: Keeping
    struct Saved: Codable { var format: Int, plan: WorldPlan, time: Double, nights: Int, dice: Dice, age: Age, ages: AgeClock, laws: [String: Bool], tiles, owner: Data, origin: SIMD2<Float>, width, depth: Int, history: [Happening], nextRef: Ref, beings: [Kept], groups: [Ref: Group], items: [Ref: Item], structures: [Ref: Structure], clouds: [Ref: Cloud], wars: [SIMD2<Ref>], counts: [String: Int], parts: [String: Data], clock: Clock?, pending: [Tiding]?, statistics: [String: [Int]]?, membership: [Ref: [BodyID]]?, shots: [SavedShot<BodyID, Impact>]?, landings: [Impact]?
        var sampleYears: [Double]?
    }
    struct Clock: Codable { var steps: UInt64, night, full, blood: Bool, subframe: UInt64?, sunrise: Double? }
    struct Kept: Codable { var id: BodyID, kind: UInt8, look: UInt16, at: SIMD3<Float>, health: Float, soul: Soul, flight: UInt8?, velocity: SIMD3<Float>? }
    /// Numbers of bodies change when a world is opened again: parts translate theirs by this in `load`.
    public internal(set) var reborn: [BodyID: BodyID] = [:]
    func saved(statistics: [String: [Int]]? = nil, sampleYears: [Double]? = nil) throws -> Data {
        let crowd = people as? CrowdWorld
        let shots: [SavedShot<BodyID, Impact>]? = crowd?.saveShots(identity: { $0 }, effect: { ($0 as! Delivery).impact })
        let beings = souls.keys.sorted().compactMap { id in people.being(id).map { b in
            let flight = crowd?.airborne(id)
            return Kept(id: id, kind: b.kind.rawValue, look: b.look, at: b.place, health: b.health, soul: souls[id]!, flight: flight, velocity: flight == nil ? nil : b.velocity)
        } }
        return try PropertyListEncoder.binary.encode(Saved(format: Self.format, plan: plan, time: time, nights: nights, dice: dice, age: age, ages: ages, laws: laws, tiles: land.tiles.withUnsafeBytes { Data($0) }, owner: land.owner.withUnsafeBytes { Data($0) }, origin: land.origin, width: land.width, depth: land.depth, history: history, nextRef: nextRef, beings: beings, groups: groups, items: items, structures: structures, clouds: clouds, wars: wars.sorted { ($0.x, $0.y) < ($1.x, $1.y) }, counts: counts, parts: Dictionary(uniqueKeysWithValues: try parts.map { (type(of: $0).name, try $0.save(self)) }), clock: Clock(steps: steps, night: wasNight, full: wasFull, blood: isBloodMoon, subframe: subframe, sunrise: sunrise), pending: told, statistics: statistics, membership: members, shots: shots, landings: landings, sampleYears: sampleYears)) }
    static func read(_ d: Data) throws -> (Saved, Land) { let s = try PropertyListDecoder().decode(Saved.self, from: d); guard s.depth > 0, s.width > 0, s.width <= s.tiles.count / MemoryLayout<Tile>.stride / s.depth else { throw CocoaError(.fileReadCorruptFile) }; let n = s.width * s.depth
        guard s.format == format, s.tiles.count == n * MemoryLayout<Tile>.stride, s.owner.count == n * 4 else { throw CocoaError(.fileReadCorruptFile) }
        let tiles = [Tile](unsafeUninitializedCapacity: n) { b, c in s.tiles.copyBytes(to: UnsafeMutableRawBufferPointer(b)); c = n }
        var l = Land(origin: s.origin, width: s.width, depth: s.depth, tiles: tiles); l.owner = [Ref](unsafeUninitializedCapacity: n) { b, c in s.owner.copyBytes(to: UnsafeMutableRawBufferPointer(b)); c = n }; return (s, l) }
    /// Into a realm just made with the same land, see `Desk.open`.
    func open(_ s: Saved, _ l: Land) throws { for row in 0..<people.rows { if let b = people.being(row) { people.remove(b.id) } }; for id in Array(souls.keys) { forget(id) }
        future.removeAll()
        (plan, time, nights, dice, age, ages, history, nextRef, counts) = (s.plan, s.time, s.nights, s.dice, s.age, s.ages, s.history, s.nextRef, s.counts); renamed = [:]; laws.merge(s.laws) { $1 }; (members, told, tidings, undone, reborn) = ([:], [], [], [], [:])
        subframe = s.clock?.subframe ?? 0
        // The old sun took two years. Keep its hour, not its speed.
        sunrise = s.clock?.sunrise ?? (8 - time / Self.day * 12).truncatingRemainder(dividingBy: 24) + 24
        steps = s.clock?.steps ?? 0; wasNight = s.clock?.night ?? isNight; wasFull = s.clock?.full ?? isFullMoon; isBloodMoon = s.clock?.blood ?? false
        land = l; for i in l.tiles.indices where l[i] != Tile() { land.redraw(i) }
        for b in s.beings {
            // Older worlds put the Deep One and the King in their followers' bodies.
            let kind = GiantPose.usesRig(b.soul.species) ? Lore.species[b.soul.species]?.kind : BodyKind(rawValue: b.kind)
            guard reborn[b.id] == nil, let kind, let id = people.reopen(kind, at: b.at, look: b.look, health: b.health) else { throw CocoaError(.fileReadCorruptFile) }
            reborn[b.id] = id
        }
        func now(_ x: BodyID?) -> BodyID? { x.flatMap { reborn[$0] } }
        // Rebuild marks without replaying amputations or emitting fresh debris.
        people.setGore(0)
        let showMarks = gore != .off
        for b in s.beings { guard let id = reborn[b.id] else { continue }; var t = b.soul; if s.structures[t.home] == nil { t.home = 0 }; if s.structures[t.maker] == nil { t.maker = 0 }; (t.mother, t.father, t.lover, t.friend, t.owner) = (now(t.mother), now(t.father), now(t.lover), now(t.friend), now(t.owner)); t.feelings = Dictionary(uniqueKeysWithValues: t.feelings.compactMap { k, v in now(k).map { ($0, v) } }); t.bruises = t.bruises.map { Dictionary(uniqueKeysWithValues: $0.compactMap { k, v in now(k).map { ($0, v) } }) }; for i in t.memories.indices { t.memories[i].other = now(t.memories[i].other) }
            t.remapCivic(now)
            enrol(id, t); for p in Part.allCases where showMarks && t.lost & p.mark != 0 { people.sever(id, p, velocity: .zero) }; if b.health <= 0 { dead.insert(id) } }
        if let saved = s.membership { members = saved.mapValues { $0.compactMap(now) } }
        groups = s.groups.mapValues { var g = $0; (g.leader, g.heir) = (now(g.leader), now(g.heir)); if case let .being(x)? = g.target { g.target = now(x).map { .being($0) } }; g.remapVoices(now); return g }
        items = s.items.compactMapValues { var i = $0; if case let .being(x) = i.holder { guard let y = now(x) else { return nil }; i.holder = .being(y) }; return i }
        structures = s.structures.mapValues { var b = $0; b.residents = b.residents.compactMap(now); return b }; clouds = s.clouds; wars = []; for w in s.wars { setWar(w.x, w.y, true) }
        for (id, x) in souls where x[.kingdom] != 0 { people.enlist(id, camp: UInt16(truncatingIfNeeded: x[.kingdom])) }
        for p in parts { if let d = s.parts[type(of: p).name] { try p.load(d, self) } }
        for i in history.indices { if case let .being(id)? = history[i].subject { history[i].subject = now(id).map(Subject.being) } }
        landings = (s.landings ?? []).map { $0.remap(reborn) }
        if let crowd = people as? CrowdWorld {
            for b in s.beings { if let id = reborn[b.id], let velocity = b.velocity, let pose = b.flight { crowd.resumeThrow(id, velocity: velocity, posture: pose) } }
            crowd.resumeShots(s.shots ?? [], identity: { self.reborn[$0] }, effect: { Delivery(realm: self, impact: $0.remap(self.reborn)) })
        }
        told = (s.pending ?? []).map { var t = $0; t.who = now(t.who); t.other = now(t.other); if case let .being(id)? = t.subject { t.subject = now(id).map(Subject.being) }; return t } }
}
extension PropertyListEncoder { static var binary: PropertyListEncoder { let e = PropertyListEncoder(); e.outputFormat = .binary; return e } }
