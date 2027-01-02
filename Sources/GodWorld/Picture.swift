import Foundation
import os
import simd
import VoxelEngine
import WorldSim

/// Only the app knows the city's voxel recipes. No pictures are kept in a save.
public protocol PlaceArt: Sendable {
    func tree(_ biome: Biome, variant: Int) -> (boxes: [Box], scale: Float)
    func ferryLamp(_ foot: SIMD3<Float>, yaw: UInt8) -> Light
    func ferrySeat(_ index: Int, at foot: SIMD3<Float>, yaw: UInt8) -> (at: SIMD3<Float>, heading: UInt8)?
    func stroke(_ seconds: Double) -> Int
    func sapling(_ variant: Int) -> [Box]
    func shrub(_ variant: Int) -> [Box]
    func stem(_ height: Int, radius: Int, bark: UInt32) -> [Box]
    func walls(_ low: SIMD3<Int>, _ high: SIMD3<Int>, facade: UInt32) -> [Box]
    func prop(_ kind: String, variant: Int, lit: Bool, load: Int) -> [Box]
    func lightning(age: Double) -> Float
    func meteorScale(grand: Bool) -> Float
    func meteorTrail(id: UInt64, at: SIMD3<Float>, path: SIMD3<Float>, grand: Bool, fall: Double) -> Plume
    func hearth(at: SIMD3<Float>, id: UInt64, plumes: inout [Plume], lights: inout [Light])
    func blast(at: SIMD3<Float>, id: UInt64, age: Float, energy: Float) -> Plume?
}

/// Shows the land and all that stands on it. It listens to what changed and tells the scene no more than that.
/// The land's part keeps one, calls `draw` last in its step, and hands `glow` on with its own plumes.
public final class Picture {
    public init() {}
    /// Reissue definitions and puts with their original IDs. The underlying city
    /// survey remains the baseline after a window move.
    private var whole = false
    func redraw() { whole = true; defined.removeAll(keepingCapacity: true) }
    /// What a tile showed when it was last drawn.
    private struct Shown: Equatable { var cells = GroundCells(), plant: UInt32 = 0, loose: UInt32 = 0 }
    private struct Built { var look: Houses.Look, model: ModelID, id: InstanceID, at: SIMD3<Float>, yaw: UInt8, lit: Bool, snow: UInt8 }
    private var shown: [Shown] = [], plants: [InstanceID] = [], looses: [InstanceID] = [], isNew = false
    private var defined: Set<ModelID> = [], users: [ModelID: Int] = [:], built: [Ref: Built] = [:], hot: Set<Int> = []
    private var boatsAfloat: [Ref] = []
    private var feet: [ModelID: SIMD3<Float>] = [:], changedFeet = false
    private var coverShapes: [ModelID: (half: SIMD3<Float>, centre: Float)] = [:]
    /// A soft verge where the surveyed turf gives way to painted country. Never paint over city ink.
    private var verge: [Int: Float] = [:]
    private func findVerge(_ land: Land) {
        var edge = land.tiles.indices.filter { land[$0].isBuilt }, seen = land.tiles.map(\.isBuilt)
        for distance in 1...8 {
            var next = [Int]()
            for i in edge { land.around(i) { j in
                guard !seen[j] else { return }
                seen[j] = true; next.append(j)
                if distance >= 5 {
                    let speck = Float(Dice.hash(UInt64(j), 321) & 255) / 255
                    verge[j] = (Float(8 - distance) + speck) * 0.24
                }
            } }
            edge = next
        }
    }
    private var lastStructureCount = 0, lastDraw: UInt64 = 0
    private var shownGore = Gore.full
    public private(set) var plantCount = 0, patches = 0
    /// More would crowd the graphics card; trees and ores always find room.
    static let crowded = 11_000, full = 15_000

    /// The colour of the blood on a tile, if somebody keeps count of it.
    public func draw(_ r: Realm, blood: ((Int) -> UInt32)? = nil) {
        let n = r.land.tiles.count, reopening = shown.isEmpty && !r.reborn.isEmpty; var redo: [Int]
        if shownGore != r.gore {
            shownGore = r.gore
            for i in r.part(GoreDomain.self).stains.keys where r.land[i].blood > 0 { r.land.redraw(i) }
        }
        if shown.count != n { shown = Array(repeating: Shown(), count: n); plants = Array(repeating: 0, count: n); looses = plants; isNew = r.plan.shape != .city; _ = r.land.drain()
            if !isNew { findVerge(r.land) }
            redo = isNew ? Array(0..<n) : (0..<n).filter { r.land.tiles[$0].isTouched || r.land.tiles[$0].isMarked || r.land.tiles[$0].rise != 0 || r.land.tiles[$0].water > 0 || r.land.tiles[$0].growth != .none } }
        else if whole {
            let dirty = r.land.drain()
            redo = isNew ? Array(0..<n) : shown.indices.filter { shown[$0] != Shown() }
            if !isNew, !dirty.isEmpty { redo += dirty.map(Int.init).filter { shown[$0] == Shown() } }
        } else { redo = r.land.drain().map(Int.init) }
        if !redo.isEmpty { ground(r, redo, blood) }
        if whole || !redo.isEmpty && r.steps == lastDraw || r.steps % 4 == 0 || r.structures.count != lastStructureCount { stand(r) } else { sail(r) }
        if let world = r.people as? CrowdWorld, let art = r.placeArt {
            world.clearDeck()
            for ref in boatsAfloat {
                guard let boat = built[ref], boat.look.kind == "ferryBoat", let riders = r.part(TownsDomain.self).boats[ref]?.riders else { continue }
                var index = 0
                for id in riders where r.isAlive(id) {
                    guard let seat = art.ferrySeat(index, at: boat.at, yaw: boat.yaw) else { break }
                    world.aboard(id, at: seat.at, yaw: seat.heading)
                    index += 1
                }
            }
        }
        if changedFeet && !reopening { (r.people as? CrowdWorld)?.clearObstacles() }
        changedFeet = false
        r.part(GiftsDomain.self).loose.draw(r, whole: whole, terrainChanged: !redo.isEmpty) { i in
            let c = shown[i].cells
            return c.heights.x.isNaN ? 0 : max(c.water, c.heights.max())
        }
        lastDraw = r.steps; whole = false }

    // MARK: Ground
    private var list: [Int] = [], edges: [Int] = [], seen: [Bool] = []
    private func ground(_ r: Realm, _ first: [Int], _ blood: ((Int) -> UInt32)?) { let w = r.land.width, d = r.land.depth
        list.removeAll(keepingCapacity: true); edges.removeAll(keepingCapacity: true)
        let all = first.count == shown.count, gore = r.part(GoreDomain.self), leaves = r.part(LandDomain.self).leaves
        r.land.tiles.withUnsafeBufferPointer { tiles in
            func rise(_ x: Int, _ y: Int) -> Int? { guard x >= 0, y >= 0, x < w, y < d else { return nil }; let t = tiles[y * w + x]; return t.hasPool || t.soil == .summit || t.cover.isWall ? nil : Int(t.rise) }
            func links(_ i: Int, _ c: Cover) -> Int { let x = i % w, y = i / w; func same(_ x: Int, _ y: Int) -> Bool { guard x >= 0, y >= 0, x < w, y < d else { return false }; let o = tiles[y * w + x].cover; return c.isWall ? o.isWall : o == c }; return (same(x + 1, y) ? 1 : 0) | (same(x - 1, y) ? 2 : 0) | (same(x, y + 1) ? 4 : 0) | (same(x, y - 1) ? 8 : 0) }
            func paint(_ i: Int, propagate: Bool) { let t = tiles[i]; if !isNew, t.isBuilt, !t.isTouched, !t.isMarked, shown[i] == Shown() { return }
                let x = i % w, y = i / w; var s = Shown()
                // A city survey starts at zero. A first frame (especially after load) already includes generated hills and player edits.
                let original = !isNew && t.rise == 0 && !t.hasPool
                let bare = original && !t.isTouched && t.cover == .none, leaf = i < leaves.count ? Int(leaves[i]) : 0
                if bare { s.cells = GroundCells(loose: t) }
                else {
                    // Heat, wetness and stains are overlays, not newly dug soil.
                    s.cells = GroundCells(t, fresh: isNew && !t.isTouched && t.rise == 0, verge: isNew ? nil : verge[i], leaf: leaf) { rise(x + $0, y + $1) }
                    if original, t.cover != .solder, t.cover != .etchant { s.cells.heights = SIMD4(repeating: .nan) }
                }
                if t.blood > 0, t.snowDepth == 0, shownGore != .off {
                    let amount = shownGore == .some ? t.blood / 2 : t.blood
                    if amount > 0 {
                        s.cells.skin[.blood] = max(1, Int(amount) >> 4)
                        s.cells.skin.blood = Self.vein(blood?(i) ?? gore.colour(at: i))
                        s.cells.skin.drying = gore.stains[i]?.drying ?? 0
                    }
                }
                s.plant = Self.plantKey(t, i, leaf: leaf)
                if t.cover.isWall || Self.hasThing(t.cover, i) { s.loose = 1 << 31 | UInt32(t.cover.rawValue) << 8 | UInt32(t.cover.isWall || t.cover == .tracks ? links(i, t.cover) : 0) }
                if t.fire >= 40 || t.cover == .solder { hot.insert(i) } else { hot.remove(i) }
                guard whole || s != shown[i] else { return }
                if whole || s.cells != shown[i].cells { list.append(i) }
                let z = s.cells.heights.x.isNaN ? Float(t.rise) * 0.25 : s.cells.heights.sum() / 4, moved = !s.cells.sameHeight(as: shown[i].cells)
                if propagate, moved || s.cells.water != shown[i].cells.water || s.loose != shown[i].loose { edges.append(i) }
                if s.plant != shown[i].plant || (moved || whole) && s.plant != 0 { plant(r, i, s.plant, z) }
                if s.loose != shown[i].loose || (moved || whole) && s.loose != 0 { loose(r, i, s.loose, z) }
                shown[i] = s }
            for i in first { paint(i, propagate: !all) }
            guard !edges.isEmpty else { return }
            // Only the original changes propagate; repainting a neighbour cannot move its own soil.
            if seen.count != tiles.count { seen = .init(repeating: false, count: tiles.count) }
            for i in first { seen[i] = true }
            let original = edges.count
            for n in 0..<original { let i = edges[n], x = i % w, y = i / w
                for yy in max(0, y - 1)...min(d - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) {
                    let k = yy * w + xx
                    if !seen[k], isNew || tiles[k].isTouched || tiles[k].isMarked {
                        seen[k] = true; edges.append(k); paint(k, propagate: false)
                    }
                } }
            }
            for i in first { seen[i] = false }
            for i in edges[original...] { seen[i] = false }
        }
        list.sort()
        tell(r, list, w) }
    private struct Run { var x, y, n, rows: Int }
    private var runs: [Run] = [], lastRun: [Int] = []
    /// Neighbours in a row, and equal rows under one another, go as one patch.
    private func tell(_ r: Realm, _ list: [Int], _ w: Int) {
        guard !list.isEmpty else { return }
        runs.removeAll(keepingCapacity: true)
        if lastRun.count != w { lastRun = .init(repeating: -1, count: w) }
        var k = 0
        while k < list.count { let i = list[k]; var n = 1; while k + n < list.count, list[k + n] == i + n, (i + n) % w != 0 { n += 1 }; let x = i % w, y = i / w
            let j = lastRun[x]
            if j >= 0, runs[j].y + runs[j].rows == y, runs[j].n == n, runs[j].rows < 64 { runs[j].rows += 1 }
            else { lastRun[x] = runs.count; runs.append(Run(x: x, y: y, n: n, rows: 1)) }
            k += n
        }
        for u in runs { let cw = u.n * 2, count = cw * u.rows * 2; var h = [Float](repeating: 0, count: count), p = [UInt32](repeating: 0, count: count), v = [Float](repeating: 0, count: count), s = [GroundSkin](repeating: GroundSkin(), count: count)
            lastRun[u.x] = -1
            for y in 0..<u.rows { for x in 0..<u.n { let c = shown[(u.y + y) * w + u.x + x].cells; for q in 0..<4 { let at = (y * 2 + q / 2) * cw + x * 2 + q % 2; h[at] = c.heights[q]; p[at] = c.paint; v[at] = c.water; s[at] = c.skin } } }
            patches += 1; r.news.scene.append(.patch(low: SIMD2(Int32(u.x * 2), Int32(u.y * 2)), size: SIMD2(Int32(cw), Int32(u.rows * 2)), heights: h, paint: p, water: v, skin: s)) } }
    private static func hasThing(_ c: Cover, _ i: Int) -> Bool { switch c { case .none, .solder, .slag, .etchant, .etched, .bitrot, .saltsand, .road, .field: false; case .vines, .tangle: Dice.hash(UInt64(i), 5) % 2 == 0; case .slumber: Dice.hash(UInt64(i), 5) % 3 == 0; default: true } }
    /// The nearest of the eight bloods the ground can show.
    static func vein(_ c: UInt32) -> Int { let of: [UInt32] = [0x8E1419, 0x3E8A2A, 0x1C1826, 0x2456B8, 0xD9A032, 0xE6E4DE, 0xE0609A, 0x7A36B0]; func far(_ a: UInt32) -> Int { [UInt32(0), 8, 16].reduce(0) { let q = Int(a >> $1 & 255) - Int(c >> $1 & 255); return $0 + q * q } }; return of.indices.min { far(of[$0]) < far(of[$1]) }! }

    // MARK: Plants and small things
    /// Zero means the ground texture alone shows the growth. A ghost uses the same thinning as the scene.
    static func plantKey(_ t: Tile, _ i: Int, leaf: Int = 0) -> UInt32 {
        let g = t.growth
        guard g != .none, !t.isBuilt else { return 0 }
        let h = Dice.hash(UInt64(i), 77)
        if g == .grass && (h >> 8) % 7 != 0 || g == .flower && (h >> 8) % 5 > 1 { return 0 }
        let strain = t.strain == .none ? t.biome : t.strain
        let of: Biome = g == .stone ? t.biome : g.isRocky || g == .wheat || g == .bones || g == .coral ? .none : strain
        let stage: UInt32 = g.isRocky || g == .bones ? 2 : t.stage < 70 ? 0 : t.stage < 150 ? 1 : 2
        var key = 1 << 31 | UInt32(g.rawValue) << 24 | UInt32(of.rawValue) << 16 | UInt32(h % 3) << 8 | stage
        if g.isPlant { key |= UInt32(Plants.Condition(t).rawValue) << 2 }
        if g == .tree { key |= UInt32(t.frost >> 4) << 4 }
        if leaf > 0, strain.turns, g == .tree || g == .bush || g == .fruit || g == .grass, Plants.Condition(t) == .healthy { key |= UInt32(leaf) << 10 }
        return key
    }
    struct Plant: Sendable {
        let growth: Growth, biome: Biome, variant: Int, stage: Int, condition: Plants.Condition, leaf: Int, yaw: UInt8
        init(_ key: UInt32, _ i: Int) {
            growth = Growth(rawValue: UInt8(key >> 24 & 127)) ?? .none
            biome = Biome(rawValue: UInt8(key >> 16 & 255)) ?? .none
            variant = Int(key >> 8 & 3); stage = Int(key & 3); leaf = Int(key >> 10 & 3)
            condition = Plants.Condition(rawValue: UInt8(key >> 2 & 3)) ?? .healthy
            yaw = Picture.plantYaw(growth, i)
        }
        func model(art: (any PlaceArt)?) -> Kit { Plants.model(growth, biome, variant, stage, condition, leaf: leaf, art: art) }
        /// A tree's own canopy scale, the same in the preview and in the ground. Worked out once for each shape.
        func scale(art: (any PlaceArt)?) -> Float {
            guard growth == .tree, art != nil else { return 1 }
            let key = UInt32(biome.rawValue) << 16 | UInt32(variant) << 8 | UInt32(stage == 0 ? 4 : 0) | UInt32(condition.rawValue)
            if let known = Self.scales.withLock({ $0[key] }) { return known }
            let made = model(art: art).scale; Self.scales.withLock { $0[key] = made }; return made
        }
        private static let scales = OSAllocatedUnfairLock<[UInt32: Float]>(initialState: [:])
    }
    static func plantOffset(_ g: Growth, _ i: Int) -> SIMD2<Float> {
        let h = Dice.hash(UInt64(i), 91), loose: Float = g == .wheat ? 0 : g == .tree ? 0.12 : 0.18
        return SIMD2(Float(h & 255) / 255 - 0.5, Float(h >> 8 & 255) / 255 - 0.5) * 2 * loose
    }
    /// Instance yaw counts sixteenths of a circle, unlike a crowd pose's byte angle.
    static func plantYaw(_ g: Growth, _ i: Int) -> UInt8 {
        g == .wheat ? 0 : UInt8(Dice.hash(UInt64(i), 91) >> 16 & 3) * 4
    }
    static func plantScale(_ g: Growth, _ stage: Int) -> Float {
        g == .wheat || g.isRocky || g == .bones ? 1 : stage == 0 ? 0.5 : stage == 1 ? 0.75 : 1
    }
    /// A trunk, not the crown. In the model's own texels, centred on its pivot.
    static func trunk(_ g: Growth, _ b: Biome, _ v: Int) -> SIMD3<Float>? {
        if g.isRocky { return [Float(12 + v), Float(12 + v), g == .stone ? 14 : 21] }
        let t = Float(v * 5)
        switch g {
        case .tree:
            switch Plants.crown(b).0 {
            case .toadstool: return [6, 6, 26 + t]
            case .cactus: return [7, 7, 39 + t]
            case .rack: return [9, 8, 38 + 2 * t]
            case .crystal: return [12, 12, 50 + t]
            case .tall: return [4, 4, 34 + t]
            case .cable: return [4, 4, 36 + t]
            case .willow: return [4, 4, 28 + t]
            case .ember: return [4, 4, 18 + t]
            case .palm: return [3, 3, 36 + Float(v * 4)]
            case .crooked, .coral: return [5, 5, 32 + t]
            case .cone: return [3, 3, 12]
            case .blossom: return [3, 3, 16 + t]
            case .puff, .lucky: return [3, 3, 22 + t]
            case .clove, .gear, .port: return [3, 3, 24 + t]
            case .moon: return [3, 3, 26 + t]
            case .scrap, .bright: return [3, 3, 30 + t]
            case .lantern: return [3, 3, 32 + t]
            case .sweet: return [3, 3, v == 0 ? 30 : 36]
            case .round, .copper: return [3, 3, 20 + t]
            case .reed: return nil
            }
        case .bones: return v == 1 ? [14, 9, 12] : nil
        case .coral: return [9, 9, 19]
        case .bush, .fruit: return [9, 9, 14]
        default: return nil
        }
    }
    static func furniture(_ c: Cover, _ links: Int) -> SIMD3<Float>? {
        if c.isWall { return links == 0 ? [12, 12, 35] : [links & 3 == 0 ? 9 : 18, links & 12 == 0 ? 9 : 18, 35] }
        switch c {
        case .bath: return [13, 13, 13]
        case .rockets: return [14, 9, 25]
        case .parcel: return [9, 8, 16]
        case .clock: return [10, 9, 24]
        case .squeaker: return [8, 8, 18]
        default: return nil
        }
    }
    private func need(_ r: Realm, _ id: ModelID, _ make: () -> Kit) { if defined.insert(id).inserted { r.news.scene.append(.define(id, make().boxes)) } }
    /// Submit the same prism to voxel physics and the pathfinder. It shares its
    /// instance ID (including edits and removals) with the full visible model.
    private func put(_ r: Realm, _ id: InstanceID, _ x: inout Instance, _ size: SIMD3<Float>?) {
        if let d = size {
            let model = x.model + ".foot"
            if defined.insert(model).inserted {
                let box = Box(low: [-d.x, -d.y, 0], high: d, color: 0, material: .stone)
                r.news.scene.append(.define(model, [box]))
            }
            x.collision = model; x.solid = true; changedFeet = true
        }
        (r.people as? CrowdWorld)?.obstacle(id, at: x.position, size: size.map { Self.orient($0, x.yaw) * x.scale })
        r.news.scene.append(.put(id, x))
    }
    static func orient(_ d: SIMD3<Float>, _ yaw: UInt8) -> SIMD3<Float> {
        // Only quarter-turned objects have axis-aligned feet. Boats have none.
        yaw & 4 == 0 ? d : SIMD3(d.y, d.x, d.z)
    }
    /// Only what a shot can meet above the walkable world. Derive each
    /// shape once, from the very boxes the renderer gets.
    private func shotShape(_ model: ModelID, _ kit: Kit, tree: Bool) {
        var d = SIMD3<Float>.zero, base = Float.infinity
        for b in kit.boxes where tree ? b.material == .foliage : b.low.z <= 0 {
            d = simd_max(d, simd_max(b.high, -b.low)); base = min(base, b.low.z)
        }
        guard base < d.z else { return }
        let centre = (base + d.z) / 2; d.z -= centre
        coverShapes[model] = (d / 36, centre / 36)
    }
    private func shotCover(_ r: Realm, _ id: InstanceID, _ model: ModelID, _ at: SIMD3<Float>, _ yaw: UInt8, scale: Float = 1, tree: Int? = nil, duration: Float = 0) {
        guard let w = r.people as? CrowdWorld else { return }
        guard let d = coverShapes[model] else { w.shotCover(id); return }
        w.shotCover(id, centre: at + SIMD3(0, 0, d.centre * scale), half: d.half * scale, yaw: yaw, tree: tree, duration: duration)
    }
    private func remove(_ r: Realm, _ id: InstanceID) {
        (r.people as? CrowdWorld)?.shotCover(id); r.hulls[id] = nil
        (r.people as? CrowdWorld)?.obstacle(id); r.news.scene.append(.remove(id))
    }
    private static let turned = ["", ".autumn", ".winter"]
    private func plant(_ r: Realm, _ i: Int, _ key: UInt32, _ z: Float) {
        let plant = Plant(key, i), g = plant.growth
        if shown[i].plant >> 24 & 127 == UInt32(Growth.bones.rawValue) { r.part(GiftsDomain.self).loose.bones[i] = nil }
        let room = g == .tree || g.isRocky ? Self.full : Self.crowded
        guard key != 0, g != .none, plants[i] != 0 || plantCount < room else { if plants[i] != 0 { remove(r, plants[i]); plants[i] = 0; plantCount -= 1 }; return }
        let condition = plant.condition, b = plant.biome, v = plant.variant, stage = plant.stage
        let id = "god.plant.\(g).\(b).\(v)\(g == .wheat || (g == .tree && stage == 0 && Plants.native(b)) ? ".\(stage)" : "")" + (condition == .healthy ? "" : ".\(condition)") + Self.turned[plant.leaf]
        need(r, id) { let kit = plant.model(art: r.placeArt); if g == .tree { shotShape(id, kit, tree: true) }; return kit }
        let off = Self.plantOffset(g, i), ratio = plant.scale(art: r.placeArt), scale = Self.plantScale(g, stage) * ratio
        var x = Instance(model: id, position: SIMD3(r.land.middle(i) + off, z), yaw: plant.yaw, scale: scale); x.solid = false
        x.snow = UInt8(key >> 4 & 15)
        if g == .bones {
            let boxes = LooseShape.bones[(v % 2) * 4 + Int(x.yaw / 4)]
            let lo = boxes.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1.low) }
            let hi = boxes.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1.high) }
            let p = x.position, unit = x.scale / 36
            r.part(GiftsDomain.self).loose.bones[i] = LooseShape(low: p + lo * unit, high: p + hi * unit, at: p, scale: x.scale, boxes: boxes)
        }
        // The root is the same one the spawn brush tested, regardless of canopy size.
        if plants[i] == 0 { plants[i] = r.instance(); plantCount += 1 }; put(r, plants[i], &x, Self.trunk(g, b, v).map { $0 / ratio })
        shotCover(r, plants[i], id, x.position, x.yaw, scale: scale, tree: i) }
    private func loose(_ r: Realm, _ i: Int, _ key: UInt32, _ z: Float) { guard key != 0, let c = Cover(rawValue: UInt8(key >> 8 & 255)) else { if looses[i] != 0 { remove(r, looses[i]); looses[i] = 0 }; return }
        let l = Int(key & 255), id = "god.loose.\(c).\(l)"; need(r, id) { Plants.loose(c, l) ?? Kit() }
        var x = Instance(model: id, position: SIMD3(r.land.middle(i), z)); x.solid = c.isWall; if c == .vines || c == .tangle || c == .slumber { x.yaw = UInt8(Dice.hash(UInt64(i), 92) & 3) * 4 }
        if looses[i] == 0 { looses[i] = r.instance() }; put(r, looses[i], &x, Self.furniture(c, l)) }

    // MARK: Structures
    private static let boats: Set<String> = ["fishingBoat", "tradeBoat", "ferryBoat"]
    /// How a structure looks now. Every number is coarse, so that few models serve many.
    static func look(_ x: Structure) -> Houses.Look { var l = Houses.Look(kind: x.kind, tier: max(0, min(5, x.tier)), people: UInt8(clamping: Int(x.numbers["people"] ?? 0))); let size = x.high - x.low; l.w = max(1, Int(size.x.rounded())); l.d = max(1, Int(size.y.rounded()))
        l.stage = x.health <= 0 ? -1 : x.done >= 0.999 ? 8 : max(0, min(3, Int(x.done * 4))) * 2; l.wear = x.health < 0.35 ? 3 : x.health < 0.65 ? 1 : 0
        switch x.kind { case "house": l.seed = Int(x.id % 2); case "statue": l.seed = Int(x.numbers["design"] ?? Double(x.id % 12)); case "dock": l.extra = Int(x.numbers["sea"] ?? 0); case "anthill": l.extra = Int((x.numbers["built"] ?? 1) * 8); case "fishingBoat", "tradeBoat", "ferryBoat": l.extra = Int(((x.numbers["load"] ?? 0) * 3).rounded()); default: break }
        return l }
    private static func yaw(_ x: Structure) -> UInt8 {
        let n = Int(x.numbers["yaw"] ?? 0)
        return UInt8(boats.contains(x.kind) ? n & 15 : (n & 3) * 4)
    }
    /// The highest ground under it. A boat floats, a pier lies just over the water.
    static func foot(_ land: Land, _ x: Structure, level: Int? = nil) -> Float {
        // Towns level and drain the whole lot before the painter sees it.
        if boats.contains(x.kind) || x.kind == "dock" {
            guard level == nil, let i = land.index(x.middle), land[i].hasPool else { return -0.02 }
            return Float(land[i].rise) * 0.25 + Float(land[i].water) / 255 * 0.75
        }
        if let level { return Float(level) * 0.25 }
        let a = x.low + 0.25, b = x.high - 0.25
        var at = a, z: Float = -9
        while at.y <= b.y + 0.01 {
            at.x = a.x
            while at.x <= b.x + 0.01 {
                if let i = land.index(at) { z = max(z, Float(land[i].rise) * 0.25) }
                at.x += 1
            }
            at.y += 1
        }
        return z < -8 ? 0 : z
    }
    private func stand(_ r: Realm) {
        lastStructureCount = r.structures.count
        boatsAfloat.removeAll(keepingCapacity: true)
        let gone = built.keys.filter { r.structures[$0]?.picture != 0 }
        for ref in gone.sorted() { let b = built.removeValue(forKey: ref)!; remove(r, b.id); release(r, b.model) }
        for ref in r.structures.keys.sorted() { let x = r.structures[ref]!; guard x.picture == 0 else { continue }; var l = Self.look(x); let yaw = Self.yaw(x), at = SIMD3(x.middle, Self.foot(r.land, x)), lit = x.isAwake && x.done >= 0.999 && x.health > 0 && (!Self.boats.contains(x.kind) || r.isNight), old = built[ref]
            let snow = Self.boats.contains(x.kind) ? 0 : r.land.index(x.middle).map { r.land[$0].frost >> 4 } ?? 0
            if Self.boats.contains(x.kind) {
                boatsAfloat.append(ref)
                if let vessel = r.part(TownsDomain.self).boats[ref] {
                    if x.kind == "fishingBoat", vessel.path.count > 1, let art = r.placeArt { l.seed = 1 + art.stroke(r.seconds) }
                    if x.kind == "ferryBoat" { l.extra = 0 }
                }
            }
            if !whole, let o = old, o.look == l, o.lit == lit, o.snow == snow { if o.at != at || o.yaw != yaw { move(r, ref, at, yaw) }; continue }
            let changesLight = l.kind == "house" && l.tier == 0 || ["fire", "lamp", "market", "stall", "tradeBoat", "infirmary", "ferryBoat"].contains(l.kind)
            let id = "god.house.\(l.kind).\(l.tier).\(l.people).\(l.w)x\(l.d).\(l.stage).\(l.wear).\(l.seed).\(l.extra)" + (changesLight && lit ? ".lit" : "")
            if whole || old?.model != id {
                need(r, id) {
                    let kit = Houses.model(l, art: r.placeArt, lit: lit)
                    if Self.boats.contains(x.kind) { shotShape(id, kit, tree: false) }
                    if !Self.boats.contains(x.kind), x.kind != "dock" {
                        var d = SIMD3<Float>.zero
                        for box in kit.boxes {
                            d.z = max(d.z, box.high.z)
                            if box.low.z < 8 && box.high.z > 2 {
                                d.x = max(d.x, -box.low.x, box.high.x); d.y = max(d.y, -box.low.y, box.high.y)
                            }
                        }
                        if d.x > 0, d.y > 0 { feet[id] = d }
                    }
                    return kit
                }
            }
            if old?.model != id { users[id, default: 0] += 1 }
            var i = Instance(model: id, position: at, yaw: yaw); i.solid = !Self.boats.contains(x.kind); i.lit = lit ? [2] : [0]; i.snow = snow; let b = Built(look: l, model: id, id: old?.id ?? r.instance(), at: at, yaw: yaw, lit: lit, snow: snow); built[ref] = b; put(r, b.id, &i, feet[id]); if Self.boats.contains(x.kind) { r.hulls[b.id] = ref; shotCover(r, b.id, id, at, yaw) }; if let o = old, o.model != id { release(r, o.model, keep: x.kind == "fishingBoat") } } }
    private func sail(_ r: Realm) { for ref in boatsAfloat { guard let x = r.structures[ref] else { continue }; let at = SIMD3(x.middle, Self.foot(r.land, x)), yaw = Self.yaw(x); if at != built[ref]!.at || yaw != built[ref]!.yaw { move(r, ref, at, yaw) } } }
    private func move(_ r: Realm, _ ref: Ref, _ at: SIMD3<Float>, _ yaw: UInt8) {
        built[ref]!.at = at; built[ref]!.yaw = yaw; let b = built[ref]!
        let duration: Float = Self.boats.contains(b.look.kind) ? 0.15 : 0.4
        if Self.boats.contains(b.look.kind) { shotCover(r, b.id, b.model, at, yaw, duration: duration) }
        if let d = feet[b.model] { (r.people as? CrowdWorld)?.obstacle(b.id, at: at, size: Self.orient(d, yaw)); changedFeet = true }
        r.news.scene.append(.move(b.id, to: at, yaw: yaw, duration: duration))
    }
    /// A house that burnt down or was built higher leaves a model nobody needs.
    private func release(_ r: Realm, _ id: ModelID, keep: Bool = false) { users[id, default: 1] -= 1; if users[id]! <= 0 {
        users[id] = nil; if keep { return }; defined.remove(id); r.news.scene.append(.define(id, []))
        coverShapes[id] = nil
        if feet.removeValue(forKey: id) != nil { defined.remove(id + ".foot"); r.news.scene.append(.define(id + ".foot", [])) }
    } }

    // MARK: Light
    private static let lamps: [String: (UInt32, Float, Float)] = ["fire": (0xFFA040, 4.5, 1), "lamp": (0xFFD890, 4, 1.4), "hummingLamp": (0xFFE070, 6, 1.2), "mutteringLamp": (0xB060FF, 5, 1), "kiln": (0xFF9038, 5, 0.8), "freezer": (0xA0E0FF, 5, 1.8), "gourd": (0xFFB040, 7, 1), "foundry": (0xFF8030, 7, 1), "fountain": (0xFF7020, 9, 1.4), "ventsolder": (0xFF7020, 4, 0.6), "portal": (0xC070FF, 5, 0.8), "crystal": (0xB0A0FF, 4, 0.6), "temple": (0xFFE8A8, 7, 1.5), "tower": (0xFFD080, 5, 2), "wonder": (0xFFF0B0, 8, 2), "tangle": (0xFFA050, 6, 1), "screen": (0x80FFD0, 4, 1), "cabinet": (0x80F0D0, 4, 0.8), "smithy": (0xFF9038, 4, 0.5), "sundial": (0xFFF0A0, 6, 1.6), "shrine": (0xFFE68A, 3, 0.6), "cauldron": (0x9AFF60, 3, 0.8), "monolith": (0x9A6AFF, 4, 1), "backup": (0x9AE0FF, 3, 0.6)]
    /// Burning houses, chimney smoke, and light from fire, solder and every lamp.
    public func glow(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { var plumes: [Plume] = [], lights: [Light] = [], spots: [Int: (SIMD2<Float>, Float, Float, Float)] = [:]; let w = r.land.width
        let night = LandDomain.firelight(r)
        for i in hot.sorted() where (night > 0 && r.land[i].fire >= 40) || r.land[i].cover == .solder { let t = r.land[i], f = t.cover == .solder ? 0.6 : Float(t.fire) / 255, k = i / w / 4 * 4096 + i % w / 4, s = spots[k] ?? (.zero, 0, 0, 0); spots[k] = (s.0 + r.land.middle(i) * f, s.1 + f, max(s.2, Float(t.rise) * 0.25), s.3 + (t.cover == .solder ? f : 0)) }
        for (_, s) in spots.sorted(by: { ($1.value.1, $0.key) < ($0.value.1, $1.key) }).prefix(48) {
            let m = s.0 / s.1, solder = s.3 / s.1, bright = solder + (1 - solder) * night
            lights.append(Light(position: SIMD3(m, s.2 + 0.65), color: solder > 0.5 ? 0xFF7A28 : 0xFFA048,
                                radius: min(3.2, 1.45 + s.1 * 0.24), intensity: bright * min(0.62, 0.28 + s.1 * 0.06))) }
        var smoking = 0; for ref in built.keys.sorted() { guard let x = r.structures[ref], let b = built[ref] else { continue }
            if x.fire > 0.05, x.health > 0 { let wide = (x.high.x - x.low.x) * 0.36; plumes.append(Plume(id: 0x60D0_0000 &+ UInt64(ref) * 4, kind: .fire, base: b.at + SIMD3(0, 0, 0.85), reach: SIMD3(0, 0, 1.5 + wide + x.fire), radius: SIMD2(wide, wide * 0.4), strength: min(1, 0.4 + x.fire), rate: 1, style: .flow)); plumes.append(Plume(id: 0x60D0_0001 &+ UInt64(ref) * 4, kind: .smoke, base: b.at + SIMD3(0, 0, 1.95 + x.fire * 0.6), reach: SIMD3(0.8, 0.2, 4.2), radius: SIMD2(wide * 0.6, 1), strength: 0.8, rate: 0.4, style: .flow)); if night > 0 { lights.append(Light(position: b.at + SIMD3(0.6, 0.6, 1.2), color: 0xFF9040, radius: 3, intensity: night * min(0.8, 0.3 + x.fire))) } }
            guard b.lit else { continue }
            if x.kind == "ferryBoat" || x.kind == "tradeBoat", let art = r.placeArt { lights.append(art.ferryLamp(b.at, yaw: b.yaw)); continue }
            if x.kind == "fire", let art = r.placeArt { art.hearth(at: b.at, id: 0x60D0_0002 &+ UInt64(ref) * 4, plumes: &plumes, lights: &lights); continue }
            if let l = Self.lamps[x.kind], lights.count < 160 { lights.append(Light(position: b.at + SIMD3(0.5, 0.5, l.2), color: l.0, radius: l.1, intensity: 0.7)) }
            let vent: (Plume.Kind, UInt32)? = switch x.kind { case "geyser": (.steam, 0); case "acidGeyser": (.steam, 0xC8F070); case "fountain", "foundry", "kiln", "smithy": (.smoke, 0); case "house" where x.tier == 2 || x.tier == 3: (.smoke, 0); case "bakery": (.smoke, 0); default: nil }
            if let v = vent, smoking < 40 { smoking += 1; let tall: Float = x.kind == "fountain" ? 1.4 : x.kind == "foundry" ? 2.4 : x.kind.hasSuffix("eyser") ? 0.5 : 1.6; plumes.append(Plume(id: 0x60D0_0002 &+ UInt64(ref) * 4, kind: v.0, base: b.at + SIMD3(tall == 1.6 ? -0.35 : 0, tall == 1.6 ? -0.35 : 0, tall), reach: SIMD3(0.35, 0.1, tall == 1.6 ? 1.65 : 2), radius: tall == 1.6 ? SIMD2(0.095, 0.42) : SIMD2(0.22, 0.7), strength: tall == 1.6 ? 0.68 : 0.8, rate: 0.35, color: v.1, style: .flow)) } }
        return (plumes, lights) }
}
private extension Growth { var isRocky: Bool { switch self { case .stone, .copper, .silicon, .gold, .cobalt, .moonstone: true; default: false } } }
private extension Tile { /// Something shows on it although nobody may have said so.
    var isMarked: Bool { fire >= 8 || frost >= 8 || char >= 8 || blood > 0 || taint >= 8 || magic >= 8 || cover != .none } }
