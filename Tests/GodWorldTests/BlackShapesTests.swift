import XCTest
import VoxelEngine
import WorldSim
@testable import GodPanel
@testable import GodWorld

final class BlackShapesTests: XCTestCase {
    func testDyesLeaveFacesVisibleEvenWithACoat() throws {
        let t = Trial(), r = t.r
        let id = try XCTUnwrap(r.create("crystalfolk", at: [12, 12]))
        t.run(1)
        let g = try XCTUnwrap(r.souls[id]?[.make])
        XCTAssertNotEqual(g, 0)
        for coat in BodyMakes.coats {
            r.setTrait(g, coat.id, true)
            for dye in BodyMakes.strange {
                r.setTrait(g, dye.id, true)
                _ = r.build(id)
                let tuning = t.hamlet.bodies[Int(id.index)].tuning
                XCTAssertEqual(tuning.tint, dye.colour, dye.id)
                XCTAssertLessThanOrEqual(tuning.tinted, 0.6, dye.id)
                XCTAssertGreaterThan(tuning.tinted, 0, dye.id)
                XCTAssertGreaterThan(max(tuning.tint >> 16, tuning.tint >> 8 & 255, tuning.tint & 255), 64, dye.id)
            }
        }
    }

    func testGrowthHasColourAndShading() {
        for g in Growth.allCases where g.isPlant || g == .coral {
            for b in Biome.allCases { for v in 0..<3 { for stage in 0...(g == .wheat ? 2 : 0) {
                for condition in Plants.Condition.allCases where g == .tree || condition == .healthy || condition == .tainted {
                    let boxes = Plants.model(g, b, v, stage, condition).boxes
                    let colours = Set(boxes.map(\.color))
                    XCTAssertTrue(colours.contains { max($0 >> 16, $0 >> 8 & 255, $0 & 255) > 64 }, "\(g) \(b) \(condition)")
                    XCTAssertGreaterThan(colours.count, 1, "\(g) \(b) \(condition)")
                }
            } } }
        }
    }

    func testCrowdedVillage() throws {
        let centre = CGPoint(x: 310, y: 180), bounds = CGRect(x: 0, y: 0, width: 620, height: 360)
        var marks: [(Mark, CGPoint)] = (0..<40).map { (Mark(.leader, at: .zero, text: "Leader \($0)"), centre) }
        marks.append((Mark(.name, at: .zero, text: "Oak 40", village: 3), centre))
        marks.append((Mark(.king, at: .zero, text: "Tim, king of Moss", village: 3), centre))
        marks.append((Mark(.name, at: .zero, text: "Elm 12", village: 4), CGPoint(x: 95, y: 75)))
        func plates(_ tile: CGFloat) throws -> [CGRect] {
            var layout = MapLabels(bounds: bounds, tile: tile)
            let labels = layout.ordered(marks)
            XCTAssertEqual(labels.first?.0.text, "Oak 40\nTim, king of Moss")
            XCTAssertFalse(labels.contains { $0.0.text == "Oak 40" })
            var accepted: [CGRect] = []
            for (mark, point) in labels {
                let size = CGSize(width: 140, height: mark.kind == .king ? 36 : 20)
                guard let rect = layout.place(size, near: point) else { continue }
                XCTAssertTrue(bounds.contains(rect))
                XCTAssertFalse(accepted.contains { $0.intersects(rect) })
                accepted.append(rect)
            }
            return accepted
        }
        let near = try plates(24), far = try plates(3)
        XCTAssertEqual(far.count, 2)
        XCTAssertGreaterThan(near.count, far.count)
        XCTAssertLessThan(near.count, marks.count)
    }
}
