import SwiftUI
import XCTest
@testable import GodPanel
import VoxelEngine
import WorldSim
@testable import GodWorld
@testable import ColbyGPUCluster

final class CityCastTests: XCTestCase {
    private let city = CityWardrobe.shared, realm = CityWardrobe.realm
    private func costume(_ k: BodyKind, _ p: Posture) throws -> CrowdCostume {
        try XCTUnwrap(realm.costumes.first { $0.kind == k.rawValue && $0.posture == p.rawValue })
    }
    private func boxes(_ id: ModelID) throws -> [Box] {
        for case let .define(key, body) in realm.models where key == id { return body }
        return try XCTUnwrap(nil as [Box]?, "Missing figure \(id)")
    }
    @MainActor func testCityPowerPictures() throws {
        lendFigures(realm.models, realm.costumes)
        lendPowerPlaces(CityPlaceArt())
        lendPowerModels(CityWardrobe.powerModel)
        let powers = Realm.powers + (CityPower.kind + CityPower.cruel).map { $0.power("City") }
        var seen: [Data: String] = [:]
        for power in powers {
            let picture = PowerPicture(power, size: 28)
            let id = picture.subjectID
            if id == "land.plant.tree" || id == "hand.spawn.human" || (id.hasPrefix("hand.spawn.") && GiantPose.usesRig(String(id.dropFirst("hand.spawn.".count)))) {
                XCTAssertTrue(picture.kind != nil || picture.portrait != nil, "Missing city model: \(power.id)")
            }
            let renderer = ImageRenderer(content: picture.frame(width: 32, height: 32).environment(\.displayScale, 2))
            renderer.scale = 2
            let pixels = try XCTUnwrap(renderer.cgImage?.dataProvider?.data, power.id) as Data
            XCTAssertTrue(pixels.contains { $0 != 0 }, "Empty: \(power.id)")
            if let other = seen.updateValue(power.id, forKey: pixels) {
                XCTFail("Same picture: \(other), \(power.id)")
            }
        }
    }
    @MainActor func testAlbumPictures() throws {
        lendFigures(realm.models, realm.costumes)
        lendPowerModels(CityWardrobe.powerModel)
        let entries = Lore.all(.species).sorted { ($0.group, $0.name) < ($1.group, $1.name) }
        let images = try entries.map { entry in
            let kind = try XCTUnwrap(Lore.species[entry.id]?.kind, entry.name)
            let image = try XCTUnwrap(FigureView(kind: kind, species: entry.id).image(), entry.name)
            // A two-texel city spark is only an 8 × 8 cube when enlarged.
            XCTAssertGreaterThan(max(image.width, image.height), 8, entry.name)
            return image
        }
        guard let path = ProcessInfo.processInfo.environment["CGC_STRIP"] else { return }
        let columns = 12
        let sheet = Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach(0..<((entries.count + columns - 1) / columns), id: \.self) { row in
                GridRow {
                    ForEach((row * columns)..<min((row + 1) * columns, entries.count), id: \.self) { index in
                        VStack(spacing: 4) {
                            HStack(spacing: 6) {
                                Image(decorative: images[index], scale: 1).interpolation(.high)
                                    .resizable().scaledToFit().frame(width: 48, height: 48)
                                Image(decorative: images[index], scale: 1).renderingMode(.template)
                                    .resizable().scaledToFit().frame(width: 32, height: 32).foregroundStyle(.gray)
                            }
                            Text(entries[index].name).font(.system(size: 11)).multilineTextAlignment(.center)
                                .frame(width: 104, height: 28, alignment: .top)
                        }.frame(width: 108, height: 88).background(Color(rgb: 0x36302B))
                    }
                }
            }
        }.padding(8).foregroundStyle(.white).background(Color(rgb: 0x221F1D))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appending(path: "album183.png"))
    }
    func testTownUsesCityBodiesAndGait() throws {
        XCTAssertFalse(Figures.costumes.contains { $0.kind == BodyKind.civilian.rawValue })
        for c in city.costumes where c.kind <= BodyKind.medic.rawValue {
            let k = try XCTUnwrap(BodyKind(rawValue: c.kind)), p = try XCTUnwrap(Posture(rawValue: c.posture))
            let game = try costume(k, p)
            if k != .civilian { XCTAssertEqual(game, c); continue }
            XCTAssertEqual(game.cloth, c.cloth)
            for cut in 0..<FiguresPeoples.Wear.styles {
                XCTAssertEqual(game.frames[cut], c.frames[cut], "\(k) \(p)")
                for id in c.frames[cut] { XCTAssertEqual(c.joints[id], game.joints[id]); XCTAssertEqual(c.close[id], game.close[id]) }
                if p == .dead { XCTAssertEqual(game.frames[Figures.townCuts + cut], c.frames[c.frames.count / 2 + cut]) }
            }
        }
    }
    func testChildrenKeepTheFaceAndTheFallenStayDown() throws {
        let child = Int(FiguresPeoples.Wear(dress: .child).byte)
        let standing = try costume(.civilian, .standing), adult = try boxes(standing.frames[0][0]), small = try boxes(standing.frames[child][0])
        func height(_ body: [Box]) -> Float { body.map(\.high.z).max()! }
        XCTAssertLessThan(height(small), height(adult))
        let face = try XCTUnwrap(adult.first { $0.high - $0.low == SIMD3<Float>(5, 6, 6) })
        XCTAssertTrue(small.contains { $0.high - $0.low == face.high - face.low && $0.color == face.color })
        for p in [Posture.sleeping, .down, .dead] {
            let c = try costume(.civilian, p)
            for i in [0, child] { XCTAssertLessThan(try height(boxes(c.frames[i][0])), height(small)) }
            XCTAssertNotEqual(try costume(.dog, p).frames, try costume(.dog, .standing).frames)
        }
    }
    func testRunningKeepsTheAxeAndSpearOnBothBodies() throws {
        let town = try costume(.civilian, .running)
        let elf = try XCTUnwrap(FiguresPeoples.byKind[.elf])
        func running(_ weapon: FiguresPeoples.Weapon) throws -> ([Box], [Box]) {
            let w = FiguresPeoples.Wear(weapon: weapon)
            let id = FiguresPeoples.name(elf, w, .run, 0)
            for case let .define(key, body) in FiguresPeoples.define(.elf, look: UInt16(w.byte) << 8) where key == id {
                return (try boxes(town.frames[Int(w.byte)][0]), body)
            }
            return try XCTUnwrap(nil as ([Box], [Box])?, "Missing elf pose \(id)")
        }
        let sword = try running(.sword)
        for weapon in [FiguresPeoples.Weapon.axe, .spear] {
            let held = try running(weapon)
            XCTAssertNotEqual(held.0, sword.0)
            XCTAssertNotEqual(held.1, sword.1)
        }
    }
    func testTownSwordHelmetAndBreastplateHaveSeparateDyes() throws {
        let town = try costume(.civilian, .standing)
        let wear = FiguresPeoples.Wear(dress: .armour, weapon: .sword)
        let body = try boxes(town.frames[Int(wear.byte)][0])
        let colours = Set(body.map(\.color))
        for key in [CrowdCostume.plate, CrowdCostume.helm, CrowdCostume.metal] {
            XCTAssertTrue(colours.contains(key), "Missing dye \(key) in the city's armoured outfit")
        }
    }
    func testFineCrownSwordAndSpearKeepTheirMetalAndTheRifleIsCarved() throws {
        let town = try costume(.civilian, .standing)
        for w in [FiguresPeoples.Wear(weapon: .sword), .init(weapon: .spear), .init(dress: .crown), .init(dress: .crown, weapon: .sword)] {
            let id = town.frames[Int(w.byte)][0], recipe = try XCTUnwrap(town.close[id]), fine = recipe.boxes()
            let metal = recipe.coarse.filter { $0.material == .metal }
            XCTAssertFalse(metal.isEmpty)
            XCTAssertEqual(fine.filter { $0.material == .metal }.map(\.high.z).max(), metal.map { $0.high.z * 2 }.max(), id)
        }
        let rifle = try costume(.rifle, .standing), id = rifle.frames[0][0], recipe = try XCTUnwrap(rifle.close[id])
        let muzzle = try XCTUnwrap(recipe.coarse.filter { $0.material == .metal }.max { $0.high.x < $1.high.x })
        let fine = recipe.boxes(), tip = muzzle.high.x * 2
        let end = fine.filter { $0.high.x == tip && $0.material == .metal }
        XCTAssertFalse(end.isEmpty)
        XCTAssertTrue(end.allSatisfy { $0.low.y > 2 * muzzle.low.y && $0.high.y < 2 * muzzle.high.y })
    }
    func testScoutAndBirdUseTheCityFrames() throws {
        for k in [BodyKind.alien, .crow] {
            let walk = try XCTUnwrap(Figures.costumes.first { $0.kind == k.rawValue && $0.posture == Posture.walking.rawValue })
            for (beat, id) in walk.frames[0].enumerated() {
                let pose = k == .alien ? CityVoxelFantasy.scout(beat: beat, walking: true, scanning: false) : CityBirdModels.woodBird(beat: beat)
                var expected = pose.engineBoxes()
                if k == .crow { for i in expected.indices { expected[i].low *= Float(CityScale.woodBirdScale); expected[i].high *= Float(CityScale.woodBirdScale) } }
                let model = Figures.models.compactMap { change -> [Box]? in if case let .define(key, b) = change, key == id { return b }; return nil }.first
                XCTAssertEqual(model, expected, id)
            }
        }
    }
}
