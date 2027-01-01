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
            for delta in [-0.501, -0.499, 0, 0.499, 0.501] {
                let a = (CGFloat(slot) + delta) * .pi / 4
                let at = CGPoint(x: here.x + sin(a) * 80, y: here.y - cos(a) * 80)
                XCTAssertEqual(ActionWheel.direction(at, from: here), (slot + Int(delta.rounded())) & 7)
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
                XCTAssertTrue(bounds.contains(CGRect(x: c.x - 190, y: c.y - 114, width: 380, height: 228)))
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
        XCTAssertEqual(s.wheel?.anchor, CGPoint(x: 260, y: 200))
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
        let k = try XCTUnwrap(r.part(GiftsDomain.self).forge("sword", of: "iron", for: .ground(99), r))
        s.give(.item(k), to: .being(id), at: [23,19]); publish(t, s)
        XCTAssertEqual(r.souls[id]?.items[.weapon], k); XCTAssertEqual(r.items[k]?.holder, .being(id))
        s.give(.item(k), to: .tile(44), at: [44,0]); publish(t, s)
        XCTAssertNil(r.souls[id]?.items[.weapon]); XCTAssertEqual(r.items[k]?.holder, .ground(44))
        s.apply("gifts.edit.remove", to: .item(k), at: [44,0]); publish(t, s); XCTAssertNil(r.items[k])
        t.desk.undo(); publish(t, s); XCTAssertEqual(r.items[k]?.holder, .ground(44))
        t.desk.undo(); publish(t, s); XCTAssertEqual(r.souls[id]?.items[.weapon], k)
        t.desk.undo(); publish(t, s); XCTAssertNil(r.souls[id]?.items[.weapon]); XCTAssertEqual(r.items[k]?.holder, .ground(99))
    }
    func testRingPictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] else { throw XCTSkip("No picture folder") }
        let (t, s, r, id) = try world()
        let house = r.ref(), village = r.ref(), kingdom = r.ref()
        r.structures[house] = Structure(id: house, kind: "house", low: [20,20], high: [22,22])
        r.groups[village] = Group(id: village, kind: .village); r.groups[village]?.name = "Maple Hollow"; r.groups[village]?.parent = kingdom
        r.groups[kingdom] = Group(id: kingdom, kind: .kingdom)
        let item = try XCTUnwrap(r.part(GiftsDomain.self).forge("sword", of: "iron", for: .ground(99), r))
        let giant = try XCTUnwrap(r.create("golem", at: [10,12])), body = try XCTUnwrap(r.create("human", at: [13,18]))
        t.hamlet.hurt(body, 2, push: .zero, cause: .hand); publish(t, s)
        for (n, key) in ["land.sand", "hand.spawn.sheep", "hand.heal", "gifts.bless", "towns.repair", "hand.erase", "states.paint", "hand.magnet"].enumerated() { s.keep(n + 1, try XCTUnwrap(s.power(named: key))) }
        let scenes: [(String, Subject, String?, Int)] = [
            ("person", .being(id), nil, 1), ("giant", .being(giant), nil, 3), ("body", .being(body), nil, 1),
            ("building", .structure(house), nil, 1), ("village", .group(village), nil, 3), ("item", .item(item), nil, 3),
            ("ground", .tile(1200), nil, 1), ("bless", .being(id), "bless", 1), ("harm", .being(id), "harm", 2),
            ("war", .group(village), "war", 0), ("abandon", .group(village), "abandon", 4), ("give", .item(item), "gifts.edit.give", 0),
            ("many", .being(id), nil, 2)]
        let backdrop = NSImage(contentsOfFile: "docs/screenshots/cluster-city.png")
        for size in [CGSize(width: 460, height: 390), CGSize(width: 760, height: 560), CGSize(width: 1200, height: 800)] {
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            for dark in [true, false] {
                let theme = dark ? GodTheme.walnut : GodTheme.parchment
                let whole = ZStack {
                    theme.ground
                    if let backdrop { Image(nsImage: backdrop).resizable().scaledToFill().scaleEffect(1.65) }
                    FigureView(kind: .civilian, size: 36)
                    GodWheel(s, theme: theme)
                }.frame(width: size.width, height: size.height).clipped().environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: whole); host.frame = CGRect(origin: .zero, size: size)
                let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
                win.isReleasedWhenClosed = false; win.contentView = host; win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)); rep.size = size
                for (name, subject, branch, slot) in scenes {
                    s.desk.choose(name == "many" || name == "give" ? [id, giant] : []); s.refresh()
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
