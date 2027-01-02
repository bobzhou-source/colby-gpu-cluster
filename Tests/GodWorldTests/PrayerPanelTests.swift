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
        let w = PanelTests.host(g, large: false); defer { w.close() }
        let plate = try XCTUnwrap(w.controls["Prayer"]), directions = GodDirections(g, theme: .parchment)
        g.host.project = { _ in CGPoint(x: 230, y: -80) }
        let way = try XCTUnwrap(directions.ways(w.frame.size).first)
        XCTAssertEqual(way.request?.id, p.id)
        let edge = CGRect(x: way.at.x - 22, y: way.at.y - 22, width: 44, height: 44)
        XCTAssertFalse(edge.intersects(plate)); XCTAssertGreaterThanOrEqual(edge.minY, 52)
        XCTAssertTrue(CGRect(origin: .zero, size: w.frame.size).contains(edge))
        g.host.project = { _ in CGPoint(x: 220, y: 180) }
        XCTAssertTrue(directions.ways(w.frame.size).isEmpty)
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
