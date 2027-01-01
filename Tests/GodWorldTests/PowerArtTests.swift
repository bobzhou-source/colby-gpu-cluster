import AppKit
import SwiftUI
import VoxelEngine
import WorldSim
import XCTest
@testable import GodPanel
import GodWorld

@MainActor final class PowerArtTests: XCTestCase {
    // CityPower.kind and .cruel live in the executable, outside the test target.
    private static let city: [Power] = [
        ("city.heal", "Heal", "...rr.../...rr.../...rr.../rrrrrrrr/rrrrrrrr/...rr.../...rr.../...rr..."),
        ("city.soldiers", "Soldiers", "..EEEE../.EeeeeE./EEEEEEEE/..ssss../..sksk../..ssss../.EeeeeE./.EeEEeE."),
        ("city.rebuild", "Rebuild", "......yy/.....yy./gggg.n../gGGgn.../gGGn..../ggngg.../.n.gGg../n..ggg.."),
        ("city.golem", "Moss Golem", "..eele../.eggggE./.gygyge./.gggggg./egGGGGge/gg.gg.gg/...gg.../..gg.gg."),
        ("city.dragon", "Dragon", "r......r/rr.rr.rr/rrrrrrrr/.rRrrRr./..rrrr../...rr.../...ooo../....yy.."),
        ("city.rain", "Rain", "..gggg../.gggggg./gggggggg/GGGGGGGG/.b..b..b/b..b..b./..b..b../.b..b..."),
        ("city.snow", "Snow", "...cc.../.c.cc.c./..cwwc../ccwwwwcc/ccwwwwcc/..cwwc../.c.cc.c./...cc..."),
        ("city.sun", "Sunshine", "y..yy..y/.y....y./..oyyo../y.yyyy.y/y.yyyy.y/..oyyo../.y....y./y..yy..y"),
        ("city.peace", "Peace", "......ww/..w..www/.wwwwww./owwwwww./..wwwww./...www../e.eww.../.ee....."),
        ("city.zombies", "Zombies", "..eeee../.elllle./.lrllkl./.llllll./..lkkl../ee.ll.ee/nnnNNnnn/NNNNNNNN"),
        ("city.godzilla", "Godzilla", "...EEE../..EeyEE./..EEEEEE/E..EEww./EE.EEE../.EEEEEE./..EEEEE./..EE.EE."),
        ("city.meteor", "Meteor", "......yo/....yoo./...yoor./..oorr../.gGoo.../gGGGo.../gGgG..../.gg....."),
        ("city.fire", "Fire", "...r..../..rr..r./..ror.r./.rrorrr./.rooorr./rooyyoor/royywyor/.ryywyr."),
        ("city.crash", "Car crash", "......../.y..rrr./..yrccrr/y.orrrrr/..yrrrrr/.y.kr.rk/...kk.kk/GGGGGGGG"),
        ("city.saucer", "Saucer", "......../...cc.../..cwwc../gggggggg/GyGyGyGG/...ll.../..llll../.llllll."),
        ("city.cthulhu", "Cthulhu", "..eeee../.eeeeee./.eykkye./.eeeeee./..EeEe../.E.eE.e./E.e..E.e/bbBbbBbb"),
        ("city.king", "Yellow King", "y.y.y.y./yyyyyyy./yoyoyoy./.wwwww../.wkwkw../.wwwww../yyyyyyy./yyyyyyy."),
        ("city.storm", "Storm", ".GGGGG../GGGGGGG./GGGGGGGG/...yy.../..yy..../.yyyyy../...yy.../..y.....")
    ].map { Power($0.0, .world, "City", $0.1, "", .click, icon: $0.2.split(separator: "/").map(String.init)) }

    private func inventory(_ powers: [Power]) {
        var groups: [String: [String]] = [:]
        for power in powers {
            let key: String
            if power.icon.isEmpty || power.tab == .life || power.tab == .peoples,
               let suffix = power.id.split(separator: ".").last, let kind = Lore.species[String(suffix)]?.kind,
               Pictures.costumes[kind.rawValue] != nil {
                key = "figure \(kind)"
            } else if power.icon.isEmpty || power.icon == Art.tab(power.tab) {
                key = "tab \(power.tab.rawValue)"
            } else { key = power.icon.joined(separator: "/") }
            groups[key, default: []].append(power.id)
        }
        print("Before PowerArt: \(powers.count) powers including \(Self.city.count) from the city")
        for key in groups.keys.sorted() {
            let ids = groups[key]!
            if key.hasPrefix("tab ") || ids.count > 1 { print("\(key): \(ids.joined(separator: ", "))") }
        }
    }

    func testPortraitMetalMatchesSteelOrTheChosenMetal() throws {
        func pixels(_ colour: UInt32, metal: UInt32 = 0) throws -> Data {
            let box = Box(low: .zero, high: [1, 1, 1], color: colour, material: .matte)
            let image = try XCTUnwrap(Pictures.raster([box], .zero, metal: metal))
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        XCTAssertEqual(try pixels(CrowdCostume.metal), try pixels(CrowdCostume.smith[0]))
        XCTAssertEqual(try pixels(CrowdCostume.metal, metal: 0xd07a45), try pixels(0xd07a45))
    }

    func testPowerPictures() throws {
        let powers = Realm.powers + Self.city
        inventory(powers)
        let ids = Set(powers.map(\.id))
        for (id, rows) in PowerArt.controls {
            XCTAssertEqual(rows.count, 24, id)
            XCTAssertTrue(rows.allSatisfy { $0.count == 24 && $0.allSatisfy { PowerArt.palette[$0] != nil } }, id)
        }
        for (id, rows) in PowerArt.art {
            XCTAssertTrue(ids.contains(id), "Unknown power: \(id)")
            XCTAssertEqual(rows.count, 24, id)
            XCTAssertTrue(rows.allSatisfy { $0.count == 24 && $0.allSatisfy { PowerArt.palette[$0] != nil } }, id)
        }
        var seen: [Data: String] = [:]
        for power in powers {
            let picture = PowerPicture(power, size: 28)
            // CityCastTests renders these with the app's actual wardrobe, grove and rigs.
            let id = picture.subjectID
            if id == "land.plant.tree" || id == "hand.spawn.human" { continue }
            if id.hasPrefix("hand.spawn."), GiantPose.usesRig(String(id.dropFirst("hand.spawn.".count))) { continue }
            if picture.kind == nil && picture.portrait == nil {
                let rows = picture.rows
                XCTAssertNotEqual(rows, Art.tab(power.tab), power.id)
                XCTAssertEqual(rows.count, 24, "Missing 24-dot painting: \(power.id)")
            }
            let renderer = ImageRenderer(content: picture.frame(width: 32, height: 32).environment(\.displayScale, 2))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage, power.id)
            let pixels = try XCTUnwrap(image.dataProvider?.data, power.id) as Data
            XCTAssertTrue(pixels.contains { $0 != 0 }, "Empty: \(power.id)")
            if let other = seen.updateValue(power.id, forKey: pixels) {
                XCTFail("Same picture: \(other), \(power.id)")
            }
        }
        guard let path = ProcessInfo.processInfo.environment["CGC_STRIP"] else { return }
        for dark in [false, true] {
            for start in stride(from: 0, to: powers.count, by: 80) {
                let page = Array(powers[start..<min(start + 80, powers.count)])
                let grid = Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(0..<((page.count + 7) / 8), id: \.self) { row in
                        GridRow {
                            ForEach(page[(row * 8)..<min(row * 8 + 8, page.count)]) { p in
                                VStack(spacing: 3) {
                                    PowerPicture(p, size: 28).frame(height: 36)
                                    Text(p.name).font(.system(size: 11)).lineLimit(2).multilineTextAlignment(.center)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(width: 110, height: 29, alignment: .top)
                                }.frame(width: 116, height: 70)
                            }
                        }
                    }
                }.padding(8).foregroundStyle(dark ? Color.white : .black)
                    .background(Color(rgb: dark ? 0x2D2B28 : 0xF2EEE2))
                    .environment(\.displayScale, 2)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: grid)
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appending(path: "powers-\(dark ? "dark" : "light")-\(start / 80 + 1).png"))
            }
        }
    }
}
