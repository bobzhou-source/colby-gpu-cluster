import XCTest
import simd
import VoxelEngine
import WorldSim
@testable import GodWorld

final class GiftsLooseTests: XCTestCase {
    func testBusyField() throws {
        let t = Trial(seed: 17), r = t.r, land = r.part(LandDomain.self), gifts = r.part(GiftsDomain.self)
        var ids: [Ref] = []
        for i in 0..<500 {
            let k = try XCTUnwrap(gifts.forge(Things.items[i % Things.items.count].id, of: "brass", for: .ground(100 + i), r))
            ids.append(k)
        }
        for i in 0..<100 { r.create("human", at: [Float(i % 10 + 20), Float(i / 10 + 20)]) }
        func draw() -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            land.draw(r)
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        let cold = draw()
        t.run(0.5); _ = draw()
        var busy = 0.0, idle = 0.0, elapsed = 0.0
        for step in 0..<120 {
            r.news.scene.removeAll(keepingCapacity: true)
            let start = DispatchTime.now().uptimeNanoseconds
            r.step(1.0 / 30)
            // A skirmish damages a dozen different things every step.
            for j in 0..<12 { r.items[ids[(step * 12 + j) % 500]]?.wear -= 0.001 }
            busy += draw()
            elapsed += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            r.news.scene.removeAll(keepingCapacity: true)
            idle += draw()
            XCTAssertFalse(r.news.scene.contains { if case let .put(_, x) = $0 { return x.model.hasPrefix("god.gear.") }; return false })
        }
        print("500 items ms: cold field \(cold), busy step including draw \(elapsed / 120), busy draw \(busy / 120), still draw \(idle / 120)")
        XCTAssertLessThan(busy / 120, 4)
    }
}
