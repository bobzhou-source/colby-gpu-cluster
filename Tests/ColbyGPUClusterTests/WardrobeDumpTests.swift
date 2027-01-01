import Foundation
import XCTest
import VoxelEngine
@testable import ColbyGPUCluster

final class WardrobeDumpTests: XCTestCase {
    func testAllPoses() throws {
        guard let out = ProcessInfo.processInfo.environment["CGC_STRIP"] else { throw XCTSkip() }
        let city = CityWardrobe.shared
        var text = "", fine = [ModelID: FineFigure.Recipe](), poses = 0
        func record(_ id: String, _ body: [Box]) {
            text += "\(id) \(body.count)\n"
            for b in body {
                for p in [b.low, b.high] { text += "\(p.x.bitPattern) \(p.y.bitPattern) \(p.z.bitPattern) " }
                if let n = b.normal { text += "n\(n.x.bitPattern) \(n.y.bitPattern) \(n.z.bitPattern) " }
                text += "\(b.color) \(b.material.rawValue) \(b.emission) \(b.emissionGroup) \(b.ao)\n"
            }
        }
        for c in city.costumes {
            text += "\(c.kind) \(c.posture) \(c.cloth) \(c.fallen) \(c.ownLegs)\n"
            for frames in c.frames {
                for id in frames {
                    text += "\(id) \(String(describing: c.joints[id]))\n"; poses += 1
                    if let r = c.close[id] { fine[id] = r }
                }
            }
        }
        for case let .define(id, b) in city.models { record(id, b) }
        for id in fine.keys.sorted() { record("fine." + id, fine[id]!.boxes()) }
        print("CITY \(city.costumes.count) costumes, \(poses) frames, \(city.models.count) models, \(fine.count) fine")
        try text.write(to: URL(fileURLWithPath: out).appendingPathComponent("wardrobe.txt"), atomically: true, encoding: .utf8)
    }
}
