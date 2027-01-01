import AppKit
import XCTest
@testable import ColbyGPUCluster

@MainActor final class GodWindowTests: XCTestCase {
    func testNextLaunchUsesTheLastChoiceWithoutOpeningAnything() throws {
        let name = "GodWindowTests.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let home = GodBoxHome(defaults: defaults)
        for choice in GodDoor.Place.allCases {
            home.place = choice
            let next = GodBoxHome(defaults: defaults)
            XCTAssertEqual(next.place, choice); XCTAssertNil(next.window); XCTAssertNil(next.preview)
        }
    }

    func testPresetsAndRestoredFramesFitTheCurrentDisplay() {
        let left = CGRect(x: -1440, y: -76, width: 1440, height: 826)
        for size in GodDoor.sizes {
            let frame = CGRect(x: 1000, y: -800, width: size.width, height: size.height + 28)
            let fit = GodDoor.fit(frame, in: left)
            XCTAssertTrue(left.contains(fit)); XCTAssertEqual(fit.width, min(left.width, frame.width))
            XCTAssertEqual(fit.height, min(left.height, frame.height))
        }
        let normal = CGRect(x: -1300, y: 32, width: 960, height: 668)
        XCTAssertEqual(GodDoor.fit(normal, in: left), normal)
        let tiny = CGRect(x: 0, y: 64, width: 720, height: 462)
        XCTAssertEqual(GodDoor.fit(normal, in: tiny), tiny)
    }

    func testEscapeRevealsThenClosesAndTheWindowKeepsItsWorld() throws {
        let name = "GodWindowTests.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let home = GodBoxHome(defaults: defaults), p = CityScenePreview(.godBox)
        let box = try XCTUnwrap(p.box), copy = try XCTUnwrap(box.city)
        box.prepareCapture(on: CitySceneStaticPaths(scape: CityScape.build(snapshot: copy)), clock: { 0 }) { _ in }
        home.keep(p)
        let session = try XCTUnwrap(box.session)
        XCTAssertNil(session.room, "the world opens without a window in front of it")
        session.open(.tile(1)); session.isHidden = true
        XCTAssertTrue(home.escape()); XCTAssertFalse(session.isHidden); XCTAssertNotNil(session.room)
        XCTAssertTrue(home.escape()); XCTAssertNil(session.room); XCTAssertFalse(home.escape())
        session.open(.tile(1)); session.open(.tile(2))
        XCTAssertTrue(home.escape()); XCTAssertEqual(session.subject, .tile(1)); XCTAssertNotNil(session.room)
        XCTAssertTrue(home.escape()); XCTAssertNil(session.room)
        session.open(.world); XCTAssertNotNil(session.book)
        XCTAssertTrue(home.escape()); XCTAssertNil(session.room); XCTAssertFalse(home.escape())
        session.setSpeed(2)
        home.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        let reopened = try XCTUnwrap(home.take())
        XCTAssertTrue(reopened === p); XCTAssertEqual(reopened.box?.session?.speed, 2); XCTAssertNil(home.take())
    }
}
