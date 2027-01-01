import AppKit
import SwiftUI
import WorldSim
import XCTest
@testable import GodPanel
@testable import GodWorld

@MainActor final class WheelTests: XCTestCase {
    private let here = CGPoint(x: 230, y: 190)
    private func world() throws -> (Sitting, GodSession, Realm, BodyID) {
        var plan = WorldPlan(); plan.shape = .blank
        let table = Sitting(plan: plan)
        let s = GodSession(desk: table.desk, host: table.session.host, powers: Realm.powers, shelf: table.shelf, store: nil)
        s.host.project = { CGPoint(x: CGFloat($0.x * 10), y: CGFloat($0.y * 10)) }
        publish(table, s)
        let r = try XCTUnwrap(table.desk.realm)
        let id = try XCTUnwrap(r.create("human", at: [23,19]) { $0.name = "Ada Fennel"; $0.born = -25 })
        publish(table, s)
        return (table, s, r, id)
    }
    private func publish(_ t: Sitting, _ s: GodSession) {
        for _ in 0..<8 { _ = s.usher.step(t.hamlet, truth: Sitting.truth, events: [], dt: 0) }
        s.refresh()
    }
    func testEightDirectionsAtBothEdgesAndMiddle() {
        for slot in 0..<8 {
            for delta: CGFloat in [-0.501, -0.5, -0.499, 0, 0.499, 0.5, 0.501] {
                let a = (CGFloat(slot) + delta) * .pi / 4
                let at = CGPoint(x: here.x + sin(a) * 80, y: here.y - cos(a) * 80)
                let expected = delta < -0.5 ? slot - 1 : delta >= 0.5 ? slot + 1 : slot
                XCTAssertEqual(ActionWheel.direction(at, from: here), expected & 7)
            }
        }
        XCTAssertNil(ActionWheel.direction(CGPoint(x: 230, y: 151), from: here))
        XCTAssertEqual(ActionWheel.direction(CGPoint(x: 230, y: 150), from: here), 0)
    }
    func testKeepsCaptionsAndActionsOnScreenAtEveryEdge() {
        for size in [CGSize(width: 460, height: 390), CGSize(width: 760, height: 560), CGSize(width: 1200, height: 800)] {
            let bounds = CGRect(origin: .zero, size: size)
            for x in [1, size.width / 2, size.width - 1] { for y in [1, size.height / 2, size.height - 1] {
                let p = CGPoint(x: x, y: y), c = ActionWheel.centre(p, in: size)
                let w = ActionWheel(subject: .tile(0), origin: p, anchor: p, press: .reading)
                XCTAssertTrue(bounds.contains(CGRect(x: c.x - 202, y: c.y - 126, width: 404, height: 252)))
                let caption = CGRect(x: c.x - 168, y: c.y + ActionWheel.effectOffset(c, in: size) - 24, width: 336, height: 48)
                XCTAssertTrue(bounds.contains(caption)); XCTAssertTrue(w.obscures(caption, in: size))
                XCTAssertTrue(w.obscures(CGRect(x: c.x + 32, y: c.y - 96, width: 144, height: 20), in: size))
                XCTAssertFalse(w.obscures(CGRect(x: 2, y: 2, width: 40, height: 20), in: size))
                for slot in 0..<8 {
                    let d = ActionWheel.location(slot), hit = CGPoint(x: c.x + d.x, y: c.y + d.y)
                    XCTAssertTrue(w.contains(hit, in: size)); XCTAssertEqual(w.hit(hit, in: size), slot)
                }
            } }
        }
    }
    func testImmediateFlickHealsWithoutPaintingOrPanning() throws {
        let (t, s, _, id) = try world()
        t.hamlet.hurt(id, 0.6, push: .zero, cause: .hand)
        s.take(try XCTUnwrap(s.power(named: "land.sand")))
        s.rightDown(here); s.up(here)
        XCTAssertTrue(s.hasWheel); XCTAssertTrue(t.strokes().isEmpty)
        s.rightDown(here); s.up(here); XCTAssertFalse(s.hasWheel)
        s.rightDown(here); s.up(CGPoint(x: 370, y: 50))
        XCTAssertFalse(s.hasWheel); XCTAssertTrue(t.pans.isEmpty); XCTAssertEqual(s.power?.id, "land.sand")
        publish(t, s); XCTAssertEqual(t.hamlet.being(id)?.health, 1)
    }
    func testNestedReturnKeyboardAndClickForCard() throws {
        let (t, s, _, id) = try world()
        s.rightDown(here); s.up(CGPoint(x: 175, y: 135))
        XCTAssertEqual(s.wheel?.branch, "bless")
        s.moved(CGPoint(x: 230, y: 128)); s.moved(here)
        XCTAssertNil(s.wheel?.branch); XCTAssertTrue(s.hasWheel)
        _ = s.key(Key(.char("6"))); _ = s.key(Key(.enter))
        XCTAssertEqual(s.wheel?.branch, "harm")
        _ = s.key(Key(.up)); _ = s.key(Key(.enter))
        XCTAssertEqual(t.strokes().map(\.power), ["gifts.curse"])
        s.rightDown(here); s.up(here); s.down(here); s.up(here)
        XCTAssertEqual(s.subject, .being(id)); XCTAssertEqual(s.room, .page)
    }
    func testTracksWalkerAndDeathCancelsOldAction() throws {
        let (t, s, _, id) = try world()
        s.rightDown(here); t.hamlet.place(id, at: [26,20,0]); publish(t, s); s.tick()
        let anchor = try XCTUnwrap(s.wheel?.anchor)
        XCTAssertEqual(CGPoint(x: anchor.x, y: anchor.y + ActionWheel.feet), CGPoint(x: 260, y: 200))
        t.hamlet.hurt(id, 2, push: .zero, cause: .hand); publish(t, s)
        s.up(CGPoint(x: 230, y: 270))
        XCTAssertFalse(s.hasWheel); XCTAssertTrue(t.strokes().isEmpty); XCTAssertEqual(s.subject, .being(id))
        XCTAssertEqual(s.room, .page)
    }
    func testUndamagedBuildingDoesNotTakeRepairOrUseEquippedTool() throws {
        let (t, s, r, _) = try world(), id = r.ref()
        r.structures[id] = Structure(id: id, kind: "house", low: [20,20], high: [22,22]); publish(t, s)
        let at = CGPoint(x: 210, y: 210)
        s.take(try XCTUnwrap(s.power(named: "hand.erase"))); s.rightDown(at); s.up(CGPoint(x: 260, y: 160))
        let w = try XCTUnwrap(s.wheel)
        XCTAssertEqual(w.subject, .structure(id)); XCTAssertEqual(s.wheelRows(w).first { $0.slot == w.slot }?.whyNot, "Undamaged")
        s.down(CGPoint(x: 3, y: 3)); s.up(at)
        XCTAssertFalse(s.hasWheel); XCTAssertTrue(t.strokes().isEmpty)
    }
    func testGiveDropAndRemoveAllUndoWithTheirHolders() throws {
        let (t, s, r, id) = try world()
        let k = try XCTUnwrap(r.part(GiftsDomain.self).forge("sword", of: "copper", for: .ground(99), r))
        s.give(.item(k), to: .being(id), at: [23,19]); publish(t, s)
        XCTAssertEqual(r.souls[id]?.items[.weapon], k); XCTAssertEqual(r.items[k]?.holder, .being(id))
        s.give(.item(k), to: .tile(44), at: [44,0]); publish(t, s)
        XCTAssertNil(r.souls[id]?.items[.weapon]); XCTAssertEqual(r.items[k]?.holder, .ground(44))
        s.apply("gifts.edit.remove", to: .item(k), at: [44,0]); publish(t, s); XCTAssertNil(r.items[k])
        t.desk.undo(); publish(t, s); XCTAssertEqual(r.items[k]?.holder, .ground(44))
        t.desk.undo(); publish(t, s); XCTAssertEqual(r.souls[id]?.items[.weapon], k)
        t.desk.undo(); publish(t, s); XCTAssertNil(r.souls[id]?.items[.weapon]); XCTAssertEqual(r.items[k]?.holder, .ground(99))
    }
    func testGiveOmitsMossGolemAndExplainsWhyAClingingWeaponCannotBeReplaced() throws {
        let (t, s, r, id) = try world(), g = r.part(GiftsDomain.self)
        let giant = try XCTUnwrap(r.create("golem", at: [10,12]))
        let other = try XCTUnwrap(r.create("human", at: [24,19]) { $0.name = "Bea"; $0.born = -25 })
        let axe = try XCTUnwrap(g.forge("axe", of: "gold", for: .being(id), qualities: ["clingy": 1], r))
        let sword = try XCTUnwrap(g.forge("sword", of: "copper", for: .ground(99), r))
        s.desk.choose([giant, id, other]); publish(t, s)
        let give = try XCTUnwrap(Deeds.of(.item(sword), in: s).first { $0.id == "gifts.edit.give" })
        XCTAssertFalse(give.children.contains { $0.name == s.desk.aim.face(giant)?.name })
        let blocked = try XCTUnwrap(give.children.first { $0.name == "Ada Fennel" })
        let ready = try XCTUnwrap(give.children.first { $0.name == "Bea" })
        XCTAssertNotNil(blocked.whyNot)
        give.perform(); s.pickWheel(blocked.slot); publish(t, s)
        XCTAssertTrue(s.hasWheel); XCTAssertEqual(r.souls[id]?.items[.weapon], axe)
        s.pickWheel(ready.slot); publish(t, s)
        XCTAssertEqual(r.souls[other]?.items[.weapon], sword)
    }
    func testGivingToAnArmedWearerRestoresBothWeaponsOnUndo() throws {
        let (t, s, r, id) = try world(), g = r.part(GiftsDomain.self)
        let old = try XCTUnwrap(g.forge("axe", of: "gold", for: .being(id), r))
        let new = try XCTUnwrap(g.forge("sword", of: "copper", for: .ground(99), r))
        s.give(.item(new), to: .being(id), at: [23,19]); publish(t, s)
        XCTAssertEqual(r.souls[id]?.items[.weapon], new); XCTAssertEqual(r.items[old]?.holder, .ground(19 * 64 + 23))
        s.desk.undo(); publish(t, s)
        XCTAssertEqual(r.souls[id]?.items[.weapon], old); XCTAssertEqual(r.items[old]?.holder, .being(id))
        XCTAssertEqual(r.items[new]?.holder, .ground(99))
    }
    func testDoubleClickOnlyLivingSameKindInViewAndShiftTogglesOne() throws {
        let (t, s, r, id) = try world()
        let other = try XCTUnwrap(r.create("human", at: [32,26]))
        _ = r.create("sheep", at: [22,16]); _ = r.create("human", at: [55,55])
        let inside = try XCTUnwrap(r.create("human", at: [21,18]))
        t.hamlet.hide(inside, true); publish(t, s)
        s.down(here, clicks: 2); s.up(here)
        XCTAssertEqual(s.view.chosen, [id, other])
        s.down(here, shift: true); s.up(here)
        XCTAssertEqual(s.view.chosen, [other])
        s.down(here, shift: true); s.up(here)
        XCTAssertEqual(Set(s.view.chosen), [id, other])
        XCTAssertTrue(t.strokes().isEmpty)
    }
    func testEyedropperOnAnimalSoilAndHouseUsesExistingTools() throws {
        let (t, s, r, _) = try world(), house = r.ref()
        _ = try XCTUnwrap(r.create("sheep", at: [10,10]))
        r.structures[house] = Structure(id: house, kind: "house", low: [20,20], high: [22,22])
        r.land.edit(15 * 64 + 15) { $0.soil = .sand; $0.growth = .none; $0.cover = .none }
        publish(t, s)
        for (x, expected) in [(100, "hand.spawn.sheep"), (150, "land.sand"), (210, "towns.raise.house")] {
            let at = CGPoint(x: x, y: x)
            s.down(at, option: true); s.up(at)
            XCTAssertEqual(s.power?.id, expected)
        }
        XCTAssertTrue(t.strokes().isEmpty); XCTAssertTrue(t.pans.isEmpty)
    }
    func testEraseReleaseWaitsForStrokeAndSwapPreservesThePreviousTool() throws {
        let (t, s, _, _) = try world()
        s.take(try XCTUnwrap(s.power(named: "land.sand")))
        s.take(try XCTUnwrap(s.power(named: "land.soil")))
        _ = s.key(Key(.char("t"))); XCTAssertEqual(s.power?.id, "land.sand")
        _ = s.key(Key(.char("v"))); s.down(here)
        _ = s.key(Key(.char("v")), isDown: false); XCTAssertEqual(s.power?.id, "hand.erase")
        s.rightDown(here); XCTAssertFalse(s.hasWheel)
        s.up(here); XCTAssertEqual(s.power?.id, "land.sand")
        s.usher.sort(t.hamlet); XCTAssertEqual(Set(t.strokes().map(\.power)), ["hand.erase"])
        _ = s.key(Key(.char("t"))); XCTAssertEqual(s.power?.id, "land.soil")
    }
    func testRedoKeepsPaintGroupedAndForgetsItOnAnotherChoice() throws {
        let (t, s, r, _) = try world()
        let a = 14 * 64 + 14, b = a + 1, ground = [r.land[a], r.land[b]]
        s.desk.wield(Stroke("land.sand", at: r.land.middle(a)))
        s.desk.wield(Stroke("land.sand", at: r.land.middle(b), isFirst: false)); publish(t, s)
        let sand = [r.land[a], r.land[b]], title = try XCTUnwrap(s.view.undoName)
        XCTAssertNotEqual(ground, sand)
        _ = s.key(Key(.char("u"))); publish(t, s)
        XCTAssertEqual(s.view.redoName, title); XCTAssertEqual([r.land[a], r.land[b]], ground)
        _ = s.key(Key(.char("Z"), shift: true, command: true)); publish(t, s)
        XCTAssertEqual([r.land[a], r.land[b]], sand)
        s.desk.undo(); s.desk.redo(); s.desk.undo(); publish(t, s)
        XCTAssertEqual([r.land[a], r.land[b]], ground)
        s.desk.setAge(.greatRain); publish(t, s); XCTAssertNil(s.view.redoName)
        s.desk.undo(); publish(t, s); XCTAssertNotEqual(r.age, .greatRain)
        s.desk.redo(); publish(t, s); XCTAssertEqual(r.age, .greatRain)
    }
    func testUndoThenPaintBeforeTheNextFrameBranchesHistoryAtTheRightStroke() throws {
        let (t, s, r, _) = try world()
        let a = 14 * 64 + 14, b = 31 * 64 + 31, original = r.land[a]
        s.desk.wield(Stroke("land.sand", at: r.land.middle(a))); publish(t, s)
        XCTAssertNotEqual(r.land[a], original)
        s.desk.undo()
        s.desk.wield(Stroke("land.sand", at: r.land.middle(b))); publish(t, s)
        XCTAssertEqual(r.land[a], original); XCTAssertEqual(r.land[b].soil, .sand)
        XCTAssertNil(s.view.redoName)
    }
    func testErasedWalkerDoesNotPassTheirWheelToANewTenantOfTheSameSpot() throws {
        let (t, s, r, id) = try world()
        s.rightDown(here)
        r.erase(id)
        let new = try XCTUnwrap(r.create("human", at: [23,19]))
        publish(t, s)
        s.up(CGPoint(x: 230, y: 270))
        XCTAssertFalse(s.hasWheel); XCTAssertTrue(t.strokes().isEmpty); XCTAssertTrue(r.isAlive(new))
    }
    func testBuryAndRaiseOnlyTouchThePointedBody() throws {
        for power in ["gore.bury", "gore.raise"] {
            let t = Trial(), r = t.r
            r.setLaw("gore.risen", false)
            let ada = try XCTUnwrap(r.create("human", at: [30,30]) { $0.name = "Ada" })
            let ben = try XCTUnwrap(r.create("human", at: [30,30]) { $0.name = "Ben" })
            r.harm(ada, 9999, .crush); r.harm(ben, 9999, .crush); t.run(0.5)
            var stroke = Stroke(power, at: [30,30], hit: .being(ada))
            stroke.chosen = [ada]; stroke.isLast = true
            _ = r.wield(stroke)
            XCTAssertFalse(r.isAlive(ben)); XCTAssertNotNil(r.souls[ben])
            if power == "gore.bury" { XCTAssertNil(r.souls[ada]) }
            else { XCTAssertTrue(r.isAlive(ada)) }
        }
    }
    func testOpeningDiplomacyFromAKingdomCarriesThatKingdomToTheNextClick() throws {
        let (t, s, r, _) = try world(), g = r.ref()
        r.groups[g] = Group(id: g, kind: .kingdom); r.groups[g]?.middle = [10,10]
        publish(t, s)
        let ally = try XCTUnwrap(Deeds.of(.group(g), in: s).first { $0.id == "states.ally" })
        ally.perform()
        s.down(here); s.up(here); s.usher.sort(t.hamlet)
        let strokes = t.strokes()
        XCTAssertEqual(strokes.count, 1)
        let stroke = try XCTUnwrap(strokes.first)
        XCTAssertEqual(stroke.power, "states.ally"); XCTAssertEqual(stroke.from, .group(g))
    }
    func testRedoRemapsTheBeingSpawnedByAnEarlierStroke() throws {
        let (t, s, r, _) = try world()
        s.desk.wield(Stroke("hand.spawn.sheep", at: [20,20])); publish(t, s)
        let sheep = try XCTUnwrap(r.souls.first { $0.value.species == "sheep" }?.key)
        s.apply("hand.favourite", to: .being(sheep), at: [20,20]); publish(t, s)
        XCTAssertEqual(r.souls[sheep]?.isFavourite, true)
        s.desk.undo(); s.desk.undo(); publish(t, s); XCTAssertNil(r.souls[sheep])
        s.desk.redo(); s.desk.redo(); publish(t, s)
        let replacement = try XCTUnwrap(r.souls.first { $0.value.species == "sheep" })
        XCTAssertTrue(replacement.value.isFavourite)
    }
    func testDragUsesOneDabAndItemCanGoFromPersonToGround() throws {
        let (t, s, r, id) = try world()
        s.quick.power = try XCTUnwrap(s.power(named: "hand.spawn.sheep"))
        s.amount = 8; s.brush.radius = 4
        XCTAssertTrue(s.receiveDrop(CGPoint(x: 200, y: 180)))
        let dab = try XCTUnwrap(t.strokes().first)
        XCTAssertEqual(dab.amount, 1); XCTAssertEqual(dab.brush.radius, 0)
        let item = try XCTUnwrap(r.part(GiftsDomain.self).forge("sword", of: "copper", for: .ground(99), r))
        s.quick.subject = .item(item)
        XCTAssertTrue(s.receiveDrop(here)); publish(t, s); XCTAssertEqual(r.items[item]?.holder, .being(id))
        s.quick.subject = .item(item)
        XCTAssertTrue(s.receiveDrop(CGPoint(x: 200, y: 180))); publish(t, s)
        XCTAssertEqual(r.items[item]?.holder, .ground(18 * 64 + 20))
        s.desk.undo(); publish(t, s); XCTAssertEqual(r.items[item]?.holder, .being(id))
        s.desk.redo(); publish(t, s); XCTAssertEqual(r.items[item]?.holder, .ground(18 * 64 + 20))
    }
    private struct WheelSubject: View {
        let session: GodSession
        var body: some View {
            if case let .being(id)? = session.wheel?.subject, let f = session.desk.aim.face(id) {
                FigureView(kind: f.kind, look: f.look, size: f.giant ? 54 : 36)
                    .rotationEffect(.degrees(f.dead ? -90 : 0))
            }
        }
    }
    func testRingPictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] else { throw XCTSkip("No picture folder") }
        let (t, s, r, id) = try world()
        let house = r.ref(), village = r.ref(), kingdom = r.ref()
        r.structures[house] = Structure(id: house, kind: "house", low: [20,20], high: [22,22])
        r.groups[village] = Group(id: village, kind: .village); r.groups[village]?.name = "Maple Hollow"; r.groups[village]?.parent = kingdom
        r.groups[kingdom] = Group(id: kingdom, kind: .kingdom)
        let item = try XCTUnwrap(r.part(GiftsDomain.self).forge("sword", of: "copper", for: .ground(99), r))
        let giant = try XCTUnwrap(r.create("golem", at: [10,12])), body = try XCTUnwrap(r.create("human", at: [13,18]))
        let wearer = try XCTUnwrap(r.create("human", at: [12,16]) { $0.name = "Bea"; $0.born = -25 })
        _ = try XCTUnwrap(r.part(GiftsDomain.self).forge("axe", of: "gold", for: .being(wearer), qualities: ["clingy": 1], r))
        t.hamlet.hurt(body, 2, push: .zero, cause: .hand); publish(t, s)
        for (n, key) in ["land.sand", "hand.spawn.sheep", "hand.heal", "gifts.bless", "towns.repair", "hand.erase", "states.paint", "hand.magnet"].enumerated() { s.keep(n + 1, try XCTUnwrap(s.power(named: key))) }
        let scenes: [(String, Subject, String?, Int)] = [
            ("person", .being(id), nil, 1), ("giant", .being(giant), nil, 3), ("body", .being(body), nil, 1),
            ("building", .structure(house), nil, 1), ("village", .group(village), nil, 3), ("item", .item(item), nil, 3),
            ("ground", .tile(1200), nil, 1), ("bless", .being(id), "bless", 1), ("harm", .being(id), "harm", 2),
            ("war", .group(village), "war", 0), ("abandon", .group(village), "abandon", 4), ("give", .item(item), "gifts.edit.give", 0),
            ("kingdom", .group(kingdom), nil, 1), ("many", .being(id), nil, 2)]
        let backdrop = NSImage(contentsOfFile: "docs/screenshots/cluster-city.png")
        for size in [CGSize(width: 460, height: 390), CGSize(width: 760, height: 560), CGSize(width: 1200, height: 800)] {
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            for dark in [true, false] {
                let theme = dark ? GodTheme.walnut : GodTheme.parchment
                let whole = ZStack {
                    theme.ground
                    if let backdrop {
                        Image(nsImage: backdrop).resizable().scaledToFill().scaleEffect(1.65)
                            .frame(width: size.width, height: size.height).clipped()
                    }
                    WheelSubject(session: s)
                    GodWheel(s, theme: theme)
                }.frame(width: size.width, height: size.height).clipped().environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: whole); host.frame = CGRect(origin: .zero, size: size)
                let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
                win.isReleasedWhenClosed = false; win.contentView = host; win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)); rep.size = size
                for (name, subject, branch, slot) in scenes {
                    s.desk.choose(name == "give" ? [id, giant, wearer] : name == "many" ? [id, giant] : []); s.refresh()
                    let wheel = ActionWheel(subject: subject, origin: c, anchor: c, press: .reading, branch: branch, slot: slot, dead: name == "body")
                    s.wheel = wheel
                    let rows = s.wheelRows(wheel); XCTAssertTrue(rows.contains { $0.slot == slot }, name)
                    for deed in rows { XCTAssertNotNil(s.power(named: deed.picture), "\(name): \(deed.picture)") }
                    host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: .now + 0.17); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let path = "wheel-\(name)-\(Int(size.width))-\(dark ? "dark" : "light").png"
                    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: path))
                }
            }
        }
    }
}
