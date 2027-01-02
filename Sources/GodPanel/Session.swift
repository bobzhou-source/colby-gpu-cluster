import CoreGraphics
import Foundation
import GodWorld
import Observation
import simd
import VoxelEngine
import WorldSim

/// What of the scene lies under the pointer.
public struct Spot: Sendable, Equatable { public var ground: SIMD2<Float>, seat: Usher.Seat?, reach: Float
    public var height: Float
    var body: CrowdBody?, feet: SIMD3<Float>?, loose: Subject?
    var cloud: Ref?, shadow = false
    public init(ground: SIMD2<Float>, seat: Usher.Seat? = nil, reach: Float = 0, height: Float = 0) {
        (self.ground, self.seat, self.reach, self.height) = (ground, seat, reach, height)
    }
}
/// One camera for both directions. A submitted frame can be a whole pan ahead of the drawable on screen.
public struct GodPicture: Sendable {
    public private(set) var camera: Camera?
    public private(set) var time: Double = 0
    public init() {}
    public mutating func presented(_ lens: Camera, at tick: Double) {
        guard tick >= time else { return }
        camera = lens; time = tick
    }
    public func project(_ p: SIMD3<Float>) -> CGPoint? {
        guard let c = camera else { return nil }
        return CGPoint(x: (250 + CGFloat(p.x - p.y) * 5.5) * c.scale + c.translation.width,
                       y: (30 + CGFloat(p.x + p.y) * 3.4 - CGFloat(p.z) * 5.5) * c.scale + c.translation.height)
    }
    public func spot(_ location: CGPoint, query: any WorldQuery, land: Land, rig: (UInt32) -> Spot? = { _ in nil }) -> Spot? {
        guard let c = camera else { return nil }
        // AppKit and the lens speak points. Only the depth lookup converts them to device pixels.
        let x = ((location.x - c.translation.width) / c.scale - 250) / 5.5
        let y = (location.y - c.translation.height) / c.scale - 30
        func ground(_ z: Float) -> SIMD2<Float> {
            let sum = (y + CGFloat(z) * 5.5) / 3.4
            return [Float((sum + x) / 2), Float((sum - x) / 2)]
        }
        let hit = query.pick(location, camera: c), actor = hit.flatMap { rig($0.tag) }
        // A wing identifies its owner but does not change where a brush lands.
        let depth = actor == nil ? hit?.position.z : nil
        var z = depth ?? 0
        // During motion the published depth buffer may already belong to the next frame.
        // Water isn't a solid: do not stop at the lake bed.
        for _ in 0..<4 {
            let p = ground(z)
            var height = depth ?? query.support(SIMD3(p, 4)).z
            if let i = land.index(p), land[i].water >= 8 {
                let t = land[i]
                height = max(height, Float(t.rise) * 0.25 + Float(t.water) * (0.75 / 255))
            }
            guard height.isFinite, height != z else { break }
            z = height
        }
        let p = ground(z)
        let cloud = (query as? any CloudQuery)?.cloud(above: SIMD3(p, z), zoom: Float(c.scale))
        guard land.index(p) != nil || actor != nil || cloud?.shadow == false else { return nil }
        var spot = Spot(ground: p, seat: actor?.seat, height: z)
        if let cloud { spot.cloud = Ref(truncatingIfNeeded: cloud.id); spot.shadow = cloud.shadow }
        if let actor { spot.feet = SIMD3(actor.ground, actor.height) }
        return spot
    }
}

/// How a God Box begins.
public enum GodStart: Sendable { case city(WorldPlan), world(WorldPlan), kept(KeptWorld, city: Data?, world: Data) }

/// What the app does for the panel, which knows nothing of the city, the camera or windows.
@MainActor public struct GodHost {
    public var spot: (CGPoint) -> Spot? = { _ in nil }
    /// Where a place in the world is on screen now.
    public var project: (SIMD3<Float>) -> CGPoint? = { _ in nil }
    public var pan: (CGSize) -> Void = { _ in }, zoom: (CGFloat) -> Void = { _ in }
    public var fit: () -> Void = {}
    public var fly: (SIMD2<Float>) -> Void = { _ in }
    /// The middle of what is on screen.
    public var middle: () -> SIMD2<Float>? = { nil }
    public var framing: () -> KeptWorld.Camera? = { nil }
    public var crowd: (((Int, CrowdBody, SIMD3<Float>) -> Void) -> Void)?
    /// Full-sized actors don't have crowd costumes. Test their visible parts on loop release.
    public var rigs: ((_ contains: (SIMD3<Float>) -> Bool) -> [Usher.Seat])?
    /// The city's own powers, which act on buildings and never pass the desk.
    public var cityPowers: [Power] = [], cityDeed: (String, CGPoint?) -> Void = { _, _ in }, cityState: () -> String? = { nil }
    /// What a saved world needs to put up the same city again.
    public var city: () -> Data? = { nil }
    public var photograph: (@escaping @MainActor @Sendable (CGImage?) -> Void) -> Void = { $0(nil) }
    public var start: (GodStart) -> Void = { _ in }, leave: () -> Void = {}
    /// Into a window of its own, or back. Nil: there is no such thing here.
    public var enlarge: (() -> Void)?
    public init() {}
}

/// Keys as the scene's surface reports them.
public struct Key: Equatable, Sendable { public enum Code: Equatable, Sendable { case char(Character), left, right, up, down, escape, enter, tab, space, delete }
    public var code: Code, shift = false, control = false, option = false, command = false
    public init(_ code: Code, shift: Bool = false, control: Bool = false, option: Bool = false, command: Bool = false) { (self.code, self.shift, self.control, self.option, self.command) = (code, shift, control, option, command) } }

public enum BookTab: String, CaseIterable, Sendable {
    case story = "Story", who = "Lists", numbers = "Numbers", rules = "Rules"
    case ages = "Ages", album = "Album", worlds = "Worlds", newWorld = "New world"

    var room: GodSession.Room {
        switch self {
        case .story: .chronicle
        case .who: .list
        case .numbers: .graphs
        case .rules: .laws
        case .ages: .ages
        case .album: .album
        case .worlds: .shelf
        case .newWorld: .maker
        }
    }
}

/// One god at one desk: what is in the hand, what is being looked at, and what the windows show of it. A new world has a new one.
@MainActor @Observable public final class GodSession {
    public enum Room: Hashable, Sendable {
        case page, list, chronicle, graphs, laws, ages, album, shelf, maker, hatch, basket, keys
        var bookTab: BookTab? {
            switch self {
            case .keys: .worlds
            case .hatch: .rules
            case .page, .basket: nil
            default: BookTab.allCases.first { $0.room == self }
            }
        }
    }
    public enum Tool: Sendable, Equatable { case hand, loop }

    public let desk: Desk, usher: Usher, powers: [Power], shelf: Shelf
    /// Which of the player's worlds this is; the shelf replaces it when it is saved again.
    public private(set) var kept: UUID?
    @ObservationIgnored public var host: GodHost
    /// When present the capture harness, not the wall-clock task, owns the desk ticks.
    @ObservationIgnored public var deskPass: ((String) -> Void)?
    @ObservationIgnored let store: UserDefaults?

    // MARK: State

    // In the hand.
    public private(set) var power: Power?
    public private(set) var tool = Tool.hand
    /// A brush picked with an empty hand is the starting brush for unconfigured families.
    @ObservationIgnored private var startingBrush = Brush()
    public var brush = Brush() {
        didSet {
            if power == nil { startingBrush = brush }
            else if oldValue != brush { saveTool() }
        }
    }
    public var amount = 1 { didSet { if oldValue != amount { saveTool() } } }
    @ObservationIgnored private var settings: [String: [Int]] = [:]
    @ObservationIgnored private var restoring = false
    func amount(for p: Power) -> Int? {
        guard p.takesAmount else { return nil }
        return settings[family(of: p)?.id ?? p.id]?.last ?? 1
    }
    private func saveTool() {
        guard !restoring, let p = power else { return }
        let id = family(of: p)?.id ?? p.id
        settings[id] = [brush.radius, Brush.Shape.allCases.firstIndex(of: brush.shape)!, amount]
        store?.set(settings, forKey: "godBox.settings")
    }
    private func restoreTool(_ p: Power) {
        restoring = true; defer { restoring = false }
        let saved = settings[family(of: p)?.id ?? p.id]
        if let b = saved, b.count == 3, Brush.Shape.allCases.indices.contains(b[1]) {
            brush = Brush(radius: min(Self.widest, max(0, b[0])), shape: Brush.Shape.allCases[b[1]])
            amount = min(200, max(1, b[2]))
        } else { brush = startingBrush; amount = 1 }
    }
    /// What every basket was filled with, by power.
    private(set) var baskets: [String: [String: Value]] = [:]
    /// The first of two was picked, and where.
    private(set) var first: SIMD2<Float>?
    /// Switches that are on without being laws.
    private(set) var lasting: Set<String> = []
    // On the ground, for the picture over the scene.
    private(set) var pointer: SIMD2<Float>?
    private(set) var pointerAt: CGPoint?
    private(set) var loop: [SIMD2<Float>] = []
    private(set) var trace: [CGPoint] = []
    private(set) var loopCount = 0
    @ObservationIgnored private var counted = 0
    private(set) var pull: (from: SIMD2<Float>, to: SIMD2<Float>)?
    private(set) var held: Float = 0

    // Open.
    public var tab: PowerTab? { didSet { if tab != nil { isSearching = false }; if tab != oldValue { candidate = nil; choosing = nil } } }
    private(set) var candidate: Power?
    private(set) var variants: [String: String] = [:]
    private(set) var choosing: PowerFamily? { didSet { typed = ""; gridChoice = choosing.map(variant) } }
    // The picker sets the stride when it lays out, so arrows follow the displayed rows.
    @ObservationIgnored var gridColumns = 5
    static func gridOrder(_ f: PowerFamily) -> [String] {
        guard f.members.contains("hand.spawn.hazmat") else { return f.members }
        return f.members.filter { Families.cityCrew[$0] != nil } + f.members.filter { Families.cityCrew[$0] == nil }
    }
    private static let aliases = [
        "hand.spawn.human": "townsfolk civilian human citizens villager", "hand.spawn.worker": "technician worker mechanic",
        "hand.spawn.rifle": "soldiers rifle guards squad", "hand.spawn.heavy": "heavy soldiers",
        "hand.spawn.hazmat": "hazmat crew hazmat workers", "hand.spawn.medic": "medics doctors ambulance paramedic",
        "hand.spawn.firefighter": "firefighters fire crew", "hand.spawn.zombie": "zombies outbreak horde",
        "hand.spawn.kaiju": "godzilla", "hand.spawn.saucer": "flying saucer ufo", "hand.spawn.deepOne": "cthulhu",
        "hand.heal": "heal ambulance rescue", "hand.revive": "revive ambulance rescue", "towns.repair": "rebuild repair",
        "states.peace": "peace", "states.war": "war", "sky.clear": "sun sunshine", "sky.thundercloud": "storm thunderstorm",
        "hand.stork": "child baby birth couple",
        "land.fire": "fire", "ruin.meteor": "meteor", "sky.rain": "rain", "sky.snow": "snow"
    ]
    private static let keywords = aliases.mapValues { $0.split(separator: " ") }
    private static func matches(_ p: Power, _ text: String) -> Bool {
        if p.name.localizedStandardContains(text) || aliases[p.id]?.localizedStandardContains(text) == true { return true }
        return p.id.hasPrefix("hand.spawn.") && p.id.dropFirst(11).localizedStandardContains(text)
    }
    private(set) var gridChoice: Power?
    private(set) var typed = ""
    var gridName: String { gridChoice.map(Families.short) ?? "No match" }
    func showGrid(_ f: PowerFamily) { choosing = choosing?.id == f.id ? nil : f }
    /// Resolve either caption actually shown on the tray, including narrow windows.
    public func openDrawer(named name: String) -> Bool {
        guard let f = families.first(where: {
            !$0.single && ($0.name.caseInsensitiveCompare(name) == .orderedSame || NamedPicture.compact($0.name).caseInsensitiveCompare(name) == .orderedSame)
        }) else { return false }
        if room != nil { close() }
        tab = f.tab
        choosing = f
        return true
    }
    func pointTo(_ p: Power) { gridChoice = p; typed = "" }
    func choose(_ p: Power) {
        if power?.id == p.id { choosing = nil; tab = nil } else { take(p) }
    }
    private func gridKey(_ k: Key.Code, in f: PowerFamily) -> Bool {
        let order = Self.gridOrder(f), total = order.count, current = gridChoice.flatMap { order.firstIndex(of: $0.id) } ?? 0
        switch k {
        case .left, .right, .up, .down:
            let by: Int
            switch k {
            case .left: by = -1
            case .right: by = 1
            case .up: by = -gridColumns
            default: by = gridColumns
            }
            let i = (current + by % total + total) % total
            if let p = power(named: order[i]) { pointTo(p) }
            return true
        case .enter: if let p = gridChoice { choose(p) }; return true
        case .escape: choosing = nil; return true
        case .char("/"): search(); return true
        case .delete: if !typed.isEmpty { typed.removeLast() }
        case .space: typed.append(" ")
        case let .char(c): if typed.count < 32 { typed.append(c) }
        default: return false
        }
        let all = members(f)
        gridChoice = typed.isEmpty ? variant(f) : all.first { $0.name.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil } ?? all.first { Self.matches($0, typed) }
        return true
    }
    var query = "" { didSet {
        if oldValue != query {
            catalogue = false; candidate = nil; searchTab = nil
            places = Find.matches(query.trimmingCharacters(in: .whitespaces), in: self)
        }
    } }
    private(set) var places: [Find] = []
    var catalogue = false
    var searchTab: String? { didSet { candidate = nil } }
    var isSearching = false { didSet { if oldValue != isSearching { candidate = nil; choosing = nil } } }
    var browsing: Bool { tab != nil || isSearching }
    private var searchOrigin: (String, String?, Bool)?
    private(set) var sourceSetup: Int?
    var canChange: Bool { searchOrigin != nil || tab == nil || power.flatMap(family(of:))?.tab != tab }
    func change() {
        guard let power else { return }
        if let (text, filter, all) = searchOrigin {
            search(); query = text; searchTab = filter; catalogue = all
        } else {
            tab = family(of: power)?.tab ?? power.tab
        }
        candidate = power
    }
    func browse(_ next: PowerTab) {
        if room != nil { close() }
        tab = tab == next ? nil : next
    }
    func chooseResult() {
        if let candidate { take(candidate); return }
        let best = results.first
        if let match = firstPlace(before: best) { match.go(self) }
        else if let best { take(best) }
    }
    func firstPlace(before power: Power?) -> Find? {
        guard searchTab == nil, let first = places.first else { return nil }
        guard let power else { return first }
        return Find.rank(first.name, query) < Find.rank(power.name, query) ? first : nil
    }
    func showCatalogue() { query = ""; searchTab = nil; catalogue = true; candidate = nil }
    private func selectPower(_ by: Int) {
        if !browsing { tab = power.flatMap(family(of:))?.tab ?? .land }
        let choices = isSearching ? results : strip(tab!).map(variant)
        guard !choices.isEmpty else { return }
        let i = (candidate ?? power).flatMap(choices.firstIndex(of:)) ?? (by < 0 ? 0 : -1)
        candidate = choices[(i + by + choices.count) % choices.count]; isHidden = false
    }
    public private(set) var room: Room? { didSet { if room != oldValue { confirmation = nil } } }
    var confirmation: DeskConfirmation?
    private(set) var lastBook: BookTab = .story
    var bookDetail: String?
    var bookQuery = ""
    public var book: BookTab? {
        get { room?.bookTab }
        set { if let newValue { visit(newValue.room) } else if book != nil { close() } }
    }
    func openBook() { book = lastBook }
    private(set) var trail: [Subject] = []
    private(set) var pageTab = ""
    private var cardPath: [String] = []
    public var isHidden = false
    private(set) var showReturn = false
    @ObservationIgnored private var returnUntil = 0.0
    private(set) var news: [Happening] = []
    @ObservationIgnored private var readTime = 0.0
    var showNews = true {
        didSet {
            store?.set(showNews, forKey: "godBox.showNews")
            if !showNews { news.removeAll(); readTime = 0; quick.stop = nil }
        }
    }
    var showPrayers = true { didSet { store?.set(showPrayers, forKey: "godBox.showPrayers") } }
    var mapSigns = false
    private var canRead: Bool {
        !acting && !isHidden && !hasWheel && room == nil && view.driven.isEmpty && !browsing && choosing == nil
            && retrySave == nil && confirmation == nil && !mapSigns && !(showsMap && layer == .kingdoms && !view.hasKingdoms)
            && !(showsMap && playSize.height < 430 && !slots.isEmpty)
    }
    /// With a power in hand only the plate that was there before stays, or the one that asks for it.
    var prayer: PrayerSight? {
        guard showPrayers && canRead else { return nil }
        return view.prayers.first { $0.isCalling && !$0.isIgnored && (power == nil || power?.id == $0.power || lastPrayer == $0.id) }
    }
    var headline: Happening? { showNews && !news.isEmpty && canRead && prayer == nil ? news.first : nil }
    @ObservationIgnored var readingPrayer: Ref?
    @ObservationIgnored private var lastPrayer: Ref?
    @ObservationIgnored private var prayerTime = 0.0
    func dismiss(_ request: PrayerSight) {
        desk.ignorePrayer(request.id)
        quick.stop = nil
        refresh()
    }
    func visitPrayer(_ request: PrayerSight) {
        if book != nil { close() }
        go(to: request.place)
    }
    func suggestion(_ request: PrayerSight) -> Power? {
        guard let id = request.power, let p = power(named: id), p.use != .instant, p.use != .toggle else { return nil }
        return p
    }
    func prepare(_ request: PrayerSight) {
        guard let p = suggestion(request) else { return }
        if book != nil { visitPrayer(request) }
        if power?.id != p.id { take(p) }
    }
    private func offer(_ h: Happening) {
        if let i = news.firstIndex(where: { $0.section == h.section && ($0.text == h.text || ($0.place != nil && $0.place == h.place && $0.section == .disasters)) }) {
            news[i] = h
        } else {
            if news.count == 3 { news.remove(at: 1) }
            news.append(h)
        }
    }
    func readHeadline() {
        guard let h = news.first else { return }
        news.removeFirst(); readTime = 0; quick.stop = nil; h.visit(in: self)
    }
    public var showsMap = false { didSet { if !showsMap { mapSigns = false; if layer != .none { show(.none) } } } }
    var mapGroup: Int? { MapPlate.groups.firstIndex { $0.layers.contains(layer) } }
    private(set) var lastLayers: [Int: Layer] = [:]
    @ObservationIgnored var panelRects: [CGRect] = []
    var cardRelation: Subject?
    @ObservationIgnored var labelHits: [(rect: CGRect, group: Ref)] = []
    private(set) var recent: [String] = []
    private(set) var slots: [Int: String] = [:]
    public private(set) var layer = Layer.none
    var listed = Layer.beings
    var marksShown: Set<Mark.Kind> = [.name, .battle, .favourite]
    var chronicleFilter: String?
    var lawFilter: String?
    var advancedFilter: String?
    var comparing: [Subject] = []
    private(set) var compared: [Subject: Page] = [:]
    private(set) var following = false

    // From the desk.
    public private(set) var view = Desk.View()
    /// Only the offscreen renderer may stage a notice, never the desk or the saved game.
    @_spi(Capture) public func capturePrayer(_ request: PrayerSight) {
        precondition(store == nil)
        view.prayers = [request]
    }
    public private(set) var said: String?
    public private(set) var saidAt = Date.distantPast
    private(set) var worlds: [KeptWorld] = []
    public private(set) var isSaving = false
    public var autosaveMinutes = 5 { didSet { store?.set(autosaveMinutes, forKey: "godBox.autosaveMinutes") } }
    var note: String?
    private(set) var backup: KeptWorld?
    private(set) var retrySave: (() -> Void)?
    private var openedWorld: KeptWorld?
    @ObservationIgnored private var away: (year: Double, counts: [String: Int])?
    @ObservationIgnored private var recoveryValley = false
    var life = Lifetime()
    private(set) var readings = 0

    @ObservationIgnored private var painter = Painter()
    private var gesture = Gesture.none
    var acting: Bool { if case .none = gesture { return false }; return true }
    @ObservationIgnored private var painting: (spot: Spot, since: Double, next: Double)?
    @ObservationIgnored private var pressed: Set<Move> = []
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var beat = 0
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var shiftHeld = false
    @ObservationIgnored private var lastSeat: Usher.Seat?
    @ObservationIgnored private var lastAutosave = 0.0
    @ObservationIgnored private var before = 1.0
    @ObservationIgnored private var flight: Subject?
    @ObservationIgnored private var lastAim = SIMD2<Float>.zero
    @ObservationIgnored private var changed = false
    @ObservationIgnored private var pending: (KeptWorld, isAuto: Bool, copyOf: String?)?
    @ObservationIgnored private var saveAgain = false
    @ObservationIgnored private var after: (() -> Void)?
    /// What was to happen next when the world could not be kept. The player decides.
    private var stuck: (() -> Void)?
    /// How much was done in all worlds before this one.
    @ObservationIgnored private var usedBefore = 0
    @ObservationIgnored private var waited = 0.0
    private enum Gesture { case none, press(CGPoint, Spot?), pan(CGPoint), carry, paint, loop, sling(Spot), pair(CGPoint), inspect(Spot?) }
    private(set) var grip: Spot?
    @ObservationIgnored var playSize = CGSize(width: 460, height: 390)
    var wheel: ActionWheel? {
        didSet {
            if oldValue == nil, wheel != nil {
                pointerAt = nil; pointer = nil; usher.hover(nil); releaseKeys()
                quick.look &+= 1
            }
            if oldValue?.subject != wheel?.subject {
                if case let .being(id)? = wheel?.subject { usher.track(id) } else { usher.track(nil) }
            }
        }
    }
    public var hasWheel: Bool { wheel != nil }
    let quick = QuickHands()
    var draggedPower: Power? {
        get { quick.power }
        set { quick.power = newValue }
    }
    var giving: Subject?
    func lift(_ subject: Subject, at p: SIMD2<Float>, chosen: [BodyID]) {
        drop(); shut(); tab = nil; following = false
        var s = Stroke("hand.lift", at: p, hit: subject); s.chosen = chosen
        gesture = .carry; grip = Spot(ground: p); changed = true; life.used += 1
        usher.hand(s); say("Click to drop.")
    }
    func beginPair(_ power: Power, at p: SIMD2<Float>, from subject: Subject) {
        drop(); shut(); tab = nil; choose(power); first = p
        usher.hand(Stroke(power.id, at: p, hit: subject), part: .first)
    }
    @ObservationIgnored private var motion: (at: SIMD2<Float>, time: Double, velocity: SIMD2<Float>)?
    private func moveGrip(_ p: SIMD2<Float>) {
        let now = ProcessInfo.processInfo.systemUptime
        var v = SIMD2<Float>.zero
        if let m = motion {
            let d = p - m.at, speed = simd_length(d) / Float(max(now - m.time, 1 / 60.0))
            if speed > 5 { v = simd_normalize(d) * min(10, (speed - 5) * 0.25) }
        }
        motion = (p, now, v)
    }
    var momentum: SIMD2<Float> {
        guard let m = motion, ProcessInfo.processInfo.systemUptime - m.time < 0.1 else { return .zero }
        return m.velocity
    }
    private func carry(_ spot: Spot?, last: Bool = false, cancel: Bool = false) {
        guard let p = spot?.ground ?? motion?.at ?? grip?.ground else { return }
        if !last { moveGrip(p) }
        var s = Stroke("hand.lift", at: p, isFirst: false); s.isLast = last
        s.pull = cancel ? .zero : momentum
        if last { grip = nil; motion = nil }
        usher.hand(s)
    }
    private enum Move { case left, right, up, down }

    public init(desk: Desk, host: GodHost = .init(), powers: [Power] = Realm.powers, shelf: Shelf = .usual, store: UserDefaults? = .standard, kept: UUID? = nil) {
        (self.desk, self.host, self.shelf, self.store, self.kept) = (desk, host, shelf, store, kept); usher = Usher(desk: desk); self.powers = Families.single(powers) + host.cityPowers
        recent = store?.stringArray(forKey: "godBox.recent") ?? []
        readings = store?.integer(forKey: "godBox.readings") ?? 0
        showNews = store?.object(forKey: "godBox.showNews") as? Bool ?? true
        showPrayers = store?.object(forKey: "godBox.showPrayers") as? Bool ?? true
        autosaveMinutes = store?.object(forKey: "godBox.autosaveMinutes") as? Int ?? 5
        for (k, v) in store?.dictionary(forKey: "godBox.slots") as? [String: String] ?? [:] { if let n = Int(k) { slots[n] = v } }
        settings = store?.dictionary(forKey: "godBox.settings") as? [String: [Int]] ?? [:]
        variants = store?.dictionary(forKey: "godBox.variants") as? [String: String] ?? [:]
        if let m = store?.stringArray(forKey: "godBox.marks") { marksShown = Set(m.compactMap(Mark.Kind.init)) }
        life = store?.data(forKey: "godBox.life").flatMap { try? JSONDecoder().decode(Lifetime.self, from: $0) } ?? Lifetime()
        usedBefore = life.used
        if kept != nil { refreshWorlds() }
    }
    static let widest = 15

    // MARK: Powers

    /// Every button of the strip, in its fixed place.
    @ObservationIgnored private(set) lazy var families = Families.all(powers)
    /// A power's original catalogue tab is not necessarily where the player can find it.
    @ObservationIgnored private lazy var destinations: [String: String] = {
        var result = Families.elsewhere
        for family in families {
            for id in family.members { result[id] = family.tab.trayName }
        }
        return result
    }()
    func destination(_ power: Power) -> String { destinations[power.id] ?? power.tab.trayName }
    @ObservationIgnored private lazy var byID = Dictionary(uniqueKeysWithValues: powers.map { ($0.id, $0) })
    var tabs: [PowerTab] { [.land, .nature, .life, .peoples, .ruin, .gifts, .chosen, .world].filter { t in t == .chosen || families.contains { $0.tab == t } } }
    var isAnybodyChosen: Bool { !view.chosen.isEmpty || chosenBeing != nil }
    /// The being whose strip or page is open.
    var chosenBeing: BodyID? { if case let .being(id)? = subject { id } else { nil } }
    /// A family's own picture and name: whichever of its members was last used.
    func variant(_ f: PowerFamily) -> Power {
        if let id = variants[f.id], f.members.contains(id), let p = byID[id] { return p }
        return byID[f.members[0]]!
    }
    func members(_ f: PowerFamily) -> [Power] { f.members.compactMap(power(named:)) }
    func family(of p: Power) -> PowerFamily? { Families.family(of: p.id, in: families) }
    func strip(_ t: PowerTab) -> [PowerFamily] { families.filter { $0.tab == t } }
    private var countedSearch: (amount: Int, name: String)? {
        guard query.first?.isNumber == true else { return nil }
        let parts = query.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.count == 2, let n = Int(parts[0]), (1...200).contains(n) else { return nil }
        return (n, String(parts[1]))
    }
    var hits: [Power] {
        if catalogue { return powers }
        if let countedSearch {
            let choices = found(countedSearch.name).filter(\.takesAmount)
            if !choices.isEmpty { return choices }
        }
        return found(query)
    }
    static let stripLimit = 16
    var results: [Power] { suggestions(matching(hits)) }
    func suggestions(_ matches: [Power]) -> [Power] {
        guard matches.count > Self.stripLimit else { return matches }
        var shown = Array(matches.prefix(Self.stripLimit))
        if let power, searchOrigin != nil, !shown.contains(power), matches.contains(power) {
            shown[Self.stripLimit - 1] = power
        }
        return shown
    }
    /// Broad searches offer every match by family, including powers normally reached through a room.
    func searchGroups(_ matches: [Power]) -> [String: [PowerFamily]] {
        let ids = Set(matches.map(\.id))
        var groups: [String: [PowerFamily]] = [:]
        for f in families {
            let members = f.members.filter(ids.contains)
            if !members.isEmpty {
                groups[f.tab.trayName, default: []].append(PowerFamily(id: f.id, tab: f.tab, name: f.name, line: f.line, members: members))
            }
        }
        let other = Dictionary(grouping: matches.filter { Families.elsewhere[$0.id] != nil }) { Families.elsewhere[$0.id]! }
        for name in other.keys.sorted() {
            groups[name] = [PowerFamily(id: name, tab: .world, name: name, line: "", members: other[name]!.map(\.id))]
        }
        return groups
    }
    func matching(_ hits: [Power]) -> [Power] {
        guard let searchTab else { return hits }
        let matches = hits.filter { destination($0) == searchTab }
        return matches.isEmpty ? hits : matches
    }
    private static let starters = ["land.soil", "sky.rain", "hand.spawn.human", "towns.found", "ruin.thumper", "hand.heal", "hand.magnet", "city.heal"]
    private func startingPowers() -> [Power] {
        var result = Array(recent.lazy.compactMap { self.power(named: $0) }.prefix(8))
        var seen = Set(result.map(destination))
        for id in Self.starters where result.count < 8 {
            if let p = byID[id], seen.insert(destination(p)).inserted { result.append(p) }
        }
        return result
    }
    /// Exact names win, then city vocabulary, partial names and finally the hints.
    func found(_ q: String) -> [Power] {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return startingPowers() }
        let word = Substring(q.lowercased())
        func rank(_ p: Power) -> Int? {
            let rank = Find.rank(p.name, q)
            if rank == 0 { return 0 }
            if Families.short(p).caseInsensitiveCompare(q) == .orderedSame { return 1 }
            if Self.keywords[p.id]?.contains(word) == true { return 1 }
            if rank < 3 { return rank + 1 }
            if Self.matches(p, q) { return 4 }
            return p.group.localizedStandardContains(q) || p.hint.localizedStandardContains(q) ? 5 : nil
        }
        return powers.enumerated().compactMap { i, p in rank(p).map { ($0, i, p) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2) }
    func power(named id: String) -> Power? { byID[id] ?? Families.twins[id].flatMap { byID[$0] } }

    func opensChoices(_ family: PowerFamily) -> Bool {
        guard !family.single, variants[family.id] == nil else { return false }
        let p = variant(family)
        return family.isCreature || family.members.count > 5 || p.use == .instant || p.use == .toggle
    }
    /// One click on a family: the member last used, or a choice when nothing can be done without one.
    func take(_ f: PowerFamily) {
        let p = variant(f)
        if opensChoices(f) { showGrid(f); return }
        choosing = nil
        if power?.id == p.id { drop() } else { take(p) }
    }
    func selectSetup(_ i: Int) {
        sourceSetup = i
        desk.wield(Stroke("hand.world.kept", hit: .world, value: .text(String(i))))
    }
    /// Takes a power into the hand, or does it at once.
    public func take(_ p: Power) {
        if let f = family(of: p), !f.single, variants[f.id] != p.id {
            variants[f.id] = p.id; store?.set(variants, forKey: "godBox.variants")
        }
        choosing = nil
        if p.needsHold || (p.use != .instant && p.use != .toggle) {
            searchOrigin = isSearching ? (query, searchTab, catalogue) : nil
        }
        remember(p); tool = .hand; drop(keepsPower: true)
        let fromSearch = isSearching
        let count = fromSearch && p.takesAmount ? countedSearch?.amount : nil
        isSearching = false
        if room != nil { close() }
        tab = nil
        switch p.use {
        case .instant where p.needsHold: power = p
        case .instant: use(p)
        case .toggle: use(p); if lasting.remove(p.id) == nil { lasting.insert(p.id) }
        case .basket: power = p; restoreTool(p); visit(.basket)
        default: power = !fromSearch && power?.id == p.id ? nil : p; if power != nil { restoreTool(p) } }
        if let count { amount = count }
    }
    /// Is the switch on? A law of the same name knows better than the panel.
    func isOn(_ p: Power) -> Bool {
        if p.id == "sky.hold" { return view.ages.isHeld }
        if p.id.hasPrefix("tales.") { return view.switches.contains(String(p.id.dropFirst(6))) }
        return p.use == .toggle ? view.laws[p.id] ?? lasting.contains(p.id) : power?.id == p.id || host.cityPowers.contains(p) && host.cityState() == p.id }
    private func use(_ p: Power) { if p.id.hasPrefix("city.") { changed = true; host.cityDeed(p.id, nil); return }
        var s = Stroke(p.id, at: pointer ?? host.middle() ?? middle, brush: brush); s.isLast = true; s.amount = p.takesAmount ? amount : 1; s.hit = subject; s.value = p.use == .toggle ? .switched(!isOn(p)) : nil; desk.wield(s); life.used += 1 }
    private var middle: SIMD2<Float> { usher.land.origin + SIMD2(Float(usher.land.width), Float(usher.land.depth)) / 2 }
    private func remember(_ p: Power) { recent.removeAll { $0 == p.id }; recent.insert(p.id, at: 0); recent = Array(recent.prefix(12)); store?.set(recent, forKey: "godBox.recent") }
    /// Lays down what is in the hand.
    public func drop() { drop(keepsPower: false) }
    private func drop(keepsPower: Bool) {
        giving = nil
        if case .carry = gesture { carry(nil, last: true, cancel: true) }
        motion = nil; grip = nil
        if power?.id == "hand.magnet", let paint = painting, let power { send(power, paint.spot, at: pointerAt ?? .zero, first: false, last: true) }
        if !keepsPower { power = nil; if room == .basket { room = nil } }; if first != nil { first = nil; usher.forget() }; painting = nil; pull = nil; loop = []; trace = []; held = 0; gesture = .none; usher.hover(nil) }
    public func pick(_ t: Tool) { drop(); tool = tool == t ? .hand : t }
    func widen(_ by: Int) { brush.radius = min(Self.widest, max(0, brush.radius + by)) }
    /// Puts what is in the hand into a slot; with an empty hand the slot is cleared.
    static let pinOrder = [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]
    func keep(_ n: Int, _ p: Power? = nil) {
        guard let p = p ?? power else { unpin(n); return }
        if let old = slots.first(where: { $0.value == p.id })?.key { slots[old] = slots[n] }
        slots[n] = p.id; savePins(); say("\(p.name) is in slot \(n).")
    }
    func unpin(_ n: Int) { slots[n] = nil; savePins(); say("Slot \(n) is empty.") }
    private func savePins() { store?.set(Dictionary(uniqueKeysWithValues: slots.map { ("\($0.key)", $0.value) }), forKey: "godBox.slots") }
    public func say(_ text: String) { said = text; saidAt = .now }

    // MARK: Baskets
    var basketPage: Page? { power.flatMap { p in p.use == .basket ? Realm.setUp(p.id, .fields(baskets[p.id] ?? [:])) : nil } }
    /// Tiles of a board are put in and taken out; everything else is what was entered last.
    func fill(_ key: String, _ v: Value) { guard let p = power else { return }
        if case let .cell(_, id) = v { var all = baskets[p.id]?[key]?.list ?? []; if let i = all.firstIndex(of: id) { all.remove(at: i) } else { all.append(id) }; baskets[p.id, default: [:]][key] = .list(all) }
        else { baskets[p.id, default: [:]][key] = v } }
    func emptyBasket() { if let p = power { baskets[p.id] = nil } }
    func keepBasket(as name: String) { guard let p = power else { return }; changed = true; var f = baskets[p.id] ?? [:]; f["keep"] = .text(name); f["power"] = .text(p.id); desk.wield(Stroke("hand.keep", value: .fields(f))) }

    // MARK: The pointer

    func stroke(_ p: Power, _ spot: Spot, first: Bool = true, last: Bool = false) -> Stroke { var s = Stroke(p.id, at: spot.ground, brush: brush, isFirst: first)
        if s.brush.radius == 0 { s.brush.shape = .round }
        s.isLast = last; s.amount = p.takesAmount ? amount : 1; if p.use == .basket { s.value = .fields(baskets[p.id] ?? [:]) }; return s }
    private func send(_ p: Power, _ spot: Spot, at: CGPoint, first: Bool = true, last: Bool = false) {
        if p.id.hasPrefix("city.") { if first { changed = true; host.cityDeed(p.id, at) }; return }
        life.used += first ? 1 : 0
        if p.id == "hand.magnet" {
            var s = stroke(p, spot, first: first, last: last)
            if first { grip = spot; motion = nil }
            else if last { s.pull = momentum; grip = nil; motion = nil }
            else if motion?.at != spot.ground { moveGrip(spot.ground); s.pull = momentum }
            usher.hand(s, seat: first ? spot.seat : nil); return
        }
        let target = p.aim == .person
        usher.hand(stroke(p, spot, first: first, last: last), seat: spot.seat, reach: 0, singular: target) }

    /// Resolve against the drawn camera now, including a stationary mouse over a moving picture.
    func pointed(_ at: CGPoint, inspecting: Bool = false) -> Spot? {
        guard var spot = host.spot(at) else { return nil }
        // The crown is in front of the crowd; its shadow is underneath them.
        // Neither can be lifted or block a tool aimed at the land.
        if !inspecting && (power != nil || tool == .loop) || grip != nil || giving != nil { spot.cloud = nil }
        if spot.cloud != nil && !spot.shadow { spot.seat = nil; spot.feet = nil; return spot }
        let loose = inspecting || power == nil || power?.id == "hand.magnet" || power?.id == "hand.pack"
        if let crowd = host.crowd, grip == nil, loose || power?.aim == .person || power?.use == .pair || power?.id == "hand.flick" {
            if spot.seat == nil, let hit = Silhouette.pick(spot, crowd), loose || hit.body.kind != BodyKind.limb.rawValue {
                spot.seat = hit.seat; spot.feet = hit.feet; spot.body = hit.body
            }
        }
        if inspecting || power == nil, spot.seat == nil, grip == nil { spot.loose = desk.aim.loose(at: spot.ground, height: spot.height, slope: Silhouette.Ray.slope) }
        if spot.seat != nil || spot.loose != nil { spot.cloud = nil }
        return spot
    }
    public func down(_ at: CGPoint, shift: Bool = false, option: Bool = false, clicks: Int = 1) {
        guard confirmation == nil else { return }
        if wheel != nil { pressWheel(at); return }
        guard !acting || grip != nil else { return }
        if grip == nil, view.driven.isEmpty {
            if option { sample(at); return }
            if clicks == 2, power == nil, !shift, chooseKind(at) { return }
        }
        let spot = pointed(at); pointerAt = at; pointer = spot?.ground; lastSeat = spot?.seat
        if grip != nil { return }
        if let giving {
            guard let spot, let seat = spot.seat, let face = desk.aim.face(row: seat.row, generation: seat.generation), !face.dead else {
                say("Choose somebody living."); return
            }
            give(giving, to: .being(face.id), at: spot.ground); self.giving = nil; return
        }
        if !view.driven.isEmpty { act(.strike); return }
        if room == .basket { say("Choose Paint with it first."); return }
        if power == nil, shift || tool == .loop {
            quick.adds = shift
            quick.toggle = shift ? person(spot)?.id : nil
            gesture = .loop; trace = [at]; loop = spot.map { [$0.ground] } ?? []; loopCount = 0; counted = 0; return
        }
        guard let p = power else {
            gesture = .press(at, spot); return
        }
        guard let spot else { return }
        if p.needsHold { gesture = .paint; painting = (spot, clock, clock + 0.6); held = 0; return }
        if p.requiresPerson(second: first != nil), spot.seat == nil, view.chosen.isEmpty { return }
        switch p.use {
        case .pair: gesture = .pair(at)
            if first == nil { first = spot.ground; usher.hand(stroke(p, spot), seat: spot.seat, reach: spot.reach, part: .first) } else { finishPair(p, spot) }
        case .sling: gesture = .sling(spot); pull = (spot.ground, spot.ground)
        case .hold: gesture = .paint; held = 0; painting = (spot, clock, clock); send(p, spot, at: at)
        case .brush, .basket: gesture = .paint; painter = Painter(stride: max(1, brush.radius / 2)); painting = (spot, clock, clock + (shift ? 0.1 : 0.45)); _ = painter.press(spot.ground); send(p, spot, at: at)
        case .click: gesture = .paint; painting = (spot, clock, clock + (shift ? 0.1 : 0.45)); send(p, spot, at: at)
        case .instant, .toggle: break } }
    private func finishPair(_ p: Power, _ spot: Spot) {
        if p.requiresPerson(second: true), spot.seat == nil { return }
        usher.hand(stroke(p, spot, last: true), seat: spot.seat, reach: 0, part: .second); first = nil; life.used += 1 }
    public func drag(_ at: CGPoint) {
        if wheel != nil { pointWheel(at); return }
        pointerAt = at; let spot = pointed(at); pointer = spot?.ground
        switch gesture {
        case let .press(from, was): guard hypot(at.x - from.x, at.y - from.y) > 3 else { return }
            following = false
            if let was, was.seat != nil || was.loose != nil {
                gesture = .carry; grip = was; changed = true; life.used += 1
                usher.hand(Stroke("hand.lift", at: was.ground, hit: was.loose), seat: was.seat)
                carry(spot)
            } else {
                if let was, desk.aim.fixed(at: was.ground) { say("Fixed to the ground.") }
                gesture = .pan(at); host.pan(CGSize(width: at.x - from.x, height: at.y - from.y))
            }
        case let .pan(from): gesture = .pan(at); host.pan(CGSize(width: at.x - from.x, height: at.y - from.y))
        case .carry: if let spot { carry(spot) }
        case .loop: if trace.last != at { trace.append(at); if let g = spot?.ground { loop.append(g) } }
        case let .sling(from): if let g = spot?.ground { pull = (from.ground, g) }
        case .paint: guard let p = power, let spot, painting != nil else { return }; painting?.spot = spot
            guard p.use == .brush || p.use == .basket else { return }
            if p.id == "hand.magnet" { send(p, spot, at: at, first: false) }
            else if p.aim == .person {
                if spot.seat != lastSeat && spot.seat != nil { send(p, spot, at: at, first: false) }
                lastSeat = spot.seat
            } else {
                for q in painter.drag(to: spot.ground, origin: usher.land.origin) { send(p, Spot(ground: q), at: at, first: false) }
            }
        case .inspect, .pair, .none: break } }
    public func up(_ at: CGPoint, shift: Bool = false) {
        if wheel != nil { releaseWheel(at); return }
        defer { gesture = .none; painting = nil; held = 0; if quick.restoreOnRelease { endErase() } }; let spot = pointed(at)
        pointerAt = at; pointer = spot?.ground
        switch gesture {
        case let .press(_, origin): if let origin { look(there: origin) }
        case .carry: carry(spot, last: true)
        case .loop:
            if trace.last != at { trace.append(at); if let spot { loop.append(spot.ground) } }
            if let id = quick.toggle, let start = trace.first, !trace.contains(where: { hypot($0.x - start.x, $0.y - start.y) > 3 }) {
                toggleChoice(id); loop = []; trace = []
            } else { finishLoop(adds: quick.adds) }
            quick.toggle = nil
        case let .sling(from): if let p = power, let (a, b) = pull { var s = stroke(p, from, last: true); s.pull = a - (spot?.ground ?? b); usher.hand(s, seat: from.seat, reach: from.reach); life.used += 1 }; pull = nil
        case .paint: if let p = power, let s = painting { if p.use == .hold { var x = stroke(p, spot ?? s.spot, first: false, last: true); x.held = held; usher.hand(x) } else if p.use == .brush || p.use == .basket { send(p, spot ?? s.spot, at: at, first: false, last: true) } }
        // Dragged from one to the other in one go.
        case let .pair(from): if let p = power, first != nil, let spot, hypot(at.x - from.x, at.y - from.y) > 12 { finishPair(p, spot) }
        case let .inspect(origin): if let origin { look(there: origin, details: power != nil || view.chosen.count > 1 || !view.driven.isEmpty) }
        case .pan, .none: break } }
    public func rightDown(_ at: CGPoint) {
        guard confirmation == nil else { return }
        if wheel != nil { wheel = nil; return }
        guard !acting else { return }
        let spot = pointed(at, inspecting: true)
        if spot?.cloud != nil { gesture = .inspect(spot); return }
        if let subject = wheelSubject(at, spot) {
            var w = ActionWheel(subject: subject, origin: at, anchor: at, press: .secondary, dead: isBody(subject))
            if case let .being(id) = subject, let p = desk.aim.face(id)?.place, let feet = host.project(spot?.feet ?? p) {
                w.anchor = CGPoint(x: feet.x, y: feet.y - ActionWheel.feet)
            }
            wheel = w
        } else if spot?.seat != nil {
            // A newly drawn row not yet in the directory must be resolved by the usher, never by proximity.
            gesture = .inspect(spot)
        }
    }
    /// Click with the loop tool to send the people already in the loop.
    private func orders(_ spot: Spot?) { if power != nil || first != nil { drop(); return }
        guard let spot, isAnybodyChosen else { return }
        changed = true; var s = Stroke("hand.send", at: spot.ground); s.chosen = view.chosen.isEmpty ? chosenBeing.map { [$0] } ?? [] : view.chosen; s.isLast = true; usher.hand(s, seat: spot.seat, reach: spot.reach) }
    private func finishLoop(adds: Bool) { let line = loop, path = trace; loop = []; trace = []
        guard path.count > 2 else {
            if let point = line.first, !view.chosen.isEmpty, tool == .loop { orders(Spot(ground: point)) }
            else if !adds { desk.choose([]) }; return
        }
        if room == .page { close() }
        let old = adds ? view.chosen : [], desk = desk
        let seats = host.crowd.map { Silhouette.inside(path, host, $0) }
        usher.gather(line, seats: seats) { all in desk.choose(old + all.filter { !old.contains($0) }) } }
    private func look(there spot: Spot, details: Bool = false) { let land = usher.land
        if let cloud = spot.cloud { open(.cloud(cloud)); return }
        if spot.body?.kind == BodyKind.limb.rawValue, let i = land.index(spot.ground) { open(.tile(i)); return }
        if spot.seat == nil {
            if let x = spot.loose { open(x); return }
            if let site = desk.aim.site(at: spot.ground) { open(.structure(site.id)); return }
            if let point = pointerAt, let label = labelHits.first(where: { $0.rect.contains(point) }) { open(.group(label.group)); return }
            if layer != .none, let i = land.index(spot.ground) {
                let aim = desk.aim, id = aim.land.owner[i]
                if let v = aim.village(id) { open(.group(layer == .kingdoms && v.kingdom != 0 ? v.kingdom : id)); return }
            }
        }
        quick.look &+= 1
        let ticket = quick.look
        usher.ask(at: spot.ground, seat: spot.seat, reach: 0) { who in
            Task { @MainActor [weak self] in
                guard self?.quick.look == ticket else { return }
                if let who { self?.open(who, tab: details ? "Mind" : "") }
                else if let i = land.index(spot.ground) { self?.open(.tile(i)) }
            }
        }
    }
    public func moved(_ at: CGPoint?, shift: Bool = false) {
        if isHidden && at != nil { showReturn = true; returnUntil = clock + 2 }
        if wheel != nil { if let at { pointWheel(at) }; return }
        shiftHeld = shift; pointerAt = at
        guard let at, let spot = pointed(at) else { pointer = nil; usher.hover(nil); return }
        pointer = spot.ground
        hover(spot)
    }
    private func hover(_ spot: Spot) {
        if !view.driven.isEmpty { steer(); return }
        var s = power.map { stroke($0, spot) } ?? Stroke("look", at: spot.ground, value: .switched(shiftHeld))
        if let first { s.from = usher.land.index(first).map(Subject.tile) }
        else if power == nil, spot.seat == nil, spot.loose == nil, spot.cloud == nil, let point = pointerAt,
                let hit = labelHits.first(where: { $0.rect.contains(point) }) { s.from = .group(hit.group) }
        s.hit = spot.cloud.map(Subject.cloud) ?? spot.loose; usher.hover(s, seat: spot.seat) }
    func panView(_ by: CGSize) {
        guard case .none = gesture, wheel == nil else { return }
        following = false; host.pan(by)
    }

    // MARK: Keys

    public func key(_ k: Key, isDown: Bool = true) -> Bool {
        if isDown, confirmation != nil {
            if k.code == .escape { confirmation = nil }
            return true
        }
        if !isDown, k.code == .char("v") || k.code == .char("V"), quick.erasing {
            if acting { quick.restoreOnRelease = true } else { endErase() }; return true
        }
        if isDown, acting, k.code != .escape { return true }
        if isDown, k.command && k.code == .char("k") || k.code == .char("/") {
            wheel = nil; search(); return true
        }
        if isDown, wheel != nil { return wheelKey(k) }
        if isDown, k.code == .char("r") || k.code == .char("R"), view.driven.isEmpty, choosing == nil, !k.command, !k.control, !acting {
            rightDown(pointerAt ?? CGPoint(x: playSize.width / 2, y: playSize.height / 2))
            wheel?.press = .reading
            if case let .inspect(spot) = gesture { gesture = .none; if let spot { look(there: spot) } }
            return true
        }
        if isDown, k.code == .escape, isHidden || room != nil { return back() }
        if isDown, let choosing, !k.command, !k.control, gridKey(k.code, in: choosing) { return true }
        if !view.driven.isEmpty, !k.command, driveKey(k, isDown) { return true }
        guard isDown else { return false }
        switch k.code {
        case .space: pause()
        case .escape: return back()
        case .enter:
            if k.option, let enlarge = host.enlarge { enlarge() }
            else if isSearching { chooseResult() }
            else if let candidate, let family = family(of: candidate) { take(family) }
            else if let p = power ?? recent.first.flatMap(power(named:)), p.use == .instant || p.use == .toggle { take(p) } else { return false }
        case .tab: if !view.chosen.isEmpty { cycle(k.shift ? -1 : 1) } else { nextTab(k.shift ? -1 : 1) }
        case .delete:
            if room != nil { goBack() }
            else if let p = power(named: power?.id == "hand.erase" ? "towns.raze" : "hand.erase") { take(p) }
        case .left, .right, .up, .down: let x = k.code == .left ? -1 : k.code == .right ? 1 : 0, y = k.code == .up ? -1 : k.code == .down ? 1 : 0
            if k.control { selectPower(x + y) }
            else if room == .page, !k.option { if x != 0 { sibling(x) } else { turnTab(y) } } else { nudge(x, y) }
        case let .char(c): return letter(Character(c.lowercased()), k) }
        return true }
    private func letter(_ c: Character, _ k: Key) -> Bool {
        if let n = c.wholeNumberValue { if k.control || k.command { keep(n, candidate) } else if let p = slots[n].flatMap(power(named:)) { take(p) } else { say("Slot \(n) is empty. Take a power and press Control-\(n).") }; return true }
        if k.command { switch c { case "z": if k.shift { desk.redo() } else { desk.undo() }; case "s": saveNow(); case "f": search(); default: return false }; return true }
        switch c {
        case "h": isHidden.toggle()
        case "v":
            if !quick.erasing, first == nil, let eraser = power(named: "hand.erase") {
                quick.previous = power; quick.erasing = true
                power = eraser; restoreTool(eraser)
            }
        case "t":
            if let p = recent.lazy.compactMap({ self.power(named: $0) }).first(where: { $0 != self.power && $0.use != .instant && $0.use != .toggle }) { choose(p) }
            else { say("Use another tool first.") }
        case "n": jump(back: k.shift)
        case "k":
            guard let prayer, suggestion(prayer) != nil else { return false }
            prepare(prayer)
        case "p": picture()
        case "u": if k.shift { desk.redo() } else { desk.undo() }
        case "f": follow()
        case "g": possess()
        case "b": pick(.loop)
        case "m": toggleMap()
        case "x", "z": let all = Self.colours, i = all.firstIndex(of: layer) ?? 0; show(all[(i + (c == "x" ? 1 : all.count - 1)) % all.count])
        case "l": toggle(.laws)
        case "j": toggle(.chronicle)
        case "`", "~": toggle(.hatch)
        case "c": if layer == .none { toggleMap() } else { list(layer) }
        case "/": search()
        case "?": toggle(.keys)
        case "[", "]": widen(c == "]" ? 1 : -1)
        case ",", ".": hurry(c == "." ? 1 : -1)
        case "+", "=", "e": if case .none = gesture { host.zoom(1.25) }
        case "-", "q": if case .none = gesture { host.zoom(0.8) }
        case "a": nudge(-1, 0); case "d": nudge(1, 0); case "w": nudge(0, -1); case "s": nudge(0, 1)
        default: return false }
        return true }
    func endErase() {
        guard quick.erasing else { return }
        if power?.id == "hand.erase" {
            power = quick.previous
            if let power { restoreTool(power) } else { brush = startingBrush }
        }
        quick.erasing = false; quick.restoreOnRelease = false; quick.previous = nil
    }
    private func nudge(_ x: Int, _ y: Int) { panView(CGSize(width: -60 * x, height: -60 * y)) }
    public func search() { if room != nil { close() }; isHidden = false; tab = nil; query = ""; catalogue = false; choosing = nil; isSearching = true }
    private func nextTab(_ by: Int) { let all = tabs; guard !all.isEmpty else { return }; tab = tab.flatMap(all.firstIndex(of:)).map { all[($0 + by + all.count) % all.count] } ?? all[0] }
    /// One step back: the first of two, the power, the loop, the window, the drawer. False: nothing was open.
    public func back() -> Bool {
        if confirmation != nil { confirmation = nil; return true }
        if wheel != nil { wheel = nil; return true }
        if grip != nil || giving != nil { drop() }
        else if isHidden { isHidden = false }
        else if choosing != nil { choosing = nil }
        else if isSearching { if query.isEmpty { isSearching = false } else { query = "" } }
        else if room != nil { goBack() }
        else if showsMap { showsMap = false }
        else if first != nil { first = nil; usher.forget() }
        else if power != nil || tool != .hand { drop(); tool = .hand }
        else if following { following = false }
        else if tab != nil { tab = nil }
        else if isAnybodyChosen { letGo() }
        else if let prayer { dismiss(prayer) }
        else { return false }
        return true
    }

    // MARK: In somebody's shoes

    private func driveKey(_ k: Key, _ isDown: Bool) -> Bool { let move: Move?, deed: Drive.Deed?
        switch k.code { case .left, .char("a"), .char("A"): (move, deed) = (.left, nil); case .right, .char("d"), .char("D"): (move, deed) = (.right, nil); case .up, .char("w"), .char("W"): (move, deed) = (.up, nil); case .down, .char("s"), .char("S"): (move, deed) = (.down, nil)
        case .space: (move, deed) = (nil, .jump); case .escape: (move, deed) = (nil, .leave)
        case let .char(c): move = nil; switch c.lowercased() { case "e": deed = .take; case "t": deed = .talk; case "q": deed = .shout; case "r": deed = .spell; case "f": deed = .dash; case "c": deed = .back; case "v": deed = .shoot; default: deed = nil }
        default: (move, deed) = (nil, nil) }
        if let move { let had = pressed; if isDown { pressed.insert(move) } else { pressed.remove(move) }; if had != pressed { steer() }; return true }
        guard let deed else { return false }; if isDown { act(deed) }; return true }
    /// Up on the screen is away from both axes of the ground.
    static func heading(x: Float, y: Float) -> SIMD2<Float> { let d = SIMD2(x + y, y - x); return d == .zero ? .zero : simd_normalize(d) }
    private func steer(_ deeds: [Drive.Deed] = []) { var d = Drive(); d.walk = Self.heading(x: (pressed.contains(.right) ? 1 : 0) - (pressed.contains(.left) ? 1 : 0), y: (pressed.contains(.down) ? 1 : 0) - (pressed.contains(.up) ? 1 : 0)); if let pointer { lastAim = pointer }; d.aim = lastAim; d.deeds = deeds; desk.drive(d) }
    func act(_ deed: Drive.Deed) { changed = true; steer([deed]) }
    func possess() { possess(only: nil) }
    func possess(only who: BodyID?) {
        guard who != nil || isAnybodyChosen else { say("Choose somebody first."); return }
        changed = true
        let ids = who.map { [$0] } ?? (view.chosen.isEmpty ? chosenBeing.map { [$0] } ?? [] : view.chosen)
        var s = Stroke("hand.possess", hit: (who ?? chosenBeing).map(Subject.being))
        s.chosen = ids; s.isLast = true; desk.wield(s); following = true; drop(); tab = nil
        if room == .page { close() }
    }
    func follow() { if following { following = false } else if !view.driven.isEmpty || isAnybodyChosen { following = true } else if let p = pointer ?? host.middle() { usher.ask(at: p, seat: nil, reach: 12) { who in Task { @MainActor [weak self] in if let who { self?.open(who); self?.following = true } } } } }
    /// Whom the camera goes after, and where that is now.
    public var followed: SIMD3<Float>? {
        guard following, case .none = gesture else { return nil }
        return usher.place
    }

    // MARK: Windows

    public var subject: Subject? { trail.last }
    /// The page of what is looked at, as soon as the world has written it.
    var page: Page? { view.page.flatMap { $0.subject == subject ? $0 : nil } }
    public func open(_ s: Subject, tab: String = "") {
        if s == .world { book = .worlds; return }
        if case .being = s, readings < 5, s != subject { readings += 1; store?.set(readings, forKey: "godBox.readings") }
        if book != nil { close() }
        self.tab = nil; isSearching = false; choosing = nil
        if trail.last != s { trail.append(s); if trail.count > 40 { trail.removeFirst() } }
        if case let .being(id) = s, !view.chosen.isEmpty, !view.chosen.contains(id) { desk.choose([]) }
        pageTab = tab; cardPath = []
        room = .page; desk.look(at: s)
    }
    func letGo() { trail = []; following = false; desk.look(at: nil); desk.choose([]); if room == .page { room = nil } }
    func link(_ s: Subject) { open(s); if s != .world { flight = s } }
    func goBack() {
        if bookDetail != nil {
            bookDetail = nil; comparing = []; compared = [:]
            if book == .who { desk.look(at: nil) }
            return
        }
        if room == .keys || room == .maker { book = .worlds; return }
        if room == .hatch { book = .rules; return }
        if room == .page, !pageTab.isEmpty { pageTab = cardPath.popLast() ?? ""; return }
        guard room == .page, trail.count > 1 else { close(); return }
        trail.removeLast(); pageTab = ""; desk.look(at: trail.last)
    }
    public func close() {
        if room == .page || book != nil { trail = []; desk.look(at: nil); desk.list(nil); flight = nil }
        if room == .basket { power = nil }
        room = nil; comparing = []; compared = [:]; bookDetail = nil; bookQuery = ""
    }
    /// Return to the strip without losing the selected being or the prepared basket.
    func shut() {
        room = nil; tab = nil
    }
    func toggle(_ r: Room) { if room == r { close() } else { visit(r) } }
    public func visit(_ r: Room) {
        if room != r, room != nil { close() }
        tab = nil; isSearching = false; choosing = nil; showsMap = false; isHidden = false
        room = r
        if let t = r.bookTab {
            lastBook = t
            if t == .album || t == .ages || t == .numbers || t == .worlds { desk.look(at: .world) }
        }
        if r == .shelf { refreshWorlds() }
        if r == .list { desk.list(listed) }
    }
    func list(_ l: Layer) { listed = l; visit(.list); desk.look(at: nil); comparing = []; compared = [:] }
    static let colours = Layer.allCases.filter { ![.books, .items].contains($0) }
    func toggleMap() {
        if room != nil || tab != nil || isSearching { close(); tab = nil; isSearching = false; showsMap = true }
        else { showsMap.toggle() }
    }
    public func show(_ l: Layer) {
        layer = l; desk.show(l)
        if let i = mapGroup { lastLayers[i] = l; showsMap = true }
    }
    func turnTab(_ by: Int) { guard let page else { return }; let all = page.tabs; guard all.count > 1, let i = all.firstIndex(of: pageTab) ?? all.indices.first else { return }; pageTab = all[(i + by + all.count) % all.count] }
    func pickTab(_ t: String) { if t != pageTab { cardPath.append(pageTab); pageTab = t } }
    /// Things of the same sort, in the order of the list they came from.
    func sibling(_ by: Int) {
        guard let subject else { return }
        let all = view.chosen.count > 1 ? view.chosen.map(Subject.being) : desk.aim.sameKind(as: subject)
        guard let i = all.firstIndex(of: subject), all.count > 1 else { return }
        let next = all[(i + by + all.count) % all.count]
        trail[trail.count - 1] = next; flight = next; desk.look(at: next)
    }
    private func cycle(_ by: Int) { let all = view.chosen.map(Subject.being); guard !all.isEmpty else { return }; let next = subject.flatMap(all.firstIndex(of:)).map { all[($0 + by + all.count) % all.count] } ?? all[0]; if trail.isEmpty { open(next) } else { trail[trail.count - 1] = next; room = .page; desk.look(at: next) } }
    /// A control in a window was used.
    func use(_ power: String, _ v: Value? = nil) { if room == .basket { if let v { fill(power, v) }; return }; var s = Stroke(power, at: page?.place ?? pointer ?? middle, hit: subject, value: v); s.isLast = true; desk.wield(s); life.used += 1 }
    func favourite(_ s: Subject) { changed = true; desk.wield(Stroke("hand.favourite", hit: s)) }
    func go(to p: SIMD2<Float>?) { if let p { following = false; host.fly(p) } }
    func fit() { following = false; host.fit() }
    func compare(_ s: Subject) { if let i = comparing.firstIndex(of: s) { comparing.remove(at: i); compared[s] = nil } else if comparing.count < 6 { comparing.append(s) } }

    // MARK: Time and laws

    var haste: Double { desk.haste }
    public static let speeds = [0.5, 1, 2, 5, 10]
    public private(set) var speed = 1.0
    public func pause() { setSpeed(speed > 0 ? 0 : before) }
    public func setSpeed(_ x: Double) { if speed > 0 { before = speed }; speed = x; if x > 0 { before = x }; desk.setHaste(x) }
    var speedIndex: Int { Self.speeds.firstIndex(of: speed > 0 ? speed : before) ?? 1 }
    private func hurry(_ by: Int) { setSpeed(Self.speeds[min(Self.speeds.count - 1, max(0, speedIndex + by))]) }
    func setLaw(_ id: String, _ on: Bool) { changed = true; desk.setLaw(id, on); view.laws[id] = on }
    func setAges(_ c: AgeClock) { changed = true; desk.setAges(c); view.ages = c }
    func beginAge(_ c: AgeClock, at i: Int) { var c = c; c.now = i; c.left = 20; setAges(c); desk.setAge(c.slots[i]) }
    /// Signs switched here that the world has not confirmed yet.
    @ObservationIgnored private var askedMarks: [String: Bool] = [:]
    func setMark(_ k: Mark.Kind, _ on: Bool) {
        if on { marksShown.insert(k) } else { marksShown.remove(k) }
        store?.set(marksShown.map(\.rawValue), forKey: "godBox.marks")
        if let key = Self.markPowers[k], on != view.switches.contains(key), on || key != "threads" {
            askedMarks[key] = on; desk.wield(Stroke("tales." + key, value: .switched(on)))
            if on { view.switches.insert(key) } else { view.switches.remove(key) }
        }
    }

    // MARK: Worlds

    /// A hidden window can keep playing. Never infer world time from wall time.
    public func wentAway() {
        let v = desk.view
        away = (v.year, v.counts)
    }
    public func cameBack() {
        guard let before = away else { return }
        away = nil
        let now = desk.view
        guard now.year > before.year, !now.failedToOpen else { return }
        var changes: [String] = []
        for (key, one, many) in [("event.born", "a birth", "births"), ("event.warBegan", "a war", "wars"), ("died", "a death", "deaths")] {
            let n = (now.counts[key] ?? 0) - (before.counts[key] ?? 0)
            if n > 0 { changes.append(n == 1 ? one : "\(n.formatted()) \(many)") }
        }
        // Your favourites by name, the last thing each of them went through.
        var told = Set<Subject>(), fates: [String] = []
        for h in now.history.reversed() where h.section == .favourites {
            if h.year <= before.year || fates.count == 3 { break }
            if let who = h.subject, !told.insert(who).inserted { continue }
            fates.append(h.text)
        }
        var parts: [String] = []
        if !changes.isEmpty { parts.append("Since last time: " + changes.joined(separator: ", ") + ".") }
        parts += fates.reversed()
        if !parts.isEmpty { say("Year \(Int(now.year)). " + parts.joined(separator: " ")) }
    }
    func refreshWorlds() { worlds = shelf.list() }
    private func line() -> KeptWorld {
        var w = KeptWorld(name: view.plan.name, date: .now, year: view.year, souls: view.counts["souls"] ?? 0, age: view.age, shape: view.plan.shape)
        (w.map, w.mapWidth) = Shrink.map(view.ground, view.width, to: 64)
        w.camera = host.framing()
        return w
    }
    /// `copy`: into a place of its own, whatever this world was saved as before.
    public func saveNow(copy: Bool = false) {
        guard !isSaving, !desk.view.failedToOpen else { return }
        var w = line()
        if copy { w.name = String(w.name.prefix(25)) + " copy" } else if let kept { w.id = kept }
        begin(w, isAuto: false, copyOf: copy ? view.plan.name : nil)
    }
    private func begin(_ w: KeptWorld, isAuto: Bool, copyOf: String? = nil) {
        isSaving = true; pending = (w, isAuto, copyOf); waited = clock
        retrySave = { [weak self] in
            guard let self, !self.isSaving else { return }
            let continuation = self.stuck
            self.forgive()
            if isAuto || continuation != nil { self.autosave(then: continuation) }
            else { self.saveNow(copy: copyOf != nil) }
        }
        desk.requestSave()
    }
    private func autosave(then: (() -> Void)? = nil) { after = then; guard !isSaving else { saveAgain = then != nil; return }; var w = line(); w.autosaveOf = kept ?? unsavedID; begin(w, isAuto: true) }
    @ObservationIgnored private let unsavedID = UUID()
    private func put(_ d: Data) {
        guard let (w, isAuto, copyOf) = pending else { return }
        pending = nil
        let shelf = shelf, city = view.plan.shape == .city ? host.city() : nil
        Task {
            do { try await Task.detached { try shelf.save(w, city: city, world: d, played: true) }.value }
            catch { trouble(error.localizedDescription); return }
            if !isAuto {
                if copyOf == view.plan.name { desk.wield(Stroke("hand.world.name", hit: .world, value: .text(w.name))) }
                kept = w.id; recoveryValley = false
            }
            openedWorld = w
            note = isAuto ? "Autosaved" : "Saved"
            retrySave = nil; isSaving = false; stuck = nil; refreshWorlds()
            let next = after; after = nil
            if saveAgain { saveAgain = false; autosave(then: next) } else { next?() }
        }
    }
    /// Nobody leaves a world that could not be kept without being asked.
    private func trouble(_ t: String) {
        saveAgain = false; isSaving = false; pending = nil
        note = "Not saved. Your world is still open. \(t)"
        say("Not saved. Try again in Worlds.")
        if let a = after { after = nil; stuck = a; visit(.shelf) }
    }
    public func opening(_ world: KeptWorld?) { openedWorld = world }
    var activeSave: UUID? { view.failedToOpen || recoveryValley ? nil : openedWorld?.id ?? kept }
    public func couldNotOpen(_ world: KeptWorld?, reason: String, atStartup: Bool = false) {
        if atStartup { recoveryValley = true }
        pending = nil; isSaving = false; retrySave = nil; after = nil; saveAgain = false
        backup = world.flatMap { shelf.backup(for: $0) }
        note = "\(world?.name ?? "This world") could not open. The file is unchanged. \(reason)"
        visit(.shelf)
    }
    func duplicate(_ world: KeptWorld) {
        do {
            let copy = try shelf.duplicate(world)
            refreshWorlds(); note = "Saved \(copy.name)"
        } catch { note = error.localizedDescription }
    }
    public var isStuck: Bool { stuck != nil }
    func leaveAnyway() { let s = stuck; forgive(); s?() }
    func forgive() { stuck = nil; note = nil; retrySave = nil; backup = nil }
    /// Nothing was done here and it was never kept: there is nothing to lose.
    public func createdWorld() { changed = true }
    private var unusedRecovery: Bool { recoveryValley && !changed && life.used == usedBefore && !view.canUndo }
    private var isUntouched: Bool { unusedRecovery || (!changed && kept == nil && life.used == usedBefore && view.year < 1 && !view.canUndo) }
    /// Keeps the world first; whatever comes next waits for that.
    public func depart(_ next: @escaping () -> Void) {
        life.minutes += clock / 60; waited -= clock; (clock, lastAutosave) = (0, 0); drop(); keepLife()
        if desk.view.failedToOpen || isUntouched && !isSaving { next(); return }
        autosave(then: next)
    }
    func reopen(_ w: KeptWorld, recovering: Bool = false) {
        do {
            let (city, world) = try shelf.open(w)
            var target = w
            // Saving a restored backup must never replace the damaged original.
            if recovering || backup?.id == w.id { target.id = UUID(); target.autosaveOf = nil; target.name = String(w.name.prefix(20)) + " restored" }
            depart { [host] in host.start(.kept(target, city: city, world: world)) }
        } catch { couldNotOpen(w, reason: error.localizedDescription) }
    }
    func delete(_ w: KeptWorld) { do { try shelf.delete(w); if kept == w.id { kept = nil } } catch { note = error.localizedDescription }; refreshWorlds() }
    func rename(_ w: KeptWorld, _ name: String) {
        let n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30))
        guard !n.isEmpty else { return }
        do {
            try shelf.rename(w, n)
            if w.id == kept { desk.wield(Stroke("hand.world.name", hit: .world, value: .text(n))) }
        } catch { note = error.localizedDescription }
        refreshWorlds()
    }
    func make(_ plan: WorldPlan) { life.worlds += 1; keepLife(); var plan = plan
        if plan.switches["animals"] == false { plan.amounts["wildlife"] = 0 }
        depart { [host] in host.start(plan.shape == .city ? .city(plan) : .world(plan)) } }
    func leave() { depart { [host] in host.leave() } }
    public func loseFocus() { wheel = nil; releaseKeys(); drop(keepsPower: true); endErase(); quick.clearDrag(); pointer = nil; pointerAt = nil }
    public func detach() { loseFocus(); let city = host.cityPowers; host = GodHost(); host.cityPowers = city }
    private func keepLife() { store?.set(try? JSONEncoder().encode(life), forKey: "godBox.life") }

    // MARK: Beats

    /// Twenty times a second while the box is on screen.
    public func tick(_ dt: Double = 0.05) { clock += dt; beat += 1; desk.holds(power != nil)
        if showReturn && (!isHidden || clock > returnUntil) { showReturn = false }
        if let prayer {
            if lastPrayer != prayer.id { lastPrayer = prayer.id; prayerTime = 0; quick.stop = nil; desk.sawPrayer(prayer.id) }
            if readingPrayer != prayer.id { prayerTime += dt }
            if prayerTime >= 6 { dismiss(prayer) }
        } else if headline != nil {
            readTime += dt
            if readTime >= 6 { news.removeFirst(); readTime = 0; quick.stop = nil }
        }
        if trace.count > 2, trace.count != counted, beat % 3 == 0, let crowd = host.crowd {
            loopCount = Silhouette.inside(trace, host, crowd).count; counted = trace.count
        }
        if wheel != nil { trackWheel() }
        quick.finishDragIfReleased()
        if let at = pointerAt, let spot = pointed(at) {
            if pointer != spot.ground { pointer = spot.ground }
            if case .carry = gesture, motion?.at != spot.ground { carry(spot) }
            hover(spot); painting?.spot = spot
        } else if pointer != nil { pointer = nil; usher.hover(nil) }
        if let p = power, p.needsHold, let paint = painting {
            if let at = pointerAt, pointer != nil {
                held = Float((clock - paint.since) / 0.6)
                if clock >= paint.next {
                    painting = nil; held = 0
                    if p.use == .instant { use(p); power = nil }
                    else { send(p, paint.spot, at: at, last: true) }
                }
            } else { painting = nil; held = 0 }
        } else if let p = power, let paint = painting, let at = pointerAt, pointer != nil { switch p.use {
            case .hold: held = Float(clock - paint.since); if clock >= paint.next { painting?.next = clock + 0.1; var s = stroke(p, paint.spot, first: false); s.held = held; usher.hand(s) }
            // A held click pours; a held brush goes on where it stands.
            case .click where clock >= paint.next, .brush where clock >= paint.next, .basket where clock >= paint.next:
                painting?.next = clock + 0.12; send(p, paint.spot, at: at, first: false)
            default: break } }
        if beat % 4 == 0 { refresh() }
        if isSaving, pending != nil, clock - waited > 6 { trouble("The world did not answer, so it was not saved.") }
        if autosaveMinutes > 0, clock - lastAutosave >= Double(autosaveMinutes) * 60, !isSaving, !view.failedToOpen, !unusedRecovery, !isStuck, speed > 0 { lastAutosave = clock; autosave(); keepLife() } }
    public func refresh() { let v = desk.view
        for (old, new) in desk.takeRestorations() {
            for i in trail.indices where trail[i] == .being(old) { trail[i] = .being(new) }
            for i in comparing.indices where comparing[i] == .being(old) { comparing[i] = .being(new) }
            compared[.being(old)] = nil
            if flight == .being(old) { flight = .being(new) }
        }
        if v.reply != view.reply, let s = v.said { say(s) }
        if v.error != view.error, let f = v.failure {
            askedMarks.removeAll()
            if v.failedToOpen { couldNotOpen(openedWorld, reason: f) } else { trouble(f) }
        }
        if v.driven.isEmpty != view.driven.isEmpty {
            pressed.removeAll(); following = !v.driven.isEmpty
            if following { drop(); tab = nil; close(); lastAim = pointer ?? host.middle() ?? middle }
        }
        if !askedMarks.isEmpty { askedMarks = askedMarks.filter { v.switches.contains($0.key) != $0.value } }
        if view.switches != v.switches {
            for (kind, key) in Self.markPowers where v.switches.contains(key) != view.switches.contains(key) {
                // A picture of the world from before the click does not undo the click.
                if askedMarks[key] != nil { continue }
                if v.switches.contains(key) { marksShown.insert(kind) } else { marksShown.remove(kind) }
            }
        }
        if showNews, v.headlineCount > view.headlineCount {
            if news.isEmpty { quick.stop = nil }
            for h in v.headlines.suffix(v.headlineCount - view.headlineCount) { offer(h) }
        }
        let picked = view.chosen != v.chosen
        if view.revision != v.revision { view = v }
        if picked, let id = v.chosen.first, room == nil, power == nil, v.driven.isEmpty { open(.being(id)) }
        if room == .page, page?.summary.isGone == true { close(); say("It is no longer here.") }
        if let flight, page?.subject == flight { go(to: page?.place); self.flight = nil }
        if room == .list, !comparing.isEmpty { if let p = v.page, let q = p.subject, comparing[turn % comparing.count] == q { compared[q] = p; turn += 1 }; desk.look(at: comparing[turn % comparing.count]) }
        usher.watch(following ? v.driven.first ?? v.chosen.first ?? chosenBeing : nil); if following, v.driven.isEmpty, v.chosen.isEmpty, chosenBeing == nil { following = false }
        if pending != nil, let d = desk.takeSaved() { put(d) } }
}

/// What the god did in all worlds together.
struct Lifetime: Codable, Equatable { var worlds = 0, used = 0, minutes = 0.0 }

enum Shrink {
    /// A small picture of a large one: every n-th point.
    static func map(_ c: [UInt32], _ width: Int, to side: Int) -> ([UInt32], Int) { guard width > 0, !c.isEmpty else { return ([], 0) }; let h = c.count / width, n = max(1, (max(width, h) + side - 1) / side); var out: [UInt32] = []
        for y in stride(from: 0, to: h, by: n) { for x in stride(from: 0, to: width, by: n) { out.append(c[y * width + x]) } }; return (out, (width + n - 1) / n) }
}
extension Page {
    /// The names of its tabs, in order; a section without one stands under the first.
    var tabs: [String] { var all: [String] = []; for s in sections where !all.contains(s.tab) { all.append(s.tab) }; return all }
}
