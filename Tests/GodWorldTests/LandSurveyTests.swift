import XCTest
import WorldSim
@testable import GodWorld

final class LandSurveyTests: XCTestCase {
    func testMeadow() { survey(.blank, 1, 32, 50) }
    func testPort() { survey(.blank, 2, 32, 50) }
    func testCity() { survey(.city, 3, 40, 50) }
    func testContinent() { survey(.continent, 597584, 128, 4) }
    func testLights() { survey(.blank, 5, 32, 5, "gliderling", 40) }
    func testAnt() { survey(.blank, 6, 32, 5, "antBlack", 4) }
    func testWorm() { survey(.blank, 7, 32, 5, "worm", 4) }
    func testVent() { survey(.blank, 8, 32, 5, "ventsolder") }
    func testSolo() { survey(.blank, 11, 32, 50, "gliderling", 1) }
    func testPair() { survey(.blank, 12, 32, 50, "gliderling", 2) }
    func testPair2() { survey(.blank, 13, 32, 50, "gliderling", 2) }
    func testEight() { survey(.blank, 14, 32, 50, "gliderling", 8) }
    func testShapes() { for shape in WorldPlan.Shape.allCases where ![.city,.blank].contains(shape) { survey(shape, 17, 24, 5) } }
    private func survey(_ shape: WorldPlan.Shape, _ seed: UInt64, _ side: Int, _ years: Int, _ extra: String = "", _ n: Int = 0) {
        var p = WorldPlan(); p.side = side; p.seed = seed; p.shape = shape
        if side == 128 { p.switches["peoples"] = true }
        let h = Hamlet(side: Float(side))
        var l = Land(origin: .zero, width: side, depth: side)
        if shape == .city { for y in 17...22 { for x in 17...22 { l.edit(y * side + x) { $0.isBuilt = true } } } }
        if shape == .blank { for i in l.tiles.indices { l.edit(i) { $0.biome = seed == 2 || seed >= 11 ? (i % side < side / 2 ? .portfield : .glasswood) : .meadow; if i % 11 == 0 { $0.growth = .tree; $0.stage = 200 } } } }
        let r = Realm(land: l, people: h, plan: p); r.begin()
        r.ages.isHeld = true
        for law in ["ruin.natural", "ruin.other", "life.giants"] { r.setLaw(law, false) }
        if shape == .blank && extra.isEmpty { r.part(LifeDomain.self).populate(r, 0.5) }
        for k in 0..<n { r.create(extra, at: [Float(3 + k % 8 * 3) + 0.5, Float(4 + k / 8 * 4) + 0.5]) }
        let initial = r.land.tiles
        var last = initial, changes: [String:Int] = [:], starts: [String:Int] = [:], touched = Set<Int>()
        _ = r.land.drain()
        if extra == "ventsolder" { r.part(LandDomain.self).found(extra, at: [16,16], r) }
        func sample(_ part: String) {
            for k in r.land.drain() {
                let i = Int(k), t = r.land[i], u = last[i]
                if t.rise != u.rise {
                    let by = u.cover == .gliderUp ? "lights" : u.growth == .coral ? "reef" : t.cover == .slag ? "slag" : part
                    changes[by,default:0] += Int(t.rise) - Int(u.rise)
                }
                if t.fire > 0 && u.fire == 0 { starts["\(part).\(t.fire)",default:0] += 1 }
                if t.char > 0 { touched.insert(i) }
                last[i] = t
            }
        }
        if side == 128 { r.measure = { name, _ in sample(name) } }
        for y in 0...years {
            while r.years < Double(y) { h.walk(1/30); r.step(1/30); sample(extra.isEmpty ? "other" : extra) }
            if [0,4,5,10,20,50].contains(y) {
                let tiles = r.land.tiles
                let soil = Soil.allCases.map { kind in tiles.filter { $0.soil == kind }.count }
                let changedSoil = tiles.indices.filter { tiles[$0].soil != initial[$0].soil }.count
                let changedCountry = tiles.indices.filter { tiles[$0].biome != initial[$0].biome }.count
                let tree = tiles.filter { $0.growth == .tree }.count
                let changedTrees = tiles.indices.filter { (tiles[$0].growth == .tree) != (initial[$0].growth == .tree) }.count
                let alive = r.souls.keys.filter { r.isAlive($0) && r.souls[$0]?.species == "gliderling" }.count
                let sum = tiles.reduce(0) { $0 + Int($1.rise) }
                print("SURVEY",shape,seed,extra,y,soil,"sum",sum,"changes",changes,"soil",changedSoil,"biome",changedCountry,"trees",tree,changedTrees,"char",tiles.filter { $0.char > 0 }.count,touched.count,"burnDeaths",r.counts["died.burn",default:0],"lights",alive)
            }
        }
        r.measure = nil
        if extra == "gliderling" { XCTAssertNil(changes["lights"]); XCTAssertFalse(r.land.tiles.contains { $0.rise > 0 }) }
        if extra == "worm" || extra == "antBlack" { XCTAssertEqual(r.land.tiles.reduce(0) { $0 + Int($1.rise) }, 0) }
        XCTAssertNil(changes["reef"])
        if side == 128 { print("SPARKS", starts.sorted { $0.value > $1.value }.prefix(40), r.tally.filter { $0.key.contains("fire") || $0.key.contains("light") || $0.key.contains("burn") }) }
    }
}
