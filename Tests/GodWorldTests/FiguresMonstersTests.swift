import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class FiguresMonstersTests: XCTestCase {
    // CityPlaceArtTests exercises every posture of the boats with the city's hulls.
    private static let kinds = BodyKind.allCases.filter { k in
        k.rawValue >= BodyKind.snapbud.rawValue && !FiguresPeoples.boats.contains { $0.kind == k } && !GiantPose.usesRig(String(describing: k))
    }
    private static let boxes: [String: [Box]] = { var o: [String: [Box]] = [:]; for case let .define(id, b) in FiguresMonsters.models { o["\(id)"] = b }; return o }()
    private func costume(_ k: BodyKind, _ p: Posture) -> CrowdCostume? { FiguresMonsters.costumes.first { $0.kind == k.rawValue && $0.posture == p.rawValue } }
    private func frames(_ k: BodyKind, _ p: Posture, _ build: Int = 0) -> [[Box]] { (costume(k, p)?.frames[build] ?? []).map { Self.boxes["\($0)"] ?? [] } }
    private func span(_ b: [Box]) -> (low: SIMD3<Float>, high: SIMD3<Float>) { b.reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (simd_min($0.0, $1.low), simd_max($0.1, $1.high)) } }

    /// A posture without a costume is a body nobody sees; a frame without boxes blinks.
    func testEveryMonsterCanBeSeenWhateverItDoes() { XCTAssertEqual(Self.boxes.count, FiguresMonsters.models.count, "a figure is drawn over another")
        for k in Self.kinds + [.round] { for p in FiguresMonsters.Act.allCases.flatMap(\.postures) { guard let c = costume(k, p) else { XCTFail("\(k) vanishes when \(p)"); continue }
            for (n, f) in c.frames.enumerated() { XCTAssertFalse(f.isEmpty); for id in f { XCTAssertFalse((Self.boxes["\(id)"] ?? []).isEmpty, "\(k) \(n) blinks when \(p)") } } } } }
    func testEveryShotHasItsOwnLook() { let c = costume(.round, .standing)!; XCTAssertEqual(c.frames.count, Shot.allCases.count); XCTAssertEqual(Set(c.frames.map { "\(Self.boxes["\($0[0])"]!)" }).count, Shot.allCases.count) }
    func testLegsMoveAndBlowsShow() { for k in Self.kinds { let still = "\(frames(k, .standing)[0])", walk = Set(frames(k, .walking).map { "\($0)" }); XCTAssertGreaterThan(walk.count, 1, "\(k) glides"); XCTAssertFalse(frames(k, .striking).allSatisfy { "\($0)" == still }, "\(k) strikes unseen") } }
    /// The dead must not be taken for the living.
    func testTheDeadLieLow() { for k in Self.kinds { let up = span(frames(k, .standing)[0]).high.z, down = span(frames(k, .dead)[0]).high.z; XCTAssertLessThan(down, up, "\(k) dies standing") } }
    /// Buried feet or a corpse in the air.
    func testNobodySinksIntoTheGround() { for k in Self.kinds { for p in [Posture.standing, .dead] { let z = span(frames(k, p)[0]).low.z; XCTAssertGreaterThan(z, -1.5, "\(k) \(p)"); if p == .dead { XCTAssertLessThan(z, 2, "\(k) hangs dead in the air") } } } }
    /// The engine leaves a sheet over its limits a plain bar for ever. Closest up, one cell is one texel.
    func testEveryFigureFitsItsSheet() { for (id, b) in Self.boxes { let s = span(b), far = simd_max(abs(s.low), abs(s.high)), reach = hypot(far.x, far.y) * Float(2).squareRoot()
        let w = reach * 2 + 3, h = reach * 6.8 / 5.5 + max(0, s.high.z) - min(0, s.low.z) + 4; XCTAssertLessThan(w, 512, id); XCTAssertLessThan(h, 512, id); XCTAssertLessThan(w * h * 128, 8 * 1_048_576, id) } }
}
