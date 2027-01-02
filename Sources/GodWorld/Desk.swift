import Foundation
import os
import simd
import VoxelEngine
import WorldSim

/// How the god moves whoever it has become: once per change of the keys, `deeds` once each.
public struct Drive: Sendable { public enum Deed: String, Sendable, CaseIterable { case strike, shoot, jump, dash, back, talk, take, shout, spell, leave }
    public var walk = SIMD2<Float>.zero, aim = SIMD2<Float>.zero, deeds: [Deed] = []; public init() {} }

/// What the app sends in and reads out. Any thread. This is all the app knows of the god's world. One desk per world.
public final class Desk: Companion, @unchecked Sendable { // `realm` belongs to the simulation's queue, the rest is behind the lock
    /// What the windows show. Renewed four times a second.
    public struct View: Sendable { public var year = 0.0, hour = 8.0, isFullMoon = false, isBloodMoon = false, age = Age.morning, ages = AgeClock(), plan = WorldPlan(), laws: [String: Bool] = [:], history: [Happening] = [], said: String?, foretold: String?, page: Page?, list: [Page.Line] = [], marks: [Mark] = []
        /// Includes out-of-band changes (hover, selection and save errors), not just world publications.
        public fileprivate(set) var revision: UInt64 = 0
        public var hoverFact: HoverFact?
        public var headlines: [Happening] = []
        public var headlineCount = 0
        public var skyHour = 8.0, isNight = false
        public var chosen: [BodyID] = [], driven: [BodyID] = [], canUndo = false
        public var undoName: String?, redoName: String?
        public var switches: Set<String> = [], chosenPlaces: [SIMD3<Float>] = []
        public var wind = SIMD2<Float>.zero
        public var reply = 0, error = 0
        public var setups: [String] = []
        /// Colour per tile of the chosen layer, with the map's place, or empty. `statistics`: a sample every ten seconds.
        /// `ground`: the land itself in one colour per tile, for the small map, every two seconds.
        public var ground: [UInt32] = []
        public var sampleYears: [Double] = []
        public var failedToOpen = false
        /// Samples are normally 296 frames apart. Only older worlds need an estimated calendar.
        public static func years(endingAt end: Double, count: Int) -> [Double] {
            (0..<count).map { max(0, end - Double(count - 1 - $0) * 296 / (30 * Realm.secondsPerYear)) }
        }
        mutating func sample(_ values: [String: Int], at year: Double) {
            sampleYears.append(year)
            for key in statistics.keys where values[key] == nil { statistics[key]!.append(0) }
            for (key, value) in values { statistics[key, default: []].append(value) }
            if sampleYears.count > 2400 {
                sampleYears.removeFirst(300)
                for key in statistics.keys where statistics[key]!.count > sampleYears.count {
                    let excess = statistics[key]!.count - sampleYears.count
                    statistics[key]!.removeFirst(excess)
                }
            }
        }
        public var zones: [UInt32] = [], origin = SIMD2<Float>.zero, width = 0
        public var layer = Layer.none, hasKingdoms = false
        public var veil: GroundVeil? {
            guard layer != .none, !zones.isEmpty else { return nil }
            var v = GroundVeil(origin: origin, width: width, zones: zones)
            v.continuous = layer == .warmth || layer == .crowds
            return v
        }
        public var counts: [String: Int] = [:], statistics: [String: [Int]] = [:], failure: String?
        /// What is asked of you, the gravest first.
        public var prayers: [PrayerSight] = []; public init() {} }
    /// A history command closes an input batch. An undo followed by painting in
    /// the same tick must take back the old stroke, not the paint just applied.
    struct History {
        enum Change { case undo, redo }
        let change: Change, strokes: [Stroke], laws: [(String, Bool)], age: Age?, ages: AgeClock?
        init(_ change: Change, _ m: inout Mail) {
            self.change = change
            (strokes, laws, age, ages) = (m.strokes, m.laws, m.age, m.ages)
            (m.strokes, m.laws, m.age, m.ages) = ([], [], nil, nil)
        }
    }
    struct Mail { var lightning: [LightningStrike]?; var restored: [(BodyID, BodyID)] = []; var redraw = false, queuedDeeds: [Drive.Deed] = []; var strokes: [Stroke] = [], laws: [(String, Bool)] = [], age: Age?, ages: AgeClock?, wantsSave = false, saveID: UInt64 = 0, saved: Data?, haste = 1.0, look: Subject?, hover: Stroke?, layer = Layer.none, list: Layer?, chosen: [BodyID] = [], drive: Drive?, history: [History] = [], ignored: [Ref] = [], seen: [Ref] = [], isHandFull = false
        var revision: UInt64 = 0
        var view = View() { didSet { revision &+= 1 } }
    }
    let mail = OSAllocatedUnfairLock(uncheckedState: Mail()); private(set) var realm: Realm?
    private var start: Realm.Saved?, beats = 0; private let map: Land, plan: WorldPlan
    private var firstVillage = false
    public static var firstValley: WorldPlan {
        var p = WorldPlan()
        p.name = "Maple Hollow"; p.side = 80; p.seed = 41
        p.amounts = ["water": 0.28, "roughness": 0.28, "forest": 0.4]
        return p
    }
    public init(map: Land, plan: WorldPlan, firstVillage: Bool = false) { (self.map, self.plan, self.firstVillage) = (map, plan, firstVillage) }
    /// Settle on the actual generated terrain, not the maker's low-resolution sketch.
    private func populate(_ r: Realm) {
        let middle = r.land.origin + SIMD2(Float(r.land.width), Float(r.land.depth)) * 0.5
        let sites = r.land.under(middle, Brush(radius: 14, shape: .round)).filter { r.land[$0].takesHouse }
            .sorted { simd_distance_squared(r.land.middle($0), middle) < simd_distance_squared(r.land.middle($1), middle) }
        let hand = r.part(HandDomain.self), towns = r.part(TownsDomain.self)
        var residents = [BodyID]()
        for i in sites {
            let at = r.land.middle(i)
            guard simd_distance_squared(at, middle) > 5, r.people.isFree(at - 0.5, at + 0.5) else { continue }
            if let id = hand.bring("human", at: at, nil, r) { residents.append(id) }
            if residents.count == 12 { break }
        }
        guard let first = residents.first else { return }
        for i in sites {
            if let v = towns.settle(first, at: r.land.middle(i), r) {
                for id in residents.dropFirst() { r.join(id, .village, v) }
                return
            }
        }
    }
    /// A world that was kept, on its own land. The app shows `land` before the first step.
    public init(opening d: Data, named name: String? = nil) throws {
        let read = try Realm.read(d)
        var saved = read.0
        if let name { saved.plan.name = name }
        (map, plan, start) = (read.1, saved.plan, saved)
    }
    public var land: Land { map }
    public var initialPlan: WorldPlan { plan }
    /// Installed before the desk joins the simulation lane.
    public var giantArt: (any GiantArt)?
    public var placeArt: (any PlaceArt)?
    public var haste: Double { mail.withLockUnchecked { $0.haste } }
    public func setHaste(_ x: Double) { mail.withLockUnchecked { $0.haste = min(10, max(0, x)) } }
    public func wield(_ s: Stroke, singular: Bool = false, inheriting: Bool = true) { mail.withLockUnchecked { m in
        var s = s; if inheriting, s.chosen.isEmpty, s.power != "hand.lift" { s.chosen = m.chosen }
        // A pointed gift uses the same path as a loop of one. Never let a missed or stale row become a tile search.
        if singular, s.chosen.isEmpty {
            if case let .being(id)? = s.hit { s.chosen = [id] }
            else if s.power != "hand.magnet" || s.isFirst { return }
        }
        m.strokes.append(s)
    } }
    private let picture = OSAllocatedUnfairLock<AimWorld?>(initialState: nil)
    public var aim: AimWorld { picture.withLock { $0 } ?? AimWorld(map, seed: plan.seed) }
    private func enqueue(_ change: History.Change) {
        mail.withLockUnchecked { m in
            let command = History(change, &m)
            m.history.append(command)
        }
    }
    public func undo() { enqueue(.undo) }
    public func redo() { enqueue(.redo) }
    public func redraw() { mail.withLockUnchecked { $0.redraw = true } }
    public func setLaw(_ id: String, _ on: Bool) { mail.withLockUnchecked { $0.laws.append((id, on)) } }
    public func setAge(_ a: Age) { mail.withLockUnchecked { $0.age = a } }
    public func setAges(_ c: AgeClock) { mail.withLockUnchecked { $0.ages = c } }
    public func look(at s: Subject?) { mail.withLockUnchecked { $0.look = s; if s == nil { $0.view.page = nil } } }
    /// What a click here would do; read `View.foretold`.
    public func hover(_ s: Stroke?) { mail.withLockUnchecked { m in
        if s?.hit != m.hover?.hit || s?.from != m.hover?.from || s?.power != m.hover?.power || s?.at != m.hover?.at || s?.value?.isOn != m.hover?.value?.isOn {
            m.view.foretold = nil; m.view.hoverFact = nil
        }
        m.hover = s
    } }
    /// The god's loop: later strokes work on all of them. Empty lets go.
    public func choose(_ ids: [BodyID]) { mail.withLockUnchecked { $0.chosen = ids; $0.view.chosen = ids } }
    /// Walk and aim replace the previous reading. Button presses must survive a
    /// mouse move or key-up arriving before the simulation's next beat.
    public func drive(_ d: Drive) { mail.withLockUnchecked { m in
        if let last = m.drive, !last.deeds.isEmpty { m.queuedDeeds += last.deeds }
        m.drive = d
    } }
    public func show(_ l: Layer) { mail.withLockUnchecked { $0.layer = l } }
    public func list(_ l: Layer?) { mail.withLockUnchecked { $0.list = l } }
    public func takeRestorations() -> [(BodyID, BodyID)] { mail.withLockUnchecked { b in defer { b.restored = [] }; return b.restored } }
    public var view: View { mail.withLockUnchecked { var copy = $0.view; copy.revision = $0.revision; return copy } }
    public var lightning: [LightningStrike]? { mail.withLockUnchecked { $0.lightning } }
    /// Ask, then poll `takeSaved` until it is there.
    public func requestSave() { mail.withLockUnchecked { $0.saveID &+= 1; $0.saved = nil; $0.wantsSave = true } }
    public func takeSaved() -> Data? { mail.withLockUnchecked { m in defer { m.saved = nil }; return m.saved } }

    public func step(_ people: any Populace, truth: Truth, events: [SimEvent], dt: Double) -> CompanionNews {
        let m = mail.withLockUnchecked { m in defer { m.redraw = false; m.queuedDeeds = []; m.ignored = []; m.seen = []; (m.strokes, m.laws, m.age, m.ages, m.wantsSave, m.history, m.drive) = ([], [], nil, nil, false, [], nil) }; return m }
        guard !m.view.failedToOpen else { return CompanionNews() }
        let isNew = realm == nil, r = realm ?? Realm(land: map, people: people, plan: plan); realm = r; r.people = people; r.truth = truth; r.events = events; r.news = CompanionNews(); r.watched = m.look; r.loop = m.chosen
        r.changes.enabled = m.haste < 5 && !truth.reduceMotion
        if isNew { r.placeArt = placeArt }
        var said: String?, failure: String?, saved: Data?
        if isNew { r.giantArt = giantArt }
        if isNew {
            if let s = start {
                start = nil
                do { try r.open(s, map) }
                catch {
                    mail.withLockUnchecked {
                        $0.view.failedToOpen = true; $0.view.error += 1
                        $0.view.failure = "This world could not be opened: \(error.localizedDescription)"
                    }
                    return CompanionNews()
                }
                if let statistics = s.statistics {
                    let count = statistics["souls"]?.count ?? statistics.values.map(\.count).max() ?? 0
                    let years = s.sampleYears ?? View.years(endingAt: r.years, count: count)
                    mail.withLockUnchecked { $0.view.statistics = statistics; $0.view.sampleYears = years }
                }
            } else {
                r.begin()
                if firstVillage { populate(r); r.part(TalesDomain.self).open(r) }
            }
            let tales = r.part(TalesDomain.self)
            for (species, count) in r.part(LifeDomain.self).census where count > 0 {
                tales.recordSpecies(species, r)
            }
        }
        func apply(_ strokes: [Stroke], _ laws: [(String, Bool)], _ age: Age?, _ ages: AgeClock?) {
            if !laws.isEmpty || ages != nil || age != nil {
                let edit = Stroke("world", hit: .world); r.beforehand(edit)
                for (id, on) in laws { r.setLaw(id, on) }
                if let ages { r.ages = ages }; if let age { r.setAge(age) }
                r.afterwards(edit)
            }
            for s in strokes { said = r.wield(s) ?? said }
        }
        for command in m.history {
            apply(command.strokes, command.laws, command.age, command.ages)
            said = command.change == .undo ? r.undo() : r.redo()
            if !r.renamed.isEmpty { mail.withLockUnchecked { b in
                for (old, new) in r.renamed {
                    b.restored.append((old, new))
                    if b.look == .being(old) { b.look = .being(new) }
                    for i in b.chosen.indices where b.chosen[i] == old { b.chosen[i] = new }
                }
            } }
        }
        apply(m.strokes, m.laws, m.age, m.ages)
        let hand = r.part(HandDomain.self); hand.isHandFull = m.isHandFull; if !m.ignored.isEmpty { hand.ignore(m.ignored, r) }; if !m.seen.isEmpty { hand.saw(m.seen) }
        if var d = m.drive { if !m.queuedDeeds.isEmpty { d.deeds = m.queuedDeeds + d.deeds }; r.drive = d }
        if dt > 0 { r.advance(dt) }
        else if !r.drive.deeds.isEmpty {
            if r.laws["hand.run.life"] != false { r.part(LifeDomain.self).command(r) }
            r.part(HandDomain.self).steer(r)
        }
        r.drive.deeds = []
        if let art = placeArt {
            let strikes = r.part(SkyDomain.self).flashes
            if !strikes.isEmpty || m.lightning != nil {
                let active = strikes.map { hit in
                    var value = hit
                    value.age = r.seconds - hit.since
                    value.pulse = art.lightning(age: value.age)
                    return value
                }
                mail.withLockUnchecked { $0.lightning = active.isEmpty ? nil : active }
            }
        }
        let whole = m.redraw && !isNew
        if isNew || whole, let art = placeArt { r.news.scene += Figures.boats(art) }
        if whole {
            r.worn.removeAll(keepingCapacity: true)
            let ids = r.souls.keys.sorted()
            for id in ids { r.renew(id) }
            for id in ids { _ = r.build(id) }
        }
        r.part(LandDomain.self).draw(r, whole: whole)
        do { if m.wantsSave {
            let latest = isNew ? view : m.view
            saved = try r.saved(statistics: latest.statistics, sampleYears: latest.sampleYears)
        } } catch { failure = "This world could not be saved: \(error.localizedDescription)" }
        let edited = !m.strokes.isEmpty || !m.history.isEmpty || m.drive?.deeds.isEmpty == false || !m.laws.isEmpty || m.ages != nil || m.age != nil
        let publishing = isNew || edited || (dt > 0 ? r.frames % (r.trial == nil ? 8 : 240) == 0 : beats % 8 == 0) // Nobody looks at a trial.
        // The first mouse move can precede the first hover message. Keep names current even with the hand away.
        // Keep pointer-only snapshots within the display rate. Divisors of eight
        // include every regular publication; edits and paused input remain immediate.
        let pointerStride: UInt64 = m.haste <= 2 ? 1 : m.haste <= 4 ? 2 : m.haste <= 8 ? 4 : 8
        if publishing || m.hover != nil && (dt == 0 || r.frames % pointerStride == 0) {
            let next = AimWorld(r, names: publishing ? nil : picture.withLock { $0?.names })
            picture.withLock { $0 = next }
        }
        if publishing {
            var plumes: [Plume] = [], lights: [Light] = []
            for part in r.parts {
                let effects = part.plumes(r)
                plumes += effects.plumes; lights += effects.lights
            }
            r.news.plumes = plumes; r.news.lights = lights
            let page = r.watched.map(r.page), listing = m.list ?? .none
            let list = listing == .none ? [] : r.parts.lazy.map { $0.list(listing, r) }.first { !$0.isEmpty } ?? []
            let tales = r.part(TalesDomain.self)
            let relations = m.layer == .wars ? tales.relations(m.hover, r) : nil
            let zones = relations?.zones ?? r.parts.lazy.compactMap { $0.zones(m.layer, r) }.first ?? []
            let foretold = relations?.hint ?? m.hover.flatMap { h in r.parts.lazy.compactMap { $0.foretell(h, r) }.first }
            let fact = m.hover.flatMap { tales.hoverFact($0, r, foretold, layer: m.layer) }
            var marks = r.parts.flatMap { $0.marks(r) }
            let switches = tales.on
            for i in marks.indices where marks[i].kind == .name && marks[i].village != 0 {
                let village = marks[i].village
                marks[i].population = r.members[village]?.count ?? 0
                if let v = r.groups[village], let kingdom = r.groups[v.parent], kingdom.ended == nil {
                    marks[i].kingdom = kingdom.id; marks[i].realmName = kingdom.name
                }
            }
            let prayers = r.part(HandDomain.self).sights(r)
            let places = r.loop.compactMap { people.being($0)?.place }
            let setups = r.part(HandDomain.self).kept.map(\.name)
            let angle = r.part(SkyDomain.self).kept.wind
            var counts = r.counts; counts["souls"] = r.souls.count - r.dead.count
            // Birth, transformation, death, removal, undo and load maintain the live census.
            for (species, n) in r.part(LifeDomain.self).census where n > 0 { counts[species, default: 0] += n }
            mail.withLockUnchecked { b in b.view.year = r.years; b.view.hour = r.hour; b.view.isFullMoon = r.isFullMoon; b.view.isBloodMoon = r.isBloodMoon; b.view.age = r.age; b.view.ages = r.ages; b.view.plan = r.plan; b.view.laws = r.laws; b.view.history = r.history; b.view.driven = r.driven; b.view.canUndo = !r.undone.isEmpty
                b.view.undoName = r.undoName; b.view.redoName = r.redoName
                for key in b.view.counts.keys where counts[key] == nil && Lore.species[key] != nil && (b.view.counts[key] ?? 0) > 0 {
                    tales.announce(Happening(year: r.years, text: "The last \(Words.species(key)) is gone.", colour: 0xD9574A, place: nil, section: .places, subject: nil))
                }
                if !tales.headlines.isEmpty {
                    b.view.headlineCount += tales.headlines.count
                    b.view.headlines.append(contentsOf: tales.headlines)
                    if b.view.headlines.count > 3 { b.view.headlines.removeFirst(b.view.headlines.count - 3) }
                    tales.headlines.removeAll(keepingCapacity: true)
                }
                b.view.skyHour = r.skyHour; b.view.isNight = r.isNight
                if b.look == r.watched { b.view.page = page }
                if let h = b.hover, h.at == m.hover?.at, h.hit == m.hover?.hit, h.from == m.hover?.from, h.power == m.hover?.power, h.value?.isOn == m.hover?.value?.isOn {
                    b.view.foretold = foretold; b.view.hoverFact = fact
                }
                b.chosen.removeAll { r.souls[$0] == nil }; b.view.chosen = b.chosen; b.view.list = list; b.view.zones = zones; b.view.marks = marks
                b.view.prayers = prayers
                // Put away while this step was running.
                for i in prayers.indices where b.ignored.contains(prayers[i].id) { b.view.prayers[i].isIgnored = true }
                b.view.layer = m.layer; b.view.hasKingdoms = !r.part(StatesDomain.self).all(.kingdom).isEmpty
                b.view.switches = switches; b.view.chosenPlaces = places; b.view.setups = setups
                b.view.wind = SIMD2(cos(angle), sin(angle) * 0.6)
                b.view.origin = r.land.origin; b.view.width = r.land.width; b.view.counts = counts
                if dt > 0, r.frames % 296 == 0 || isNew && b.view.sampleYears.isEmpty { b.view.sample(counts, at: r.years) }
            }
        }
        if isNew || beats % 60 == 0 || m.wantsSave || (dt == 0 && edited) {
            let ground = r.land.picture(calendar: Season.colours(year: r.years, enabled: r.hasSeasons))
            mail.withLockUnchecked { $0.view.ground = ground }
        }
        beats += 1
        if said != nil || failure != nil || saved != nil { mail.withLockUnchecked { b in
            if let said { b.view.said = said; b.view.reply += 1 }
            if let failure, !m.wantsSave || b.saveID == m.saveID { b.view.failure = failure; b.view.error += 1 }
            if let saved, b.saveID == m.saveID { b.saved = saved } } }
        r.part(LifeDomain.self).drawGiants(r, whole: whole)
        return r.news }
}

extension Land {
    /// The land from far above, 0xRRGGBB in rows.
    public func picture(calendar: SIMD3<Float> = .zero) -> [UInt32] {
        if calendar == .zero { return tiles.map(\.colour) }
        return tiles.map { $0.mapColour(calendar) }
    }
}
extension Tile {
    /// The same pool, ice or snow as on the ground, over the underlying tile.
    var surfaceColour: UInt32? {
        if hasPool { return isIce ? 0xCFE6EE : soil == .deep ? 0x24466F : soil == .ocean ? 0x2F5E8E : 0x4C8DB4 }
        if snowDepth > 0 { return GroundLook.mix(dryColour, 0xE4EDF0, Float(snowDepth) / 15) }
        return nil
    }
    var colour: UInt32 {
        if fire > 40 { return 0xF08A2E }
        return surfaceColour ?? dryColour
    }
    /// The save thumbnail has one sample per tile, so use the mean coverage of a
    /// drift here. All camera zooms use the actual contour in Ground.metal.
    func mapColour(_ calendar: SIMD3<Float>) -> UInt32 {
        guard !hasPool, fire == 0, cover == .none, soil != .sand, !soil.isSea,
              biome.warmth < 10, biome != .coolantFen else { return colour }
        var base = dryColour
        if biome.turns {
            let tree = growth == .tree
            if calendar.y > 0 { base = GroundLook.mix(base, tree ? 0xDF8224 : 0xD39235, calendar.y * (tree ? 0.87 : 0.4)) }
            if calendar.z > 0 { base = GroundLook.mix(base, tree ? 0xF7B6C4 : 0x9EDB55, calendar.z * (tree ? 0.18 : 0.24)) }
        }
        let drift = max(0, calendar.x - 0.18) * (soil == .summit || soil == .mountain ? 1 : 0.79)
        let snow = max(Float(snowDepth) / 15, drift)
        return snow > 0 ? GroundLook.mix(base, 0xE4EDF0, snow) : base
    }
    private var dryColour: UInt32 {
        switch cover { case .solder: return 0xF0A040; case .slag: return 0x4A4346; case .etchant: return 0x9BE05A; case .etched: return 0x7F8A5C; case .bitrot: return 0xC04FB8; case .saltsand: return 0xE6DCC0; case .road: return 0x6E6A66; case .field: return 0xB99B4B
            case .tangle: return 0xB4553C; case .slumber: return 0x5C7F8C; case .vines: return 0xD98A36; case .tracks: return 0x7C8796
            case .none, .parcel, .clock, .squeaker, .bath, .wick, .rockets: break; case .gliderUp: return 0x79D9A0; case .gliderDown: return 0xE58FC0
            case .wallStone, .wallGrumbling: return 0x8D8A86; case .wallPlank: return 0x8A6440; case .wallHedge: return 0x3F7A42; case .wallBrass: return 0xC79A46; case .wallIce: return 0xBFE4F0; case .wallGlass: return 0xA9CFD6; case .wallLight: return 0xF6EFC0 }
        if isBuilt { return 0x9C9488 }
        if soil.isSea { return 0xD9CB9A }
        if char > 120 { return 0x3B3634 }
        if growth == .tree { return 0x3F7444 }
        switch soil { case .summit: return 0xDAD8D4; case .mountain: return 0x8A857F; case .sand: return 0xDCC58C; case .hills: return Tile.mix(ground, 0x8A7A5C); default: return ground } }
    private var ground: UInt32 { switch biome { case .none: 0x8C7A58; case .meadow: 0x79A652; case .mosswood: 0x4F7D4B; case .blossom: 0xD8A0B4; case .reedmarsh: 0x7F8F55; case .cableJungle: 0x3F7F6A; case .coolantFen: 0x5BA8A6; case .emberfield: 0x8F4A3A; case .fanDunes: 0xD9BA7A; case .toadstool: 0x9A6A8C; case .glasswood: 0x93BDB7; case .frostrack: 0xBFD3DC; case .cloudbed: 0xDDE3EC; case .clockOrchard: 0xB08B4A; case .lanternHollow: 0x6A5A7E; case .nightGarden: 0x4A4A78; case .carcosa: 0xC9B23E; case .abyssShore: 0x37606B; case .rustland: 0xA5613C
        case .drywire: 0xB79A66; case .copperleaf: 0xB4774A; case .sweetworks: 0xE59CC0; case .clovehill: 0xA7B06A; case .brightgrove: 0xA9CC5C; case .oldServers: 0x77808C; case .portfield: 0x5C74A8; case .luckyfield: 0x57B062 } }
    private static func mix(_ a: UInt32, _ b: UInt32) -> UInt32 { (a >> 1 & 0x7F7F7F) + (b >> 1 & 0x7F7F7F) }
}
