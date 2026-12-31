import Foundation
import XCTest
import VoxelEngine
@testable import WorldSim
@testable import GodWorld

final class StepTests: XCTestCase {
    func testSoles() throws {
        var boxes = [ModelID: [Box]]()
        for case let .define(id, b) in Figures.models { boxes[id] = b }
        var rows = "kind,posture,build,cycle,pace,scale,beat,ground\n"
        for c in Figures.costumes where c.posture == Posture.walking.rawValue || c.posture == Posture.running.rawValue {
            let k = BodyKind(rawValue: c.kind)!, n = Nature.of(k), scale = k == .kaiju || k == .golem ? 4 : 1
            for (build, ids) in c.frames.enumerated() {
                if boxes[ids[0]] == nil { for case let .define(id, b) in FiguresPeoples.define(k, look: UInt16(build) << 8) { boxes[id] = b } }
                for (beat, id) in ids.enumerated() {
                    let floor = boxes[id]!.filter { $0.low.z == 0 }.map { "\(Int($0.low.x)):\(Int($0.high.x)):\(Int($0.low.y)):\(Int($0.high.y))" }.joined(separator: " ")
                    rows += "\(k),\(c.posture == Posture.walking.rawValue ? "walk" : "run"),\(build),\(n.stride),\(c.posture == Posture.walking.rawValue ? n.pace : n.run),\(scale),\(beat),\(floor)\n"
                }
            }
        }
        if let folder = ProcessInfo.processInfo.environment["CGC_STRIP"] { try rows.write(toFile: folder + "/before.csv", atomically: true, encoding: .utf8) }
    }
}
