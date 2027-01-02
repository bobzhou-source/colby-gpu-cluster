import AppKit
import WorldSim
import XCTest
@testable import GodPanel
@testable import GodWorld

@MainActor final class PrayerPanelTests: XCTestCase {
    private func request(_ t: Sitting, id: Ref = 1) -> PrayerSight {
        PrayerSight(id: id, words: "Rain, please.", name: "Ada Fennel", line: "Maple Hollow, with six others",
                    power: "sky.rain", powerName: "Rain", subject: .being(t.add(22, 18)), place: [22, 18], portrait: BodyKind.civilian.rawValue)
    }
    private func present(_ prayers: [PrayerSight], in t: Sitting) -> GodSession {
        let g = GodSession(desk: t.desk, host: t.session.host, shelf: t.shelf, store: nil)
        g.desk.mail.withLockUnchecked { $0.view.prayers = prayers }
        g.refresh()
        return g
    }
    func testGoThereAndTakingAPowerAreSeparateAndNeitherCasts() throws {
        let t = Sitting(), p = request(t), g = present([p], in: t)
        var flights: [SIMD2<Float>] = []
        g.host.fly = { flights.append($0) }
        let w = PanelTests.host(g, large: false); defer { w.close() }
        let plate = try XCTUnwrap(w.controls["Prayer"])
        XCTAssertGreaterThanOrEqual(plate.minY, 56)
        XCTAssertGreaterThanOrEqual(plate.minX, 52)
        XCTAssertLessThanOrEqual(plate.maxX, w.frame.width - 52)
        for key in ["prayer.go.1", "prayer.take.1", "prayer.later"] {
            XCTAssertTrue(plate.contains(try XCTUnwrap(w.controls[key])), key)
        }
        try w.press("prayer.go.1")
        XCTAssertEqual(flights, [p.place]); XCTAssertNil(g.power)
        try w.press("prayer.take.1")
        XCTAssertEqual(g.power?.id, "sky.rain"); XCTAssertEqual(flights.count, 1)
        XCTAssertTrue(g.key(Key(.char("k"))))
        XCTAssertEqual(g.power?.id, "sky.rain", "Taking the same suggestion must not put it away")
        g.usher.sort(t.hamlet); XCTAssertTrue(t.strokes().isEmpty)
        g.down(CGPoint(x: 220, y: 180)); g.up(CGPoint(x: 220, y: 180)); g.usher.sort(t.hamlet)
        let stroke = try XCTUnwrap(t.strokes().first)
        XCTAssertEqual(stroke.power, "sky.rain"); XCTAssertEqual(stroke.at, p.place)
    }
    func testDismissedPrayersRemainInYouAndSwitchesAreIndependent() throws {
        let t = Sitting(), p = request(t), next = request(t, id: 2), g = present([p, next], in: t)
        let w = PanelTests.host(g, large: true); defer { w.close() }
        XCTAssertEqual(w.ids("prayer.take."), ["prayer.take.1"])
        try w.press("prayer.later")
        XCTAssertEqual(g.prayer?.id, next.id)
        XCTAssertEqual(g.desk.prayers.map(\.isIgnored), [true, false])
        XCTAssertTrue(g.key(Key(.char("j")))); w.settle(); try w.press("filter.You")
        XCTAssertEqual(w.ids("prayer.take."), ["prayer.take.1", "prayer.take.2"])
        try w.press("Show prayers"); XCTAssertFalse(g.showPrayers); XCTAssertTrue(g.showNews)
        try w.press("Show news"); XCTAssertFalse(g.showNews); XCTAssertFalse(g.showPrayers)
        try w.press("Close"); XCTAssertNil(g.prayer)
        XCTAssertTrue(g.key(Key(.char("j")))); w.settle()
        try w.press("prayer.take.1")
        XCTAssertEqual(g.power?.id, "sky.rain"); XCTAssertNil(g.room)
        XCTAssertEqual(g.desk.prayers.count, 2)
    }
    func testReadingTimeStopsDuringDrawingAndAnOldRequestCannotFireAnInstantPower() {
        let t = Sitting()
        var p = request(t); p.power = "sky.next"; p.powerName = "Next age"
        let g = present([p], in: t)
        XCTAssertNil(g.suggestion(p)); XCTAssertFalse(g.key(Key(.char("k"))))
        g.down(CGPoint(x: 40, y: 100)); g.drag(CGPoint(x: 90, y: 130))
        g.tick(7); XCTAssertNil(g.prayer)
        g.up(CGPoint(x: 90, y: 130)); XCTAssertEqual(g.prayer?.id, p.id)
        g.tick(6); XCTAssertNil(g.prayer); XCTAssertTrue(g.desk.prayers.first?.isIgnored == true)
        XCTAssertTrue(t.strokes().isEmpty)
    }
    func testEdgeNoticeFindsAFreeCornerAndDisappearsOnScreen() throws {
        let t = Sitting(), p = request(t), g = present([p], in: t)
        for large in [false, true] {
            let w = PanelTests.host(g, large: large); defer { w.close() }
            let size = w.frame.size, window = CGRect(origin: .zero, size: size)
            let plate = try XCTUnwrap(w.controls["Prayer"]), directions = GodDirections(g, theme: .parchment)
            for x in [-80, size.width / 2, size.width + 80] {
                for y in [-80, size.height / 2, size.height + 80] {
                    let target = CGPoint(x: x, y: y)
                    g.host.project = { _ in target }
                    let ways = directions.ways(size)
                    if window.contains(target) { XCTAssertTrue(ways.isEmpty); continue }
                    let way = try XCTUnwrap(ways.first, "Missing arrow for \(target) in \(size)")
                    XCTAssertEqual(way.request?.id, p.id)
                    XCTAssertTrue(window.insetBy(dx: 8, dy: 8).contains(way.bounds))
                    XCTAssertFalse(way.bounds.intersects(plate))
                    XCTAssertFalse(g.panelRects.contains { way.bounds.intersects($0) }, "Overlaps a desk control at \(target)")
                    XCTAssertGreaterThanOrEqual(way.bounds.minY, 52)
                    XCTAssertLessThanOrEqual(way.bounds.maxY, size.height - 80)
                    XCTAssertEqual(way.angle.radians, atan2(Double(y - way.at.y), Double(x - way.at.x)), accuracy: 0.001)
                    XCTAssertGreaterThanOrEqual(max(abs(way.offset.width), abs(way.offset.height)), 29)
                }
            }
        }
    }
    func testCalendarMatchesTheMonthAndRespectsTheLaw() {
        var view = Desk.View()
        view.year = 7; view.laws["sky.seasons"] = true
        XCTAssertEqual(ClockPlate.date(view, compact: true), "May Spring")
        view.year += 7.0 / 12
        XCTAssertEqual(ClockPlate.date(view, compact: true), "Dec Winter")
        XCTAssertEqual(ClockPlate.date(view, compact: false), "Standby · Winter")
        view.laws["sky.seasons"] = false
        XCTAssertEqual(ClockPlate.date(view, compact: false), "Standby")
    }
}
