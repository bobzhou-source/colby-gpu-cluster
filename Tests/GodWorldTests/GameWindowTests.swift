import XCTest
@testable import GodPanel
@testable import GodWorld

@MainActor final class GameWindowTests: XCTestCase {
    func testCloseOnlyStillWaitsForAReopenableWorld() async throws {
        let s = Sitting(); defer { try? FileManager.default.removeItem(at: s.shelf.folder) }
        s.beat(); s.session.createdWorld(); s.session.autosaveMinutes = 0
        s.session.tick(600); XCTAssertFalse(s.session.isSaving)
        var closed = false
        s.session.depart { closed = true }
        XCTAssertFalse(closed); XCTAssertTrue(s.session.isSaving)
        for _ in 0..<40 where !closed { s.beat(2); s.session.tick(); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(closed)
        let saved = try XCTUnwrap(s.shelf.list().first)
        XCTAssertNotNil(saved.autosaveOf)
        let world = try Desk(opening: s.shelf.open(saved).world)
        XCTAssertEqual(world.land.width, s.desk.land.width)
    }
    func testAutosaveIntervalDoesNotOverridePause() {
        let s = Sitting(); s.beat(); s.session.autosaveMinutes = 1
        s.session.tick(59); XCTAssertFalse(s.session.isSaving)
        s.session.pause(); s.session.tick(5); XCTAssertFalse(s.session.isSaving)
        s.session.pause(); s.session.tick(); XCTAssertTrue(s.session.isSaving)
    }
}
