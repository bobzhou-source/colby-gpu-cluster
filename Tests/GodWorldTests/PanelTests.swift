import AppKit
import simd
import SwiftUI
import VoxelEngine
import WorldSim
import XCTest
@testable import GodPanel
@testable import GodWorld

/// A desk with a hand on it. A tile is ten points wide on its pretend screen. TEST DATA.
@MainActor final class Sitting {
    let desk: Desk, session: GodSession, hamlet = Hamlet(), shelf: Shelf
    var pans: [CGSize] = [], starts: [GodStart] = [], left = 0
    static let powers: [Power] = [Power("t.paint", .land, "Paint", "Meadow", "Green and full of bees.", .brush), Power("t.click", .life, "Beasts", "Sheep", "It judges you.", .click), Power("t.pair", .ruin, "Between two", "Spark", "From one to the other.", .pair), Power("t.hold", .ruin, "Big", "Growing blast", "The longer, the worse.", .hold), Power("t.sling", .gifts, "Throws", "Bouncing ball", "Pull back and let go.", .sling), Power("t.now", .world, "At once", "Peace", "All of it stops.", .instant), Power("t.switch", .world, "At once", "Rain everywhere", "Until you say so.", .toggle), Power("t.basket", .gifts, "Baskets", "Blessing basket", "Fill it with moods.", .basket)]
    init(opening: Data? = nil, plan: WorldPlan = WorldPlan()) { desk = opening.map { try! Desk(opening: $0) } ?? Desk(map: Land(origin: .zero, width: 64, depth: 64), plan: plan)
        shelf = Shelf(folder: FileManager.default.temporaryDirectory.appending(path: "god-\(UUID().uuidString)")); session = GodSession(desk: desk, powers: Self.powers, shelf: shelf, store: nil)
        session.host.spot = { [weak self] p in guard let self else { return nil }; let g = SIMD2(Float(p.x / 10), Float(p.y / 10)); guard g.x >= 0, g.y >= 0, g.x < 64, g.y < 64 else { return nil }
            let row = hamlet.bodies.firstIndex { simd_distance(SIMD2($0.b.place.x, $0.b.place.y), g) < 0.3 }; return Spot(ground: g, seat: row.map { .init(row: $0, generation: 1) }) }
        session.host.pan = { [weak self] in self?.pans.append($0) }
        session.host.start = { [weak self] in self?.starts.append($0) }; session.host.leave = { [weak self] in self?.left += 1 }; session.host.middle = { [32, 32] } }
    func add(_ x: Float, _ y: Float, _ k: BodyKind = .civilian) -> BodyID { hamlet.spawn(k, at: [x, y, 0], look: 0)! }
    func take(_ id: String) { session.take(session.power(named: id)!) }
    func drag(_ p: [(CGFloat, CGFloat)], shift: Bool = false) { let q = p.map { CGPoint(x: $0.0, y: $0.1) }; session.down(q[0], shift: shift); q.dropFirst().forEach { session.drag($0) }; session.up(q.last!, shift: shift) }
    /// What reached the desk, once the usher found out who was meant.
    func strokes() -> [Stroke] { settle(); return desk.mail.withLockUnchecked { m in defer { m.strokes = [] }; return m.strokes } }
    /// The usher alone, without the world behind it.
    func settle() { session.usher.sort(hamlet) }
    func beat(_ n: Int = 8) { for _ in 0..<n { _ = session.usher.step(hamlet, truth: Self.truth, events: [], dt: 1.0 / 30) }; session.refresh() }
    static let truth = Truth()
}

@MainActor final class PanelTests: XCTestCase {
    /// Read the controls SwiftUI actually placed in a window, not the data source feeding them.
    final class PanelWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        func settle() {
            contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now + 0.12)
            contentView?.layoutSubtreeIfNeeded()
        }
        var controls: [String: CGRect] = [:]
        func press(_ key: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let rect = try XCTUnwrap(controls[key], "Missing \(key) among \(controls.keys.sorted())", file: file, line: line)
            let point = CGPoint(x: rect.midX, y: frame.height - rect.midY)
            XCTAssertTrue(CGRect(origin: .zero, size: frame.size).contains(point), "\(key) outside window: \(rect)", file: file, line: line)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            let down = try mouse(.leftMouseDown)
            NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
            sendEvent(down)
            if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) { sendEvent(up) }
            settle()
        }
        func type(_ text: String) throws {
            func field(_ view: NSView) -> NSTextField? {
                if let t = view as? NSTextField, t.isEditable { return t }
                for v in view.subviews { if let t = field(v) { return t } }
                return nil
            }
            let input = try XCTUnwrap(field(try XCTUnwrap(contentView)))
            XCTAssertTrue(makeFirstResponder(input))
            let editor = try XCTUnwrap(input.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            settle()
        }
        func ids(_ prefix: String) -> Set<String> { Set(controls.keys.filter { $0.hasPrefix(prefix) }) }
    }
    private func host(_ s: GodSession, large: Bool = false) -> PanelWindow { Self.host(s, large: large) }
    static func host(_ s: GodSession, large: Bool) -> PanelWindow {
        _ = NSApplication.shared
        let rect = CGRect(x: 0, y: 0, width: large ? 760 : 460, height: large ? 560 : 390)
        let w = PanelWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let panel = GodPanel(s, theme: PanelPictures.light).frame(width: rect.width, height: rect.height)
            .overlayPreferenceValue(DeskBounds.self) { anchors in
                GeometryReader { proxy in
                    Color.clear.onChange(of: anchors.mapValues { proxy[$0] }, initial: true) { [weak w] _, bounds in
                        w?.controls = bounds
                    }
                }.allowsHitTesting(false)
            }
        w.contentView = NSHostingView(rootView: panel)
        w.makeKeyAndOrderFront(nil); w.settle()
        return w
    }
    func testAllFamiliesAndVariantsFitWithoutScrolling() throws {
        let s = Sitting()
        let g = GodSession(desk: s.desk, host: s.session.host, powers: Realm.powers, shelf: s.shelf, store: nil)
        let w = host(g); defer { w.close() }
        let bounds = CGRect(origin: .zero, size: w.frame.size)
        for tab in g.tabs {
            try w.press("tab." + (tab == .chosen ? "Hand" : tab == .world ? "City" : tab.rawValue))
            let all = g.strip(tab)
            XCTAssertLessThanOrEqual(all.count, 16)
            XCTAssertEqual(w.ids("power."), Set(all.map { "power." + g.variant($0).id }))
            for id in w.ids("power.") { XCTAssertTrue(bounds.contains(try XCTUnwrap(w.controls[id])), id) }
        }
        let f = try XCTUnwrap(g.families.filter(\.isCreature).max { $0.members.count < $1.members.count })
        if g.tab != f.tab { try w.press("tab.\(f.tab.rawValue)") }
        try w.press("power.\(g.variant(f).id)")
        let tray = try XCTUnwrap(w.controls["tab.Search"])
        let allChoices = Set(f.members.map { "variant." + $0 })
        var visited = Set<String>()
        repeat {
            let visible = w.ids("variant.")
            XCTAssertTrue(visited.isDisjoint(with: visible), "Choices should not repeat across pages")
            if visible.isSubset(of: visited) { break }
            visited.formUnion(visible)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(w.controls["Close choices"]).minY, 52)
            for id in visible {
                let control = try XCTUnwrap(w.controls[id])
                XCTAssertTrue(bounds.contains(control), id)
                XCTAssertEqual(control.height, 64, accuracy: 1, id)
                XCTAssertLessThanOrEqual(control.maxY, tray.minY, "\(id) covers the tray")
            }
            if visited == allChoices { break }
            try w.press("Next choices")
        } while true
        XCTAssertEqual(visited, allChoices)
        let grid = GodSession.gridOrder(f), last = try XCTUnwrap(grid.last)
        try w.press("variant." + last)
        XCTAssertEqual(g.power?.id, last); XCTAssertTrue(w.ids("variant.").isEmpty)
        try w.press("Choices")
        XCTAssertEqual(g.gridChoice?.id, last)
        _ = g.key(Key(.right)); XCTAssertEqual(g.gridChoice?.id, grid.first)
        let next = g.members(f)[1]
        for c in next.name { _ = g.key(Key(.char(c))) }
        XCTAssertEqual(g.gridChoice, next); _ = g.key(Key(.enter)); XCTAssertEqual(g.power, next)
        w.settle(); try w.press("Change")
        XCTAssertTrue(w.ids("power.").contains("power." + next.id))
        try w.press("choices." + f.id)
        XCTAssertEqual(g.gridChoice, next)
        try w.press("variant." + next.id)
        try w.press("Put away (Esc)"); try w.press("tab.\(f.tab.rawValue)")
        try w.press("power." + next.id)
        XCTAssertEqual(g.power, next); XCTAssertNil(g.choosing)
        try w.press("Live city"); XCTAssertEqual(s.left, 1)
    }
    func testDrawerOpensByTheNameVisibleOnTheTray() throws {
        let s = Sitting(), g = GodSession(desk: s.desk, powers: Realm.powers, shelf: s.shelf, store: nil)
        XCTAssertTrue(g.openDrawer(named: "people"))
        XCTAssertTrue(try XCTUnwrap(g.choosing).members.contains("hand.spawn.hazmat"))
        XCTAssertTrue(g.openDrawer(named: "Pair"))
        XCTAssertTrue(try XCTUnwrap(g.choosing).members.contains("hand.love"))
        XCTAssertFalse(g.openDrawer(named: "New village"), "A single power must not fire when asked for a drawer")
        XCTAssertNil(g.power)
    }
    func testCityCrewHaveNamesAndDirectSearch() throws {
        let s = Sitting(), g = GodSession(desk: s.desk, powers: Realm.powers, store: nil)
        let p = try XCTUnwrap(g.power(named: "hand.spawn.hazmat"))
        let family = try XCTUnwrap(g.family(of: p))
        XCTAssertEqual(Set(GodSession.gridOrder(family).prefix(7)), Set(Families.cityCrew.keys))
        let choices = [p, try XCTUnwrap(g.power(named: "hand.village"))]
        g.searchTab = "Life"
        XCTAssertEqual(g.matching(choices), [p])
        XCTAssertEqual(g.searchGroups(choices)["Life"]?.flatMap(\.members), [p.id])
        g.searchTab = nil
        for (query, id) in [("hazmat", "hazmat"), ("hazmat crew", "hazmat"), ("soldier", "rifle"), ("medic", "medic"), ("firefighter", "firefighter"), ("technician", "worker"), ("townsfolk", "human"), ("heavy soldier", "heavy")] {
            XCTAssertEqual(g.found(query).first?.id, "hand.spawn." + id, query)
        }
        for q in g.powers where q.id.hasPrefix("hand.spawn.") {
            XCTAssertTrue(g.found(q.name).prefix(16).contains(q), "Find \(q.name) by name without turning a page")
        }
        g.showGrid(family)
        for c in "hazmat" { _ = g.key(Key(.char(c))) }
        XCTAssertEqual(g.gridChoice, p)
        _ = g.key(Key(.enter)); XCTAssertEqual(g.power, p)
    }
    func testFirstSearchAndCityVocabularyInANormalWorld() throws {
        let s = Sitting(), g = GodSession(desk: s.desk, store: nil)
        XCTAssertFalse(g.tabs.contains(.world))
        g.search()
        XCTAssertEqual(Set(g.results.map(g.destination)), ["Land", "Nature", "Life", "Peoples", "Ruin", "Gifts", "Hand"])
        for (word, id) in [("ambulance", "hand.heal"), ("Godzilla", "hand.spawn.kaiju"), ("Cthulhu", "hand.spawn.deepOne"),
                           ("soldiers", "hand.spawn.rifle"), ("zombies", "hand.spawn.zombie"), ("rebuild", "towns.repair"),
                           ("sunshine", "sky.clear"), ("peace", "states.peace"), ("storm", "sky.thundercloud")] {
            XCTAssertTrue(g.found(word).prefix(GodSession.stripLimit).contains { $0.id == id }, word)
        }
        let sand = try XCTUnwrap(g.power(named: "land.sand"))
        g.take(sand); g.search()
        XCTAssertEqual(g.results.first, sand)
        XCTAssertFalse(g.results.contains { $0.id == "land.soil" })
        var host = GodHost()
        host.cityPowers = [Power("city.heal", .world, "City", "Heal", "Help a building", .click)]
        let city = GodSession(desk: s.desk, host: host, store: nil)
        XCTAssertTrue(city.tabs.contains(.world))
        XCTAssertEqual(city.found("heal").first?.id, "city.heal")
    }
    func testBrushAndCountAreSpecificToTheToolFamily() throws {
        let s = Sitting(), g = GodSession(desk: s.desk, powers: Realm.powers, store: nil)
        let soil = try XCTUnwrap(g.power(named: "land.soil")), sand = try XCTUnwrap(g.power(named: "land.sand"))
        let animal = try XCTUnwrap(g.powers.first { $0.id.hasPrefix("hand.spawn.") })
        XCTAssertNil(ToolSettings(Sitting.powers[1], count: 1).footprint)
        XCTAssertNil(ToolSettings(animal, count: 1).footprint)
        XCTAssertTrue(ToolSettings(animal, count: 1).count)
        XCTAssertEqual(ToolSettings(animal, count: 3).footprint, .free)
        XCTAssertEqual(ToolSettings(try XCTUnwrap(g.power(named: "land.copy")), count: 1).footprint, .square)
        XCTAssertFalse(ToolSettings(sand, count: 1).count)
        g.brush = Brush(radius: 0)
        g.take(soil); XCTAssertEqual(g.brush.radius, 0)
        g.brush = Brush(radius: 6, shape: .square)
        g.take(animal); XCTAssertEqual(g.brush.radius, 0)
        g.amount = 25; g.brush = Brush(radius: 3, shape: .diamond)
        g.take(sand); XCTAssertEqual(g.brush, Brush(radius: 6, shape: .square)); XCTAssertEqual(g.amount, 1)
        g.take(animal); XCTAssertEqual(g.brush, Brush(radius: 3, shape: .diamond)); XCTAssertEqual(g.amount, 25)
        g.keep(1, soil); g.keep(2, animal); g.keep(2, soil); XCTAssertEqual(g.slots[1], animal.id)
        g.unpin(2); XCTAssertNil(g.slots[2]); XCTAssertEqual(g.power, animal)
    }
    func testOnlyPinnedToolsGetShortcuts() throws {
        let s = Sitting(), g = s.session, w = host(g); defer { w.close() }
        s.take("t.paint"); g.tab = .land; w.settle()
        XCTAssertTrue(w.ids("quick.").isEmpty)
        g.keep(4, g.power(named: "t.click")); w.settle()
        XCTAssertEqual(w.ids("quick."), ["quick.t.click"])
        try w.press("quick.t.click"); XCTAssertEqual(g.power?.id, "t.click")
        g.unpin(4); w.settle(); XCTAssertTrue(w.ids("quick.").isEmpty)
    }
    func testFullWorldPreviewDoesNotPromiseAnotherBody() throws {
        let s = Sitting()
        var aim = s.desk.aim
        aim.freePlaces = 0
        let preview = aim.preview(Stroke("hand.spawn.sheep", at: [12, 12]), style: .ghost)
        let ghost = try XCTUnwrap(preview.ghosts.first)
        XCTAssertTrue(try XCTUnwrap(preview.why).contains("full"))
        XCTAssertEqual(ghost.failure, preview.why); XCTAssertEqual(preview.number, 0)
    }
    func testMapChoicesStayInTheMap() throws {
        let s = Sitting(); _ = PanelPictures.fill(s)
        let g = s.session, w = host(g); defer { w.close() }
        try w.press("Map")
        XCTAssertEqual(Set(MapPlate.groups.flatMap(\.layers) + [.none]), Set(GodSession.colours))
        XCTAssertEqual(Set(MapPlate.marks.map(\.0)), Set(Mark.Kind.allCases))
        for group in MapPlate.groups {
            try w.press("map.group." + group.title)
            XCTAssertLessThanOrEqual(group.layers.count, 5)
            let layer = try XCTUnwrap(group.layers.last)
            let key = "map." + layer.rawValue
            XCTAssertLessThan(try XCTUnwrap(w.controls[key]).maxY, try XCTUnwrap(w.controls["tab.Search"]).minY)
            try w.press(key)
            XCTAssertEqual(g.layer, layer)
        }
        try w.press("map.group.Mine"); XCTAssertEqual(g.layer, .none)
        try w.press("map.group.Mine"); XCTAssertEqual(g.layer, .makes)
        try w.press("map.group.Signs"); try w.press("map.Moods")
        XCTAssertTrue(g.marksShown.contains(.mood))
    }
    func testASignStaysOnUntilTheWorldHasHeardOfIt() {
        let s = Sitting(), g = s.session; s.beat()
        g.setMark(.mood, true); g.refresh(); XCTAssertTrue(g.marksShown.contains(.mood), "an older picture undid the click")
        s.beat(); XCTAssertTrue(g.marksShown.contains(.mood)); XCTAssertTrue(g.view.switches.contains("moods"))
        s.desk.wield(Stroke("tales.moods", value: .switched(false))); s.beat(); XCTAssertFalse(g.marksShown.contains(.mood), "switched off elsewhere")
    }
    func testWorldLabelsClearTheRealHUD() {
        let map = CGRect(x: 16, y: 78, width: 390, height: 74)
        var labels = MapLabels(bounds: CGRect(x: 0, y: 0, width: 460, height: 390), tile: 12, avoiding: [map])
        let size = CGSize(width: 85, height: 22)
        let moved = labels.place(size, near: CGPoint(x: 265, y: 148))
        XCTAssertNotNil(moved)
        XCTAssertFalse(map.intersects(moved ?? .zero))
        var whole = MapLabels(bounds: labels.bounds, tile: 3, avoiding: [map])
        let realm = whole.place(size, near: CGPoint(x: 235, y: 95), required: true)
        XCTAssertNotNil(realm)
        XCTAssertFalse(map.intersects(realm ?? .zero))
    }
    func testSearchTakesAnExactBookOrLawBeforeLoosePowerMatches() throws {
        let s = Sitting(), g = s.session
        g.search(); g.query = "Story"; g.chooseResult()
        XCTAssertEqual(g.book, .story)
        let law = try XCTUnwrap(Realm.lawBook.first)
        g.search(); g.query = law.name; g.chooseResult()
        XCTAssertEqual(g.book, .rules); XCTAssertEqual(g.bookQuery, law.name)
    }
    func testNewsWaitsWhileDrivingAndDoesNotReplayTheStory() throws {
        let s = Sitting(), g = s.session, id = s.add(10, 10)
        _ = PanelPictures.fill(s)
        XCTAssertNil(g.headline)
        let latest = try XCTUnwrap(g.view.history.last)
        s.desk.mail.withLockUnchecked { box in
            box.view.driven = [id]; box.view.headlineCount = 1; box.view.headlines = [latest]
        }
        g.refresh(); g.tick(7); XCTAssertNil(g.headline)
        s.desk.mail.withLockUnchecked { $0.view.driven = [] }
        g.refresh(); XCTAssertEqual(g.headline?.text, latest.text)
        g.tick(6); g.refresh(); XCTAssertNil(g.headline)
    }
    func testBroadSearchReachesEveryMatchByFamily() throws {
        let s = Sitting(), g = GodSession(desk: s.desk, store: nil)
        let w = host(g); defer { w.close() }
        try w.press("tab.Search"); try w.type("s")
        let hits = g.hits, shown = w.ids("power.")
        XCTAssertNotNil(w.controls["Search families"])
        XCTAssertEqual(shown, Set(hits.prefix(16).map { "power." + $0.id }))
        let groups = g.searchGroups(hits).values.flatMap { $0 }
        XCTAssertEqual(groups.flatMap(\.members).sorted(), hits.map(\.id).sorted())
        _ = g.key(Key(.left, control: true))
        XCTAssertEqual(g.candidate, hits.prefix(16).last)
        let f = try XCTUnwrap(groups.first { $0.isCreature && !$0.single && $0.members.contains { !shown.contains("power." + $0) } })
        let id = try XCTUnwrap(GodSession.gridOrder(f).last { !shown.contains("power." + $0) })
        g.showGrid(f); w.settle()
        var visited = Set<String>()
        while w.controls["variant." + id] == nil {
            let visible = w.ids("variant.")
            if visible.isSubset(of: visited) { break }
            visited.formUnion(visible)
            try w.press("Next choices")
        }
        try w.press("variant." + id)
        XCTAssertFalse(g.isSearching)
        XCTAssertEqual(g.power?.id, id)
    }
    func testSearchFieldAndTabChip() throws {
        let s = Sitting(), w = host(s.session, large: true); defer { w.close() }
        try w.press("tab.Search"); try w.type("s")
        XCTAssertTrue(w.ids("power.").isSuperset(of: ["power.t.click", "power.t.pair"]))
        try w.press("filter.Life")
        XCTAssertEqual(w.ids("power."), ["power.t.click"])
        try w.type("she")
        XCTAssertEqual(w.ids("power."), ["power.t.click"])
        let editor = try XCTUnwrap(w.firstResponder as? NSTextView)
        editor.insertNewline(nil); w.settle()
        XCTAssertEqual(s.session.power?.id, "t.click")
        try w.press("Change")
        XCTAssertEqual(w.ids("power."), ["power.t.click"])
        XCTAssertEqual(s.session.query, "she")
    }
    func testStoriesWithoutPortraitsStillLoadAndNewStoriesKeepTheirPictures() throws {
        let old = try JSONDecoder().decode(Happening.self, from: Data(#"{"year":2,"text":"Rain fell.","section":"Places","colour":0}"#.utf8))
        XCTAssertNil(old.portrait); XCTAssertNil(old.look); XCTAssertNil(old.coat); XCTAssertNil(old.metal); XCTAssertNil(old.banner)
        let trial = Trial(side: 64), r = trial.r
        let person = try XCTUnwrap(r.create("human", at: [20, 20]))
        r.record("A visitor arrived.", of: .being(person))
        let event = try XCTUnwrap(r.history.last)
        let decoded = try PropertyListDecoder().decode(Happening.self, from: PropertyListEncoder().encode(event))
        XCTAssertEqual(decoded.portrait, try XCTUnwrap(r.people.being(person)).kind.rawValue)
        XCTAssertEqual(decoded.look, r.people.being(person)?.look)
        let village = r.found(.village, "Bridges", by: person)
        r.record("Bridges was founded.", of: .group(village))
        XCTAssertEqual(r.history.last?.banner, r.groups[village]?.banner)
    }
    func testFirstMorningHasANearbyVillage() throws {
        let p = Desk.firstValley, hamlet = Hamlet()
        let desk = Desk(map: Land(origin: .zero, width: p.side, depth: p.side), plan: p, firstVillage: true)
        _ = desk.step(hamlet, truth: Sitting.truth, events: [], dt: 1.0 / 30)
        let r = try XCTUnwrap(desk.realm)
        let village = try XCTUnwrap(r.groups.values.first { $0.kind == .village })
        XCTAssertLessThan(simd_distance(village.middle, SIMD2<Float>(repeating: Float(p.side) / 2)), 14)
        XCTAssertGreaterThanOrEqual(r.members[village.id]?.count ?? 0, 2)
        XCTAssertEqual(r.hour, 8, accuracy: 0.1)
    }
    func testOpeningAWorldAddsLivingSpeciesWithoutDiscoveringTheirTraits() throws {
        let trial = Trial(), r = trial.r
        let fox = try XCTUnwrap(r.create("foxSpirit", at: [22, 22]))
        let trait = try XCTUnwrap(Lore.all(.trait).first).id
        r.gain(fox, trait)
        trial.run(0.2) // The birth has already happened and is not replayed on load.
        let notebook = r.part(TalesDomain.self)
        notebook.found = ["species.elf"]
        let before = r.history.map(\.text)
        let copy = Sitting(opening: try r.saved())
        copy.beat(1)
        let loaded = try XCTUnwrap(copy.desk.realm)
        let found = loaded.part(TalesDomain.self).found
        XCTAssertTrue(found.contains("species.foxSpirit"))
        XCTAssertTrue(found.contains("species.elf"))
        XCTAssertFalse(found.contains("trait." + trait))
        XCTAssertEqual(loaded.history.map(\.text), before)
    }
    func testNumbersDistinguishMonthlyBirthsFromLifetimeTotalsWithoutInternalSnapshots() {
        let t = Trial(), r = t.r
        var view = Desk.View()
        view.counts = ["event.born": 30, "told.born": 28, "event.died": 9, "died": 10, "event.hurt": 9_800]
        view.page = r.page(.world)
        let metrics = GraphsRoom.metrics(view)
        XCTAssertEqual(metrics.prefix(6).map(\.name), ["People", "Villages", "Animals", "Births", "Deaths", "Wars started"])
        XCTAssertEqual(metrics.first { $0.name == "Deaths" }?.value, 10)
        XCTAssertEqual(metrics.filter { $0.name == "Deaths" }.count, 1)
        XCTAssertTrue(metrics.contains { $0.name == "Births last month" })
        XCTAssertFalse(metrics.contains { $0.id.hasPrefix("told.") })
    }
    func testGraphKeepsCalendarAcrossSaveAndLoadsOlderWorld() throws {
        let s = Sitting(); s.beat()
        let realm = try XCTUnwrap(s.desk.realm)
        let values = ["souls": [2, 3, 4]]
        let copy = Sitting(opening: try realm.saved(statistics: values, sampleYears: [0.01, 0.6, 2.0]))
        copy.beat()
        XCTAssertEqual(copy.session.view.sampleYears, [0.01, 0.6, 2.0])
        let old = Sitting(opening: try realm.saved(statistics: values))
        old.beat()
        XCTAssertEqual(old.session.view.sampleYears.count, 3)
        XCTAssertEqual(old.session.view.statistics["souls"], [2, 3, 4])
    }
    func testDuplicateDoesNotStealResumeOrShareItsFile() throws {
        let s = Sitting(), shelf = s.shelf
        defer { try? FileManager.default.removeItem(at: shelf.folder) }
        let original = KeptWorld(name: "River", date: .now, year: 3, souls: 9, age: .smog, shape: .valley)
        try shelf.save(original, city: nil, world: Data([1]), played: true)
        let copy = try shelf.duplicate(original)
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(shelf.lastPlayed?.id, original.id)
        try shelf.delete(copy)
        XCTAssertEqual(try shelf.open(original).world, Data([1]))
        var backup = original; backup.id = UUID(); backup.autosaveOf = original.id
        try shelf.save(backup, city: nil, world: Data([2]))
        try Data([0]).write(to: shelf.file(original.id))
        XCTAssertThrowsError(try shelf.lastWorld())
        s.session.reopen(original)
        XCTAssertEqual(s.session.backup?.id, backup.id)
        XCTAssertEqual(try Data(contentsOf: shelf.file(original.id)), Data([0]))
        s.session.reopen(backup)
        guard case let .kept(restored, _, bytes)? = s.starts.first else { return XCTFail("Backup did not open") }
        XCTAssertNil(restored.autosaveOf)
        XCTAssertNotEqual(restored.id, original.id)
        XCTAssertEqual(bytes, Data([2]))
    }
    func testIdleFallbackDoesNotDisplaceTheDamagedLastWorld() {
        let s = Sitting()
        s.session.couldNotOpen(nil, reason: "Unreadable", atStartup: true)
        s.desk.mail.withLockUnchecked { $0.view.year = 6 }
        s.session.refresh(); s.session.tick(360)
        s.session.depart { s.left += 1 }
        XCTAssertEqual(s.left, 1)
        XCTAssertFalse(s.session.isSaving)
    }
    func testReturnOnlyReportsChangesDuringPlay() {
        let s = Sitting()
        s.session.wentAway(); s.session.cameBack()
        XCTAssertNil(s.session.said)
        s.desk.mail.withLockUnchecked { $0.view.year = 41; $0.view.counts = ["event.born": 20] }
        s.session.wentAway()
        s.desk.mail.withLockUnchecked { $0.view.year = 42; $0.view.counts = ["event.born": 23, "event.warBegan": 1] }
        s.session.cameBack()
        XCTAssertEqual(s.session.said, "Year 42. Since last time: 3 births, a war.")
        s.session.wentAway()
        s.desk.mail.withLockUnchecked { $0.view.year = 43
            $0.view.history = [Happening(year: 41, text: "Bo died.", colour: 0, place: nil, section: .favourites, subject: .group(1)), Happening(year: 42.5, text: "Ann has lost a leg.", colour: 0, place: nil, section: .favourites, subject: .group(2)), Happening(year: 42.6, text: "Ann died.", colour: 0, place: nil, section: .favourites, subject: .group(2))] }
        s.session.cameBack()
        XCTAssertEqual(s.session.said, "Year 43. Ann died.")
    }
    func testLawTextAndGroupAndChronicleControl() throws {
        let s = Sitting(); _ = PanelPictures.fill(s)
        s.session.visit(.laws)
        let w = host(s.session, large: true); defer { w.close() }
        try w.type("green")
        XCTAssertTrue(w.ids("law.").isSuperset(of: ["law.land.grass", "law.land.erosion"]))
        try w.press("filter.Nature")
        XCTAssertEqual(w.ids("law."), ["law.land.erosion"])
        try w.press("filter.Countries")
        XCTAssertEqual(w.ids("law."), ["law.land.grass"])
        try w.press("Close"); s.session.visit(.chronicle); w.settle()
        XCTAssertTrue(w.ids("event.").isSuperset(of: ["event.Places", "event.Wars"]))
        try w.press("filter.Wars")
        XCTAssertEqual(w.ids("event."), ["event.Wars"])
    }
    func testChildCanSingWithoutTheCardDrawingEveryRelative() throws {
        let t = Trial(), r = t.r
        let parent = try XCTUnwrap(r.create("human", at: [15, 16]) { $0.born = -26 })
        let child = try XCTUnwrap(r.create("human", at: [12, 12]) {
            $0.born = r.years - 0.7; $0.isGrown = false; $0.mother = parent; $0.task = "Singing"
        })
        r.watched = .being(child)
        let summary = r.page(.being(child)).summary
        XCTAssertEqual(summary.stage, "Child")
        XCTAssertTrue(summary.links.contains { $0.link == .being(parent) })
        XCTAssertFalse(r.part(TalesDomain.self).marks(r).contains { $0.kind == .family })
    }
    func testShortCardHugsItsContentsAndLeavesTheSubjectVisible() throws {
        let s = Sitting(), who = s.add(10, 10, .cat), g = s.session
        let target = CGPoint(x: 280, y: 224)
        g.host.project = { _ in target }
        var cat = Page(.being(who), "Pip", "Cat", [])
        cat.place = [10, 10]; cat.portrait = .cat; cat.summary.kind = "Cat"
        cat.summary.now = "Chasing a rabbit."
        let page = cat
        s.desk.mail.withLockUnchecked { $0.view.page = page }
        g.refresh(); g.open(.being(who))
        let w = host(g, large: true); defer { w.close() }
        w.settle()
        let card = try XCTUnwrap(w.controls["Subject card"])
        let bottom = try XCTUnwrap(w.controls["action.More"])
        XCTAssertFalse(card.contains(target)); XCTAssertTrue(card.contains(bottom))
        XCTAssertLessThan(card.maxY - bottom.maxY, 20)
        XCTAssertLessThan(card.height, w.frame.height / 2)
    }
    func testCompactCardPansTheSubjectOutFromBehindIt() {
        let s = Sitting(), id = s.add(10, 10, .cat), g = s.session
        let size = CGSize(width: 460, height: 390)
        var cat = Page(.being(id), "Pip", "Cat", []); cat.place = [10, 10]
        let page = cat
        s.desk.mail.withLockUnchecked { $0.view.page = page }
        g.refresh(); g.open(.being(id))
        for x in [40, 220, 248, 400] {
            let start = CGPoint(x: CGFloat(x), y: 160)
            g.host.project = { _ in start }
            let point = CGPoint(x: start.x + g.cardPan(in: size), y: start.y)
            let card = CGRect(origin: SubjectCard.origin(for: point, in: size, height: 220), size: CGSize(width: 300, height: 220))
            XCTAssertFalse(card.insetBy(dx: -20, dy: -20).contains(point))
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(point))
            g.host.project = { _ in point }
            XCTAssertEqual(g.cardPan(in: size), 0)
        }
    }
    func testVariantsAndCardActions() throws {
        let s = Sitting(), id = s.add(10, 10)
        let g = GodSession(desk: s.desk, host: s.session.host, powers: Realm.powers, shelf: s.shelf, store: nil)
        let w = host(g); defer { w.close() }
        try w.press("tab.Land"); try w.press("power.land.soil")
        XCTAssertFalse(w.ids("power.").contains("power.land.sand"))
        if w.controls["Choices"] != nil { try w.press("Choices") }
        try w.press("variant.land.sand")
        XCTAssertEqual(g.power?.id, "land.sand")
        if w.controls["Choices"] != nil { try w.press("Choices"); try w.press("variant.land.sand") }
        XCTAssertEqual(g.power?.id, "land.sand")
        try w.press("Put away (Esc)"); XCTAssertNil(g.power)
        s.desk.mail.withLockUnchecked { $0.view.page = PanelPictures.page(id) }
        g.refresh(); g.open(.being(id)); w.settle()
        XCTAssertTrue(w.ids("power.").isEmpty)
        try w.press("action.More")
        try w.press("action.Heal")
        let stroke = try XCTUnwrap(s.strokes().first)
        XCTAssertEqual(stroke.power, "hand.heal"); XCTAssertEqual(stroke.chosen, [id])
        try w.press("Back"); try w.press("action.Change"); try w.press("topic.Genes")
        XCTAssertEqual(g.pageTab, "Genes"); XCTAssertEqual(g.room, .page)
        try w.press("Back"); XCTAssertEqual(g.pageTab, "Change")
        try w.press("Back"); XCTAssertEqual(g.pageTab, "")
    }

    func testTipsAvoidTargetsAtEdgesAndCentre() {
        for size in [CGSize(width: 460, height: 390), CGSize(width: 1200, height: 800)] {
            let window = CGRect(origin: .zero, size: size)
            for x in [0, size.width / 2, size.width - 36] {
                for y in [0, size.height / 2, size.height - 36] {
                    let source = CGRect(x: x, y: y, width: 36, height: 36)
                    let tip = TipPlacement.box(CGSize(width: 288, height: 186), beside: source, in: window)
                    XCTAssertTrue(window.contains(tip))
                    XCTAssertFalse(source.intersects(tip))
                    XCTAssertGreaterThanOrEqual(tip.height, 128)
                }
            }
        }
    }
    func testHintsAdvanceOnLookUseAndSpeedAndStayGone() throws {
        let suite = "god-test-\(UUID())", store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let s = Sitting(), id = s.add(20, 20)
        let session = GodSession(desk: s.desk, host: s.session.host, powers: Sitting.powers, shelf: s.shelf, store: store)
        let w = host(session); defer { w.close() }
        XCTAssertEqual(w.ids("hint."), ["hint.0"])
        s.desk.mail.withLockUnchecked {
            $0.view.hoverFact = HoverFact(subject: .being(id), kind: "Human", title: "Pip", state: "", reason: "", action: "Inspect")
        }
        session.refresh(); w.settle()
        XCTAssertEqual(w.ids("hint."), ["hint.1"])
        session.take(try XCTUnwrap(session.power(named: "t.now"))); w.settle()
        XCTAssertEqual(w.ids("hint."), ["hint.2"])
        session.setSpeed(2); w.settle()
        XCTAssertTrue(w.ids("hint.").isEmpty)
        let again = host(GodSession(desk: s.desk, host: s.session.host, powers: Sitting.powers, shelf: s.shelf, store: store))
        defer { again.close() }
        XCTAssertTrue(again.ids("hint.").isEmpty)
    }
    func testOldestFirstAccountsForBirthMonth() {
        var younger = Page.Line("Ada", "80 years"), older = Page.Line("Pip", "80 years")
        younger.picture = .being(.civilian, look: 0, person: true, born: 3.7)
        older.picture = .being(.civilian, look: 0, person: true, born: 3.2)
        XCTAssertEqual(ListRoom.sorted([younger, older], "", .value).first?.label, "Pip")
    }
    func testCoincidentGraphLabelsKeepTheirHitAreasApart() {
        for endpoint: CGFloat in [8, 90, 172] {
            let lanes = GraphView.labels(Array(repeating: endpoint, count: 6), height: 180).sorted()
            XCTAssertGreaterThanOrEqual(lanes[0], 14)
            XCTAssertLessThanOrEqual(lanes[5], 166)
            for i in 1...5 { XCTAssertGreaterThanOrEqual(lanes[i] - lanes[i - 1], 28) }
        }
    }
    func testGraphNamesUseTheSameWordsAsTheWorld() {
        XCTAssertEqual(Desk.View.countTitle("foxSpirit"), "Fox spirit")
        XCTAssertEqual(Desk.View.countTitle("caught.fanfever"), "Cases of Fan fever")
        XCTAssertEqual(Desk.View.countTitle("event.warBegan"), "Wars started")
    }
    func testUnnamedBeingUsesItsSpeciesLabelEverywhere() throws {
        let t = Trial(), r = t.r, tales = r.part(TalesDomain.self)
        let id = try XCTUnwrap(r.create("foxSpirit", at: [22, 22]))
        r.afflict(id, "sick", for: 20)
        let target = Stroke("look", at: [22, 22], hit: .being(id))
        for (given, name) in [("", "Fox spirit"), ("Fern", "Fern")] {
            r.souls[id]?.name = given
            XCTAssertEqual(tales.list(.beings, r).first { $0.link == .being(id) }?.label, name)
            XCTAssertEqual(r.part(GiftsDomain.self).list(.sickness, r).first { $0.link == .being(id) }?.label, name)
            XCTAssertEqual(tales.hoverFact(target, r, nil)?.title, name)
            XCTAssertEqual(r.page(.being(id)).title, name)
            XCTAssertEqual(AimWorld(r, names: nil).name(row: Int(id.index), generation: UInt8(truncatingIfNeeded: id.generation)), name)
        }
    }
    func testHoverExplainsTroubleButNotEmptyGround() throws {
        let t = Trial(side: 64), r = t.r, tales = r.part(TalesDomain.self)
        let who = try XCTUnwrap(r.create("human", at: [22, 22]) { $0.name = "Pip"; $0.task = "running" })
        let loved = try XCTUnwrap(r.create("human", at: [22, 23]) { $0.name = "May" })
        r.souls[who]?.lover = loved; r.afflict(who, "burning", for: 20)
        let village = r.found(.village, "Maple Hollow", by: who)
        r.join(who, .village, village)
        r.land.owner[try XCTUnwrap(r.land.index([22, 22]))] = village
        let target = Stroke("look", at: [22, 22], hit: .being(who), value: .switched(true))
        let fact = try XCTUnwrap(tales.hoverFact(target, r, nil, layer: .wars))
        XCTAssertEqual(fact.subject, .being(who))
        XCTAssertEqual(fact.kind, "Townsfolk of Maple Hollow")
        XCTAssertEqual(tales.hoverFact(Stroke("look", at: [22, 22]), r, nil)?.subject, .group(village))
        XCTAssertTrue(fact.reason.contains("May")); XCTAssertTrue(fact.reason.contains("On fire"))
        let ground = try XCTUnwrap(tales.hoverFact(Stroke("look", at: [15, 15]), r, nil))
        XCTAssertTrue(ground.reason.isEmpty && ground.state.isEmpty && ground.action.isEmpty)
        let status = DeskTip.entry(try XCTUnwrap(Lore.find(.status, "burning")))
        XCTAssertTrue(status.fact.contains("Can come from:")); XCTAssertTrue(status.fact.contains("Can cure:"))
        XCTAssertNil(tales.hoverFact(Stroke("land.soil", at: [22, 22], hit: .being(who)), r, nil))
    }

    // MARK: From the hand to the stroke

    func testABrushComesDownOnceInEveryTileItCrosses() { let s = Sitting(); s.take("t.paint"); s.session.brush.radius = 0
        s.drag([(15, 15), (85, 15), (85, 45)]); let all = s.strokes(), tiles = all.dropLast().map { floor($0.at) }
        XCTAssertEqual(tiles, (1...8).map { SIMD2(Float($0), 1) } + (2...4).map { SIMD2(8, Float($0)) }); XCTAssertEqual(all.map(\.isFirst), [true] + .init(repeating: false, count: all.count - 1)); XCTAssertEqual(all.filter(\.isLast).count, 1); XCTAssertTrue(all.last!.isLast) }
    func testAHeldBrushGoesOnAndAHeldClickPours() { let s = Sitting(); s.take("t.click"); s.session.down(CGPoint(x: 100, y: 100)); XCTAssertEqual(s.strokes().count, 1)
        for _ in 0..<8 { s.session.tick() }; XCTAssertEqual(s.strokes().count, 0, "a click is one"); for _ in 0..<20 { s.session.tick() }; XCTAssertGreaterThan(s.strokes().count, 4); s.session.up(CGPoint(x: 100, y: 100)); for _ in 0..<20 { s.session.tick() }; XCTAssertEqual(s.strokes().count, 0) }
    func testAClickMeansWhomThePictureShows() { let s = Sitting(), who = s.add(10, 10); s.take("t.click"); s.drag([(100, 100)]); XCTAssertEqual(s.strokes().first?.hit, .being(who))
        // Somebody else sits in that row by now: then whoever is near is meant, and here nobody is.
        s.session.host.spot = { _ in Spot(ground: [40, 40], seat: .init(row: 0, generation: 9)) }; s.drag([(400, 400)]); XCTAssertNil(s.strokes().first!.hit) }
    func testTwoClicksOrOneDragJoinTwo() { let s = Sitting(), a = s.add(10, 10), b = s.add(20, 20); s.take("t.pair")
        s.drag([(100, 100)]); XCTAssertTrue(s.strokes().isEmpty); XCTAssertNotNil(s.session.first); s.drag([(200, 200)]); var all = s.strokes(); XCTAssertEqual(all.map(\.from), [.being(a)]); XCTAssertEqual(all.first?.hit, .being(b)); XCTAssertNil(s.session.first)
        s.drag([(200, 200), (150, 150), (100, 100)]); all = s.strokes(); XCTAssertEqual(all.first?.from, .being(b)); XCTAssertEqual(all.first?.hit, .being(a))
        s.drag([(100, 100)]); XCTAssertTrue(s.session.back()); XCTAssertNil(s.session.first); XCTAssertNotNil(s.session.power, "one step back only") }
    func testASlingFliesAgainstThePull() { let s = Sitting(); s.take("t.sling"); s.drag([(200, 200), (250, 200), (300, 230)]); let all = s.strokes(); XCTAssertEqual(all.count, 1); XCTAssertEqual(all[0].at, [20, 20]); XCTAssertEqual(all[0].pull, [-10, -3]); XCTAssertTrue(all[0].isLast) }
    func testIrreversibleDeedNeedsOneContinuousHold() throws {
        let s = Sitting(), g = GodSession(desk: s.desk, host: s.session.host, powers: Realm.powers, store: nil)
        let at = CGPoint(x: 50, y: 50)
        g.take(try XCTUnwrap(g.power(named: "gifts.coin"))); XCTAssertTrue(s.strokes().isEmpty)
        g.down(at); g.tick(0.59); g.up(at); XCTAssertTrue(s.strokes().isEmpty)
        g.down(at); g.tick(0.61); g.tick(1); g.up(at); XCTAssertEqual(s.strokes().map(\.power), ["gifts.coin"])
    }
    func testWhatIsHeldGrows() { let s = Sitting(); s.take("t.hold"); s.session.down(CGPoint(x: 50, y: 50)); for _ in 0..<40 { s.session.tick() }; s.session.up(CGPoint(x: 50, y: 50)); let all = s.strokes()
        XCTAssertEqual(all.last!.held, 2, accuracy: 0.11); XCTAssertTrue(all.last!.isLast); XCTAssertEqual(all.map(\.held), all.map(\.held).sorted()); XCTAssertEqual(s.session.held, 0) }
    func testAnEmptyHandPansCarriesAndLooks() async throws { let s = Sitting(), who = s.add(10, 10)
        s.drag([(300, 300), (320, 300), (330, 310)]); XCTAssertEqual(s.pans.reduce(.zero) { CGSize(width: $0.width + $1.width, height: $0.height + $1.height) }, CGSize(width: 30, height: 10))
        s.beat(15 * Int(Realm.framesPerTick))
        s.session.down(CGPoint(x: 100, y: 100)); s.session.drag(CGPoint(x: 140, y: 100)); s.beat(1)
        let high = try XCTUnwrap(s.hamlet.being(who)).place
        XCTAssertGreaterThan(high.z, 2); XCTAssertEqual(high.x, 14, accuracy: 0.15)
        s.session.up(CGPoint(x: 140, y: 100)); s.beat(33)
        XCTAssertEqual(s.hamlet.being(who)?.place, [14,10,0])
        s.drag([(140, 100)]); s.settle(); try await Task.sleep(for: .milliseconds(50)); XCTAssertEqual(s.session.subject, .being(who)); XCTAssertEqual(s.session.room, .page); XCTAssertTrue(s.strokes().isEmpty) }
    func testALineChoosesThoseInsideAndOnlySendGivesOrders() async { let s = Sitting(), a = s.add(10, 10), b = s.add(12, 11); _ = s.add(30, 30)
        s.session.pick(.loop); s.drag([(80, 80), (150, 80), (150, 140), (80, 140)]); s.settle(); XCTAssertEqual(s.desk.mail.withLockUnchecked { $0.chosen }, [a, b]); XCTAssertEqual(Usher.holds([[8, 8], [15, 8], [15, 14], [8, 14]], [10, 10]), true); XCTAssertEqual(Usher.holds([[8, 8], [15, 8], [15, 14], [8, 14]], [30, 30]), false)
        s.session.drop(); s.session.pick(.hand); s.desk.choose([a, b]); s.desk.mail.withLockUnchecked { $0.view.chosen = [a, b] }; s.session.refresh(); XCTAssertTrue(s.session.isAnybodyChosen)
        s.session.rightDown(CGPoint(x: 100, y: 100)); s.session.drag(CGPoint(x: 300, y: 300)); s.session.up(CGPoint(x: 300, y: 300))
        XCTAssertTrue(s.strokes().isEmpty); XCTAssertTrue(s.pans.isEmpty)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertEqual(s.session.subject, .being(a))
        s.session.take(Power("hand.send", .life, "Orders", "Send there", "", .click))
        s.drag([(300, 300)]); let all = s.strokes(); XCTAssertEqual(all.map(\.power), ["hand.send"]); XCTAssertEqual(all.first?.chosen, [a, b]) }
    func testABasketIsPaintedWithWhatIsInIt() { let s = Sitting(); s.take("t.basket"); XCTAssertEqual(s.session.room, .basket); s.session.use("t.basket", .cell(2, "glad")); s.session.use("t.basket", .cell(5, "calm")); s.session.use("t.basket", .cell(2, "glad")); s.session.use("chance", .number(40)); XCTAssertTrue(s.strokes().isEmpty)
        s.session.shut(); s.drag([(100, 100)]); XCTAssertEqual(s.strokes().first?.value, .fields(["t.basket": .list(["calm"]), "chance": .number(40)])) }
    func testAtOnceAndSwitches() { let s = Sitting(); s.take("t.now"); XCTAssertNil(s.session.power); XCTAssertEqual(s.strokes().map(\.power), ["t.now"]); s.take("t.switch"); s.take("t.switch"); XCTAssertEqual(s.strokes().map(\.value), [.switched(true), .switched(false)]) }

    // MARK: Keys

    func testKeys() { let s = Sitting(), g = s.session; func key(_ c: Key.Code, control: Bool = false) -> Bool { g.key(Key(c, control: control)) }
        XCTAssertTrue(key(.space)); XCTAssertEqual(s.desk.haste, 0); XCTAssertTrue(key(.space)); XCTAssertEqual(s.desk.haste, 1); XCTAssertTrue(key(.char("."))); XCTAssertEqual(s.desk.haste, 2)
        s.take("t.paint"); XCTAssertTrue(key(.char("3"), control: true)); XCTAssertTrue(key(.escape)); XCTAssertNil(g.power); XCTAssertTrue(key(.char("3"))); XCTAssertEqual(g.power?.id, "t.paint"); let r = g.brush.radius; XCTAssertTrue(key(.char("]"))); XCTAssertEqual(g.brush.radius, r + 1)
        XCTAssertTrue(key(.escape)); XCTAssertFalse(key(.escape), "nothing is left to close"); XCTAssertTrue(key(.char("/"))); XCTAssertTrue(g.isSearching); XCTAssertFalse(key(.char("§"))) }
    func testShoesOfAnother() { let s = Sitting(), who = s.add(10, 10); s.desk.mail.withLockUnchecked { $0.view.driven = [who] }; s.session.refresh(); func drive() -> Drive? { s.desk.mail.withLockUnchecked { $0.drive } }
        XCTAssertTrue(s.session.key(Key(.up))); XCTAssertLessThan(simd_distance(drive()!.walk, simd_normalize([-1, -1])), 0.001, "up on the screen is away along both axes"); _ = s.session.key(Key(.right)); XCTAssertLessThan(simd_distance(drive()!.walk, [0, -1]), 0.001)
        _ = s.session.key(Key(.up), isDown: false); _ = s.session.key(Key(.right), isDown: false); XCTAssertEqual(drive()!.walk, .zero); _ = s.session.key(Key(.space)); XCTAssertEqual(drive()!.deeds, [.jump]); s.session.down(.zero); XCTAssertEqual(drive()!.deeds, [.strike]) }
    func testSearchPutsNamesFirst() { let s = Sitting(); XCTAssertEqual(s.session.found("s").map(\.name).prefix(2), ["Sheep", "Spark"]); XCTAssertEqual(s.session.found("bees").map(\.name), ["Meadow"]); XCTAssertTrue(s.session.found("teapot").isEmpty); s.take("t.hold"); XCTAssertEqual(s.session.found("").map(\.name), ["Growing blast"]) }
    func testEscapeRestoresDeskThenStepsThroughPages() {
        let s = Sitting(), g = s.session
        g.open(.group(6)); g.open(.group(7)); g.isHidden = true
        XCTAssertTrue(g.key(Key(.escape))); XCTAssertFalse(g.isHidden); XCTAssertEqual(g.subject, .group(7))
        XCTAssertTrue(g.key(Key(.escape))); XCTAssertEqual(g.subject, .group(6)); XCTAssertEqual(g.room, .page)
        XCTAssertTrue(g.key(Key(.escape))); XCTAssertNil(g.room); XCTAssertNil(g.subject)
    }

    func testEveryDropHasAVisiblePicture() throws {
        let page = try XCTUnwrap(Realm.setUp("gifts.drop", nil))
        var pictured = Set<String>()
        for section in page.sections {
            for case let .lines(lines) in section.blocks {
                for line in lines where line.power == "give" {
                    guard case let .choice(choices, _, _) = line.control else { return XCTFail("No way to choose items") }
                    for choice in choices {
                        let rows = try XCTUnwrap(GearArt.picture(.item, choice.id), choice.name)
                        XCTAssertTrue(rows.joined().contains { Icon.palette[$0, default: 0] != 0 }, choice.name)
                        XCTAssertTrue(pictured.insert(rows.joined()).inserted, "No distinct picture for \(choice.name)")
                    }
                }
            }
        }
        XCTAssertFalse(pictured.isEmpty)
    }
    func testBookShortcutsGoBackOneLevelAndRememberTab() {
        let s = Sitting(), g = s.session
        g.open(.world)
        XCTAssertEqual(g.book, .worlds)
        XCTAssertTrue(g.key(Key(.char("`")))); XCTAssertEqual(g.book, .rules)
        XCTAssertTrue(g.back()); XCTAssertEqual(g.room, .laws)
        XCTAssertTrue(g.back()); XCTAssertNil(g.book)
        g.openBook(); XCTAssertEqual(g.book, .rules)
        g.list(.villages); g.bookDetail = "Compare"
        XCTAssertTrue(g.back()); XCTAssertNil(g.bookDetail); XCTAssertEqual(g.book, .who)
        g.open(.group(4)); XCTAssertNil(g.book); XCTAssertEqual(g.subject, .group(4))
    }

    // MARK: Pages

    func testAControlSendsWhatWasEnteredAboutThePagesSubject() { let s = Sitting(), who = s.add(10, 10); s.session.open(.being(who)); s.desk.mail.withLockUnchecked { $0.view.page = Page(.being(who), "Ada") }; s.session.refresh()
        s.session.use("hand.be.age", .number(30)); let all = s.strokes(); XCTAssertEqual(all.map(\.power), ["hand.be.age"]); XCTAssertEqual(all[0].hit, .being(who)); XCTAssertEqual(all[0].value, .number(30)) }
    func testTabsOfAPage() { let p = Page(.world, "W", "", [.init("One", [.init("a")]), .init("Two", tab: "Body", [.init("b")]), .init("Three", tab: "Body", [.init("c")])]); XCTAssertEqual(p.tabs, ["", "Body"]); XCTAssertEqual(PageBody.shown(p, "Body").map(\.title), ["Two", "Three"]); XCTAssertEqual(PageBody.shown(p, "Gone").map(\.title), ["One"]) }
    func testListsSortByTheirNumber() { let l = [Page.Line("Bo", "9 souls"), .init("Al", "1,200 souls"), .init("Cy")]; XCTAssertEqual(ListRoom.sorted(l, "", .value).map(\.label), ["Al", "Bo", "Cy"]); XCTAssertEqual(ListRoom.sorted(l, "b", .name).map(\.label), ["Bo"]) }

    // MARK: Worlds

    func testAWorldIsKeptAndTakenUpAgain() async throws {
        let s = Sitting(), framing = KeptWorld.Camera(middle: CGPoint(x: -19, y: 204), scale: 3.5)
        s.session.host.framing = { framing }
        s.beat(); s.session.saveNow()
        for _ in 0..<40 where s.session.isSaving { s.beat(2); s.session.tick(); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(s.shelf.lastPlayed?.camera, framing)
        XCTAssertEqual(s.session.activeSave, s.shelf.lastPlayed?.id)
        XCTAssertEqual(s.shelf.list().map(\.name), ["New world"]); XCTAssertEqual(s.shelf.list()[0].id, s.session.kept); let (city, world) = try s.shelf.open(s.shelf.list()[0]); XCTAssertNil(city); XCTAssertEqual(try Desk(opening: world).land.width, 64)
        s.session.saveNow(); for _ in 0..<40 where s.session.isSaving { s.beat(2); s.session.tick(); try await Task.sleep(for: .milliseconds(20)) }; XCTAssertEqual(s.shelf.list().count, 1, "saved again it is still one"); try? FileManager.default.removeItem(at: s.shelf.folder) }
    func testLeavingKeepsTheWorldFirst() async throws { let s = Sitting(); s.beat(); s.session.leave(); XCTAssertEqual(s.left, 1, "nothing happened here, so nothing is kept"); XCTAssertTrue(s.shelf.list().isEmpty)
        s.take("t.paint"); s.drag([(10, 10)]); s.session.leave(); XCTAssertEqual(s.left, 1); for _ in 0..<40 where s.left == 1 { s.beat(2); s.session.tick(); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(s.left, 2); XCTAssertNotNil(s.shelf.list().first?.autosaveOf); try? FileManager.default.removeItem(at: s.shelf.folder) }
    func testAWorldThatCannotBeKeptIsNotLeftUnasked() {
        let s = Sitting(), g = s.session
        s.take("t.paint"); s.drag([(10, 10)]); g.leave()
        for _ in 0..<130 { g.tick() }
        XCTAssertTrue(g.isStuck); XCTAssertEqual(g.room, .shelf)
        g.confirmation = .leave
        XCTAssertTrue(g.key(Key(.char("/"))))
        XCTAssertFalse(g.isSearching)
        XCTAssertTrue(g.key(Key(.escape)))
        g.confirm()
        XCTAssertEqual(s.left, 0); XCTAssertTrue(g.isStuck); XCTAssertEqual(g.room, .shelf)
        g.confirmation = .leave
        g.confirm(); g.confirm()
        XCTAssertEqual(s.left, 1)
    }
    func testTheShelfKeepsTenOfItsOwnAndPassesOverRubbish() throws { let s = Shelf(folder: FileManager.default.temporaryDirectory.appending(path: "god-\(UUID().uuidString)")); defer { try? FileManager.default.removeItem(at: s.folder) }
        var mine = KeptWorld(name: "Mine", date: .now, year: 3, souls: 9, age: .smog, shape: .city); try s.save(mine, city: Data([1, 2]), world: Data([3])); XCTAssertEqual(try s.open(mine).city, Data([1, 2]))
        for i in 0..<13 { var w = KeptWorld(name: "\(i)", date: .now + Double(i), year: 0, souls: 0, age: .morning, shape: .valley); w.autosaveOf = mine.id; try s.save(w, city: nil, world: Data([UInt8(i)])) }
        XCTAssertEqual(s.list().filter { $0.autosaveOf != nil }.map(\.name), (3..<13).reversed().map(String.init)); try s.rename(mine, "Ours"); mine = s.list().first { $0.autosaveOf == nil }!; XCTAssertEqual(mine.name, "Ours"); XCTAssertEqual(try s.open(mine).world, Data([3]))
        try Data("GODBOX2\n".utf8 + [255, 255, 255, 255, 1]).write(to: s.folder.appending(path: "x.world")); try Data().write(to: s.folder.appending(path: "y.world")); XCTAssertEqual(s.list().count, 11) }
}

/// Every window of the desk as a picture, without a screen. Runs on the cloud Mac, which nobody sits at.
@MainActor final class PanelPictures: XCTestCase {
    static let light = GodTheme.parchment, dark = GodTheme.walnut
    /// Keep alpha so the exported interface can be reviewed on the renderer's actual ground.
    private struct Whole: View { let session: GodSession, theme: GodTheme
        var body: some View { ZStack { GodOverlay(session, theme: theme); GodPanel(session, theme: theme) } }
    }
    private func shoot(_ name: String, _ v: some View, _ size: CGSize, dark: Bool) throws { guard let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] else { throw XCTSkip("no place for pictures") }
        let host = NSHostingView(rootView: v.frame(width: size.width, height: size.height).environment(\.colorScheme, dark ? .dark : .light)); host.frame = CGRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false; w.isOpaque = false; w.backgroundColor = .clear
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); w.contentView = host
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: .now + 0.35); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)); rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep); try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: name + ".png")) }

    /// A village's worth of sample words for the windows. TEST DATA.
    static func fill(_ s: Sitting) -> [BodyID] { let ids = (0..<24).map { (i: Int) -> BodyID in let x = 20 + Float(i % 6) * 3, y = 22 + Float(i / 6) * 4, kind: BodyKind = i % 5 == 0 ? .dog : .civilian; return s.add(x, y, kind) }
        var v = s.desk.mail.withLockUnchecked { $0.view }; v.year = 42; v.hour = 17.4; v.canUndo = true; v.age = .greatRain; v.plan.name = "Maple Hollow"; v.width = 64
            v.hasKingdoms = true
            v.ground = (0..<4096).map(Self.soil)
            v.zones = (0..<4096).map { [ground = v.ground] (i: Int) -> UInt32 in let g = ground[i]; if g == 0x2F5E8E || g == 0x4C8DB4 { return 0 }; if i % 64 < 30 { return 0xD1493F }; return i / 64 < 30 ? 0x3E7BD1 : 0xE88A3A }
            func town(_ id: Ref, _ p: SIMD3<Float>, _ name: String, _ kingdom: String, _ colour: UInt32, _ population: Int) -> Mark {
                var mark = Mark(.name, at: p, text: name, icon: ["y.y.y.y.", "yyyyyyy.", "yoyoyoy.", "yyyyyyy."], colour: colour, village: id)
                mark.kingdom = id + 3; mark.realmName = kingdom; mark.population = population
                return mark
            }
            v.marks = [town(1, [18, 30, 0], "Maple Hollow", "Hollow Vale", 0xD1493F, 84),
                       town(2, [39, 22, 0], "Birch Hill", "Low Bridges", 0x3E7BD1, 51),
                       town(3, [36, 41, 0], "Treetop", "Orchard", 0xE88A3A, 29),
                       Mark(.speech, at: [31, 40, 0], text: "Has anybody seen my goat?", colour: 0xF4F1E6),
                       Mark(.army, at: [44, 36, 0], text: "Third Umbrella Guard", colour: 0xE88A3A, to: [30, 30, 0])]
            let told: [(Double, String, Happening.Section, UInt32)] = [(3, "Maple Hollow was founded beside a warm vent.", .places, 0x4E9A45), (9, "Ada Fennel was crowned. She had asked for a sandwich.", .rulers, 0xF3CF55), (17, "The Order of the Blinking Light began to preach.", .beliefs, 0xA35BC9), (21, "War over a bridge that neither side had built.", .wars, 0xD1493F), (30, "You dropped a piano on the market square.", .god, 0x5FC9D6), (38, "Something in the canal ate two rowing boats.", .horrors, 0x2C6140), (41, "The Great Rain began.", .disasters, 0x3E7BD1)]
            v.history = told.map { Happening(year: $0.0, text: $0.1, colour: $0.3, place: [20, 20], section: $0.2, subject: nil) }
            v.history.append(Happening(year: 41.2, text: "A thousand births. Achievement: Cradle to cradle.", colour: 0xF3CF55, place: nil, section: .god, subject: nil))
            v.history.append(Happening(year: 41.3, text: "Ada Fennel brought her cat home.", colour: 0x4E9A45, place: [22, 23], section: .favourites, subject: .being(ids[1]), portrait: BodyKind.elf.rawValue))
            v.sampleYears = (0..<40).map { Double($0 + 3) }
            v.ages.now = 2
            func wave(_ a: Int, _ b: Double) -> [Int] { (0..<40).map { (i: Int) -> Int in let x = Double(i), y: Double = 9 * sin(x / 3); return a + Int(x * b + y) } }
            v.statistics = ["souls": wave(40, 3), "event.born": wave(12, 1.3), "died": wave(10, 0.7)]
            v.counts = ["souls": 164, "event.born": 63, "died": 38, "event.warBegan": 5,
                        "event.hurt": 2180, "event.ate": 1400, "told.born": 60, "event.died": 37]
            let places: [(String, String, UInt32, Float)] = [("Maple Hollow", "84 souls", 0xD1493F, 1), ("The United Kingdom of Low Bridges and the Three Islands of the Northern Sea", "51 souls", 0x3E7BD1, 0.6), ("The Orchard League", "29 souls", 0xE88A3A, 0.35), ("Tidefolk of the Outfall", "12 souls", 0x5FC9D6, 0.14)]
            v.list = places.enumerated().map { i, p in
                var line = Page.Line(p.0, p.1, bar: p.3, colour: p.2, link: .group(UInt32(i + 1)))
                var flag = Banner(); flag.colour = p.2; flag.pattern = i; flag.badge = i
                line.picture = .banner(flag)
                return line
            }
            v.page = Self.page(ids[1]); let done = v; s.desk.mail.withLockUnchecked { $0.view = done }
        s.session.refresh(); return ids }
    static func soil(_ i: Int) -> UInt32 { let x = Double(i % 64) - 30, y = Double(i / 64) - 34; var d = (x * x + y * y).squareRoot(); d += 4 * sin(x / 5); d += 3 * cos(y / 4)
        if d > 31 { return 0x2F5E8E }; if d > 28 { return 0x4C8DB4 }; if d > 26 { return 0xDCC58C }; if d < 7 { return 0x8A857F }; return (i * 7919) % 11 < 3 ? 0x3F7444 : 0x79A652 }
    static func page(_ id: BodyID) -> Page { let heart = [".rr.rr..", "rrrrrrr.", "rrrrrrr.", ".rrrrr..", "..rrr...", "...r....", "........", "........"]
        let names = ["Warm coat", "Long legs", "Night eyes", "Loud voice", "Iron belly", "Webbed feet"], tones = SwatchRow.all
        let genes = (0..<18).map { i -> Page.Cell in let glow: Float = i % 7 == 0 ? 1 : i % 11 == 3 ? -1 : 0; return Page.Cell("g\(i)", names[i % 6], "Together with its neighbour it does more.", colour: tones[i % 12], edges: (0..<4).map { tones[(i + $0) % 5] }, glow: glow) }
        let coins = (0..<30).map { i -> Float in 20 + 10 * sin(Float(i) / 4) + Float(i) }, friends = (0..<30).map { Float($0 / 3) }
        let body: Page.Section = .init("", [.init("Health", "82 of 100", bar: 0.82, colour: 0x4E9A45), .init("Hunger", "Peckish", bar: 0.55, colour: 0xE88A3A), .init("Mood", "Glad: found a coin (+4), sore feet (-1)", bar: 0.7, colour: 0xF3CF55), .init("Village", "Maple Hollow", link: .group(1)), .init("Wants", "To open a small umbrella shop, by the end of spring if the rain holds")])
        let traits: Page.Section = .init("Traits", blocks: [.board([.init("a", "Brave", "Runs towards it.", colour: 0xD1493F, icon: heart), .init("b", "Tidy", "Sweeps after battles.", colour: 0x5FC9D6), .init("c", "Night owl", "Best after ten.", colour: 0xA35BC9, glow: 1), .init("d", "Clumsy", "Drops things, mostly soup.", colour: 0xE88A3A, glow: -1)], across: 4, power: "x")])
        let jobs = [(id: "b", name: "Baker"), (id: "s", name: "Smith"), (id: "f", name: "Farmer"), (id: "g", name: "Guard"), (id: "n", name: "None")], moods = [(id: "a", name: "Glad"), (id: "b", name: "Calm"), (id: "c", name: "Cross"), (id: "d", name: "In love")]
        let plain: [Page.Line] = [.init("Name", power: "x", control: .text("Ada Fennel")), .init("Age", power: "x", control: .number(34, 0...120)), .init("Speed", power: "x", control: .number(1.25, 0...3)), .init("Never hungry", "", power: "x", control: .toggle(true))]
        let more: [Page.Line] = [.init("Coat", power: "x", control: .colour(0x3E7BD1)), .init("Work", power: "x", control: .choice(jobs, now: ["b"], many: false)), .init("Moods", power: "x", control: .choice(moods, now: ["a", "d"], many: true)), .init("Copy", "Sheep and people alike.", power: "x", control: .button), .init("Crown", power: "x", control: .button, why: "Maple Hollow has a queen already.")]
        var p = Page(.being(id), "Ada Fennel", "Townsperson, 34 years old", [body, traits, .init("Change", tab: "Change", plain + more), .init("Genes", tab: "Genes", blocks: [.board(genes, across: 6, power: "x")]), .init("Over the years", tab: "Numbers", blocks: [.graph([(name: "Coins", colour: 0xE88A3A, points: coins), (name: "Friends", colour: 0x3E7BD1, points: friends)])])])
        // Standalone tests have the realm wardrobe, not the live city's garments.
        p.portrait = .elf; p.isFavourite = true; p.place = [22, 23]
        p.summary.age = 34; p.summary.kind = "Townsperson"; p.summary.home = Page.Line("Home", "Maple Hollow", link: .group(1))
        p.summary.now = "Picking the last of the wheat."; p.summary.wants = "Wants to open a small umbrella shop."
        p.summary.meters = [.init("Health", "82", bar: 0.82), .init("Food", "Peckish", bar: 0.55), .init("Mood", "Glad: found a coin +4", bar: 0.7)]
        p.summary.links = [("Loves", "Pip"), ("Son", "Otto"), ("Sister", "Wren")].enumerated().map { i, pair in
            var line = Page.Line(pair.0, pair.1, link: .being(BodyID(index: UInt32(i + 2), generation: 1)))
            line.picture = .being(i == 0 ? .dwarf : .elf, look: UInt16(i + 1), person: true, born: 10)
            return line
        }
        if case let .board(cells, _, _) = traits.blocks[0] { p.summary.traits = cells }
        return p }

    private func all(_ size: CGSize, _ tag: String, _ theme: GodTheme, dark: Bool, _ only: [String]? = nil) throws {
        let k: CGFloat = size.width > 700 ? 9 : 4.6, flat = CGAffineTransform(a: k, b: k * 0.62, c: -k, d: k * 0.62, tx: size.width / 2, ty: size.width > 700 ? -20 : 40)
        func room(_ n: String, hint: Int? = nil, _ set: (Sitting) throws -> Void) throws {
            guard only?.contains(n) ?? true else { return }
            let s = Sitting(), suite = "god-test-\(UUID())"
            _ = Self.fill(s)
            let store = hint.flatMap { _ in UserDefaults(suiteName: suite) }
            defer { store?.removePersistentDomain(forName: suite) }
            if let hint { store?.set(hint, forKey: FirstHints.key) }
            let own = GodSession(desk: s.desk, host: s.session.host, powers: Realm.powers, shelf: s.shelf, store: store)
            own.refresh()
            own.host.project = { p in CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)).applying(flat) }; own.host.spot = { p in let q = p.applying(flat.inverted()); return Spot(ground: [Float(q.x), Float(q.y)]) }; own.host.enlarge = {}
            Self.now = own; try set(s); try shoot("\(tag)-\(n)", Whole(session: own, theme: theme), size, dark: dark) }
        try room("idle") { _ in }
        try room("paused") { _ in _ = Self.now.key(Key(.space)) }
        try room("news") { s in
            s.desk.mail.withLockUnchecked { box in box.view.headlineCount = 1; box.view.headlines = Array(box.view.history.prefix(1)) }
            Self.now.refresh()
        }
        try room("empty-search") { _ in Self.now.search(); Self.now.query = "turnip pie" }
        try room("rule-search") { _ in Self.now.search(); Self.now.query = Realm.lawBook.first?.name ?? "rules" }
        try room("search-first") { _ in Self.now.search() }
        try room("hold") { _ in
            guard let p = Self.now.power(named: "ruin.bigbutton") else { return }
            Self.now.take(p); Self.now.down(CGPoint(x: size.width * 0.4, y: size.height * 0.4)); Self.now.tick(0.1)
        }
        try room("scene") { _ in Self.now.show(.kingdoms); Self.now.say("The rain has opinions today.") }
        let available = Set(Families.all(Realm.powers).map(\.tab))
        for t in PowerTab.allCases where t != .chosen && available.contains(t) {
            try room("drawer-\(t.rawValue)") { _ in Self.now.tab = t }
        }
        try room("brush") { _ in Self.now.take(Self.now.power(named: "land.raise")!); Self.now.brush.radius = 3; Self.now.moved(CGPoint(x: size.width * 0.45, y: size.height * 0.3)) }
        try room("search") { _ in Self.now.isSearching = true; Self.now.query = "s" }
        try room("hand") { _ in Self.now.tab = .land; Self.now.take(Self.now.power(named: "land.sand")!) }
        try room("setup-hand") { _ in if let p = Self.now.power(named: "hand.made") { Self.now.take(p); Self.now.shut() } }
        try room("drawer-chosen") { s in Self.now.open(s.desk.view.page!.subject!) }
        try room("drawer-Hand") { _ in Self.now.tab = .chosen }
        try room("map-layers") { _ in Self.now.show(.families) }
        try room("map-empty") { s in
            s.desk.mail.withLockUnchecked { $0.view.hasKingdoms = false; $0.view.marks = [] }
            Self.now.refresh(); Self.now.show(.kingdoms)
        }
        for l in GodSession.colours where l != .none { try room("map-" + l.rawValue) { _ in Self.now.show(l) } }
        try room("city-crew") { _ in
            Self.now.tab = .life
            if let q = Self.now.power(named: "hand.spawn.hazmat"), let f = Self.now.family(of: q) {
                Self.now.showGrid(f); Self.now.pointTo(q)
            }
        }
        if size.width < 800 {
            try room("people-last") { _ in
                if Self.now.openDrawer(named: "People"), let family = Self.now.choosing,
                   let id = GodSession.gridOrder(family).last, let power = Self.now.power(named: id) { Self.now.pointTo(power) }
            }
        }
        try room("hazmat") { _ in Self.now.isSearching = true; Self.now.query = "hazmat" }
        try room("creatures") { _ in
            Self.now.tab = .life
            if let f = Self.now.families.filter(\.isCreature).max(by: { $0.members.count < $1.members.count }) { Self.now.showGrid(f) }
        }
        try room("pinned") { _ in
            let g = Self.now!
            for id in ["land.soil", "land.sand", "hand.heal"] { if let p = g.power(named: id) { g.take(p) } }
            g.keep(1, g.power(named: "land.soil")); g.tab = .gifts
        }
        for (n, t) in [("page", ""), ("page-change", "Change"), ("page-genes", "Genes"), ("page-numbers", "Numbers"), ("page-more", "More")] { try room(n) { s in Self.now.open(s.desk.view.page!.subject!, tab: t) } }
        try room("animal") { s in
            let cat = Subject.being(BodyID(index: 0, generation: 1))
            var p = Page(cat, "Moss", "Cat", [.init("Kind", [.init("Eats", "Meat")])])
            p.portrait = .cat; p.place = [20, 24]; p.summary.kind = "Cat"; p.summary.age = 3
            p.summary.now = "Chasing a rabbit."; p.summary.meters = [.init("Health", "91", bar: 0.91), .init("Food", "Full", bar: 0.96)]
            let done = p; s.desk.mail.withLockUnchecked { $0.view.page = done }; Self.now.refresh(); Self.now.open(cat)
        }
        for name in ["village", "kingdom", "house", "item", "chosen"] {
            try room(name) { s in
                s.beat(1)
                guard let r = s.desk.realm, let person = r.create("elf", at: [22, 24], shape: { $0.name = "Ada Fennel" }) else {
                    return XCTFail("No leader in the village")
                }
                let kingdom = r.found(.kingdom, "Hollow Vale", by: person)
                let village = r.found(.village, "Maple Hollow", by: person) { g in
                    g.parent = kingdom; g.goods[.grain] = 21; g.goods[.wood] = 47
                }
                r.groups[kingdom]?.seat = village
                let people = [person] + (0..<4).compactMap { i in r.create(i < 2 ? "elf" : "dwarf", at: [22 + Float(i), 25]) }
                for id in people { r.join(id, .kingdom, kingdom); r.join(id, .village, village) }
                let subject: Subject
                switch name {
                case "kingdom": subject = .group(kingdom)
                case "house":
                    let id = r.ref()
                    r.structures[id] = Structure(id: id, kind: "house", low: [20, 24], high: [22, 26])
                    r.structures[id]?.group = village; r.structures[id]?.health = 0.72
                    subject = .structure(id)
                case "item":
                    let id = r.ref()
                    r.items[id] = Item(id: id, kind: "ring", slot: .ring, name: "Harvest ring", material: "gold", holder: .being(person))
                    r.souls[person]?.items[.ring] = id; subject = .item(id)
                case "chosen": s.desk.choose(people); subject = .being(person)
                default: subject = .group(village)
                }
                Self.now.open(subject); s.beat(); Self.now.refresh()
                XCTAssertEqual(Self.now.page?.subject, subject)
            }
        }
        for (n, r) in [("list", GodSession.Room.list), ("chronicle", .chronicle), ("graphs", .graphs), ("laws", .laws), ("hatch", .hatch), ("ages", .ages), ("album", .album), ("maker", .maker), ("keys", .keys)] {
            try room(n) { s in
                Self.now.visit(r)
                if r == .list { Self.now.list(.kingdoms) }
                if r == .graphs {
                    let points = (0..<40).map { Float($0) }
                    let history: Page.Block = .graph([
                        ("People", 0x3E7BD1, points.map { 32 + $0 * 2 }),
                        ("Animals", 0x4E9A45, points.map { 15 + $0 }),
                        ("Villages", 0xE88A3A, points.map { 2 + ($0 / 12).rounded(.down) })
                    ])
                    let page = Page(.world, "Maple Hollow", "", [.init("Over the years", tab: "Numbers", blocks: [history])])
                    s.desk.mail.withLockUnchecked { $0.view.page = page }; Self.now.refresh()
                }
                if r == .album || r == .ages {
                    let trial = Trial(side: 64), realm = trial.r
                    realm.part(TalesDomain.self).learn(["species.human", "species.dog", "species.elf", "species.frog"], realm)
                    let page = realm.page(.world)
                    s.desk.mail.withLockUnchecked { $0.view.page = page }
                    Self.now.refresh()
                }
            }
        }
        try room("compare") { s in
            Self.now.list(.kingdoms)
            Self.now.compare(.group(1)); Self.now.compare(.group(2))
            for i in 0...1 {
                let line = Self.now.view.list[i]
                let page = Page(line.link, line.label, "", [.init("People", [.init("Population", line.value), .init("Houses", i == 0 ? "18" : "11")])])
                s.desk.mail.withLockUnchecked { $0.view.page = page }
                Self.now.refresh()
            }
            Self.now.bookDetail = "Compare"
        }
        try room("empty-story") { s in
            s.desk.mail.withLockUnchecked { $0.view.history = [] }
            Self.now.refresh(); Self.now.visit(.chronicle)
        }
        try room("empty-worlds") { _ in Self.now.visit(.shelf) }
        try room("confirm-rules") { s in
            let rule = try XCTUnwrap(Realm.lawBook.first { !["Hatch", "Maintenance hatch"].contains($0.group) })
            s.desk.mail.withLockUnchecked { $0.view.laws[rule.id] = !rule.isOnAtFirst }
            Self.now.refresh(); Self.now.visit(.laws); Self.now.confirmation = .rules
        }
        try room("confirm-leave") { _ in
            Self.now.leave()
            for _ in 0..<130 { Self.now.tick() }
            XCTAssertTrue(Self.now.isStuck)
            Self.now.confirmation = .leave
        }
        for step in 0..<3 { try room("hint-\(step)", hint: step) { _ in } }
        try room("old-save") { _ in
            Self.now.couldNotOpen(nil, reason: "This file was saved by a newer version.", atStartup: true)
        }
        func shelf(_ s: Sitting) throws {
            let shapes: [WorldPlan.Shape] = [.valley, .islands, .ring]
            for (i, n) in ["Maple Hollow", "The Wet One", "Goats Only"].enumerated() {
                var plan = WorldPlan(); plan.shape = shapes[i]; plan.seed = UInt64(42 + i)
                var w = KeptWorld(name: n, date: .now - Double(i) * 90_000, year: Double(42 - i * 9), souls: 164 + i * 31, age: [.greatRain, .smog, .morning][i], shape: plan.shape)
                w.map = Realm.sketch(plan, side: 64); w.mapWidth = 64
                if i == 0 { Self.now.opening(w) }
                if i == 2 { w.autosaveOf = UUID() }
                XCTAssertNoThrow(try s.shelf.save(w, city: nil, world: Data([1])))
            }
            Self.now.visit(.shelf)
        }
        try room("shelf", shelf)
        try room("confirm-delete") { s in
            try shelf(s)
            let target = try XCTUnwrap(Self.now.worlds.first { $0.name == "The Wet One" })
            Self.now.confirmation = .delete(target)
        }
        try room("basket") { _ in if let p = Realm.powers.first(where: { $0.use == .basket && Realm.setUp($0.id, nil) != nil }) { Self.now.take(p) } else { Self.now.take(Sitting.powers[7]) } }
        try room("driving") { s in
            guard case let .being(id)? = s.desk.view.page?.subject else { return XCTFail("Missing person") }
            s.desk.mail.withLockUnchecked { $0.view.driven = [id] }; Self.now.refresh()
        }
    }
    private static var now: GodSession!
    /// Pin the production card to actual controls, with the same placement as a resting pointer.
    func testTooltips() throws {
        let s = Sitting(), ids = Self.fill(s)
        let session = GodSession(desk: s.desk, host: s.session.host, powers: Realm.powers, store: nil)
        session.refresh()
        func picture(_ name: String, _ tip: DeskTip, on key: String? = nil) throws {
            for (label, size) in [("small", CGSize(width: 460, height: 390)), ("minimum", CGSize(width: 760, height: 560)), ("large", CGSize(width: 1200, height: 800))] {
                for dark in [true, false] {
                    let tag = label + (dark ? "-dark" : label == "minimum" ? "" : "-light")
                    let theme = dark ? Self.dark : Self.light
                    let view = Whole(session: session, theme: theme).overlayPreferenceValue(DeskBounds.self) { positions in
                        GeometryReader { proxy in
                            let center = CGRect(x: size.width / 2 - 30, y: size.height / 2 - 55, width: 60, height: 58)
                            let rect = key.flatMap { positions[$0] }.map { proxy[$0] } ?? center
                            TipPlacement(target: rect) { TipCard(tip: tip) }
                        }.environment(\.god, theme)
                    }
                    try shoot("\(tag)-tip-\(name)", view, size, dark: dark)
                }
            }
        }
        let soil = try XCTUnwrap(session.power(named: "land.soil"))
        session.tab = .land
        try picture("power", .tool(soil, family: session.family(of: soil), in: session), on: "power.land.soil")
        let sand = try XCTUnwrap(session.power(named: "land.sand"))
        session.showGrid(try XCTUnwrap(session.family(of: sand)))
        try picture("variant", .tool(sand, in: session), on: "variant.land.sand")
        session.tab = nil
        let t = Trial(side: 64), r = t.r, tales = r.part(TalesDomain.self)
        let person = try XCTUnwrap(r.create("human", at: [22, 22]) { $0.name = "Ada Fennel"; $0.task = "running for water" })
        let love = try XCTUnwrap(r.create("human", at: [23, 22]) { $0.name = "Pip" })
        r.souls[person]?.lover = love; r.afflict(person, "burning", for: 20)
        let house = r.ref(), village = r.found(.village, "Maple Hollow", by: person)
        r.join(person, .village, village)
        r.structures[house] = Structure(id: house, kind: "house", low: [18, 24], high: [20, 26])
        r.structures[house]?.group = village; r.structures[house]?.done = 1; r.structures[house]?.fire = 0.4
        let being = try XCTUnwrap(tales.hoverFact(Stroke("look", at: [22, 22], hit: .being(person)), r, nil))
        let home = try XCTUnwrap(tales.hoverFact(Stroke("look", at: [19, 25], hit: .structure(house)), r, nil))
        XCTAssertEqual(home.kind, "Maple Hollow"); XCTAssertEqual(home.state, "On fire")
        try picture("being", .scene(being)); try picture("house", .scene(home))
        let status = Page.Line("On fire", "Two months left", power: "hand.be.statusleft.burning", control: .number(2, 0...1200))
        let blocked = Page.Line("Crown", power: "hand.be.crown", control: .button, why: "Maple Hollow has a queen already.")
        let who = ids[1]
        s.desk.mail.withLockUnchecked { $0.view.page = Page(.being(who), "Ada Fennel", "Townsperson", [.init("Health", [status, blocked])]) }
        session.open(.being(who), tab: "Health"); session.refresh()
        try picture("status", .line(status), on: "line.On fire")
        try picture("disabled", .line(blocked), on: "line.Crown")
    }
    func testSmallLight() throws { try all(CGSize(width: 460, height: 390), "small-light", Self.light, dark: false) }
    func testSmallDark() throws { try all(CGSize(width: 460, height: 390), "small-dark", Self.dark, dark: true) }
    func testMinimumWindow() throws { try all(CGSize(width: 760, height: 560), "minimum", Self.light, dark: false) }
    func testMinimumDark() throws { try all(CGSize(width: 760, height: 560), "minimum-dark", Self.dark, dark: true) }
    func testLargeLight() throws { try all(CGSize(width: 1200, height: 800), "large-light", Self.light, dark: false) }
    func testLargeDark() throws { try all(CGSize(width: 1200, height: 800), "large-dark", Self.dark, dark: true) }
}
