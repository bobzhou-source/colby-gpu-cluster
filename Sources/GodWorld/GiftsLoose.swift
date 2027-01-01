import simd
import VoxelEngine
import WorldSim

/// A cheap snapshot of a placed model. Boxes are shared by every copy of the same shape.
struct LooseShape: Sendable {
    var low, high, at: SIMD3<Float>
    let scale: Float, boxes: [Box]
    func hit(_ origin: SIMD3<Float>, _ inverse: SIMD3<Float>, above: Float) -> Float? {
        let near = ((high - origin) * inverse).min()
        guard near > above, ((low - origin) * inverse).max() <= near else { return nil }
        let local = (origin - at) * (36 / scale), ray = inverse * (scale / 36)
        var best = above
        for b in boxes {
            let front = ((b.high - local) * ray).min()
            if front > best && ((b.low - local) * ray).max() <= front { best = front }
        }
        return best > above ? best : nil
    }
    static let bones: [[Box]] = (0..<8).map { k in
        var boxes = Plants.bones(k / 4).boxes
        for _ in 0..<(k % 4) {
            for i in boxes.indices {
                let b = boxes[i]
                boxes[i].low = [-b.high.y, b.low.x, b.low.z]
                boxes[i].high = [-b.low.y, b.high.x, b.high.z]
            }
        }
        return boxes
    }
    static func boneKey(_ tile: Int) -> Int {
        Int(Dice.hash(UInt64(tile), 77) % 3 % 2) * 4 + Int(Dice.hash(UInt64(tile), 91) >> 16 & 3)
    }
}

/// Bits of kit in the grass. The holder, not the once-a-second search index, is authoritative.
final class LooseGear {
    private typealias Folk = FiguresPeoples
    private struct Look: Hashable { let kind, material: String, light: UInt8 }
    /// `sunk`: how far the weather has taken it, in quarters. It settles into the ground before it is gone.
    private struct Drop: Equatable { let id: Ref, tile: Int, look: Look, sunk: UInt8; var depth: Float { Float(sunk) * 0.02 } }
    private struct Model { let name: ModelID, size: SIMD3<Float>, boxes: [Box] }
    private struct Placed { let id: InstanceID, tile: Int, depth: Float; var instance: Instance }
    private var models: [Look: Model] = [:], placed: [Ref: Placed] = [:]
    private var drops: [Drop] = [], previous: [Drop] = [], visible: [Ref] = []
    private(set) var bounds: [Ref: LooseShape] = [:]
    var bones: [Int: LooseShape] = [:]

    private static func light(_ item: Item) -> UInt8 {
        switch item.rarity { case .legendary: 88; case .rare, .epic: 42; case .common: 0 }
    }

    /// The standing pose without the wearer. Turn the broad face of a blade up, keeping the grip and edge intact.
    static func boxes(_ item: Item) -> [Box] {
        let metal = Folk.metal, ink = Folk.dark, gold = Folk.gold, folk = Figures.townFit
        var s = Folk.Clay()
        switch item.slot {
        case .weapon:
            let w = Figures.weapons[item.kind] ?? .sword, rig = Folk.Rig(folk, .init(weapon: w), .stand, 0)
            Folk.hold(&s, w, [0, 0, 10], [0, 0, 10], rig, quiver: false)
            if w != .horn {
                for i in s.boxes.indices {
                    let b = s.boxes[i]
                    s.boxes[i].low = [b.low.z, b.low.x, b.low.y]
                    s.boxes[i].high = [b.high.z, b.high.x, b.high.y]
                }
            }
        case .helmet: Folk.helmet(&s, folk.cap)
        case .armour:
            s.mid(0, 0, 8, 6, 3, metal); s.pair(5, 3, 0, 4, 2, 4, metal)
            s.mid(6, 3, 2, 4, 1, ink); s.mid(0, 3, 2, 6, 1, Folk.leather); s.mid(0, 4, 2, 2, 1, gold)
        case .boots:
            for y in [-4, 1] as [Float] {
                s.put(0, y, 0, 6, 3, 1, ink); s.put(0, y, 1, 5, 3, 2, Folk.leather)
                s.put(0, y, 3, 3, 3, 2, metal); s.put(1, y + 1, 5, 1, 1, 1, ink)
            }
        case .ring:
            s.pair(1, 2, 0, 5, 2, 2, metal); s.mid(0, 0, 2, 4, 2, metal); s.mid(5, 0, 2, 4, 2, metal)
            s.mid(5, 2, 2, 2, 2, 0xE94269, .glass)
        case .amulet where item.kind == "mirror":
            s.mid(0, 0, 5, 2, 2, metal); s.mid(4, 0, 6, 6, 2, metal)
            s.mid(5, 2, 4, 4, 1, 0xA8DDF4, .glass); s.put(6, -2, 3, 2, 1, 1, Folk.white)
        case .amulet where item.kind == "soulcase":
            s.mid(0, 0, 8, 6, 4, ink); s.pair(0, 2, 4, 8, 1, 1, metal); s.mid(0, 4, 1, 4, 1, metal); s.mid(7, 4, 1, 4, 1, metal)
            s.mid(2, 4, 4, 2, 1, 0xB568E8, .glass); s.mid(3, 5, 2, 2, 1, Folk.cream)
        case .amulet:
            s.pair(1, 2, 0, 5, 1, 1, gold); s.mid(0, 0, 1, 4, 1, gold); s.mid(5, 0, 4, 6, 2, metal)
            s.mid(4, 0, 6, 4, 2, metal); s.mid(5, 2, 4, 2, 1, 0x21AC99, .glass); s.mid(6, 3, 2, 2, 1, 0x7CE9BF, .glass)
        }
        let dye = Figures.forged[item.material] ?? Figures.steel, glow = light(item)
        var lo = s.boxes[0].low, hi = s.boxes[0].high
        for b in s.boxes { lo = simd_min(lo, b.low); hi = simd_max(hi, b.high) }
        let origin = SIMD3((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, lo.z)
        for i in s.boxes.indices {
            var b = s.boxes[i]; b.low -= origin; b.high -= origin
            if b.color == metal { b.color = dye } else if b.color == Folk.coat { b.color = 0xCC4255 }
            b.emission = b.material == .metal || b.material == .glass ? glow : 0
            s.boxes[i] = b
        }
        return s.boxes
    }

    private func model(_ d: Drop, _ r: Realm) -> Model {
        if let m = models[d.look] { return m }
        let boxes = Self.boxes(r.items[d.id]!), name = "god.gear.\(d.look.kind).\(d.look.material).\(d.look.light)"
        let size = boxes.reduce(SIMD3<Float>.zero) { simd_max($0, $1.high) } * SIMD3(2, 2, 1)
        let m = Model(name: name, size: size, boxes: boxes); models[d.look] = m
        r.news.scene.append(.define(name, boxes)); return m
    }

    func draw(_ r: Realm, whole: Bool, terrainChanged: Bool, height: (Int) -> Float) {
        if whole { models.removeAll(keepingCapacity: true) }
        // Wear, repairs and changes of owner often leave every ground model untouched.
        var changed = whole
        if whole || r.itemsChanged {
            drops.removeAll(keepingCapacity: true)
            let packs = r.part(GiftsDomain.self).packs
            for (id, item) in r.items {
                guard case let .ground(t) = item.holder, packs[id] == nil else { continue }
                drops.append(Drop(id: id, tile: t, look: Look(kind: item.kind, material: item.material, light: Self.light(item)), sunk: item.isLasting ? 0 : UInt8((1 - item.wear) * 3.99)))
            }
            r.itemsChanged = false
            // Compare in table order before sorting. A rehash just costs one extra layout.
            changed = whole || drops != previous
            if changed { swap(&drops, &previous) }
        }
        if !changed {
            if terrainChanged {
                for k in visible {
                    var p = placed[k]!, x = p.instance; let z = height(p.tile) - p.depth, dz = z - x.position.z
                    if dz == 0 { continue }
                    x.position.z = z; p.instance = x; placed[k] = p
                    bounds[k]!.low.z += dz; bounds[k]!.high.z += dz; bounds[k]!.at.z = z; r.news.scene.append(.put(p.id, x))
                }
            }
            return
        }
        drops = previous.sorted { ($0.tile, $1.look.light, $0.id) < ($1.tile, $0.look.light, $1.id) }
        bounds.removeAll(keepingCapacity: true); visible.removeAll(keepingCapacity: true)
        var first = 0
        while first < drops.count {
            let tile = drops[first].tile, z = height(tile)
            var end = first + 1
            while end < drops.count && drops[end].tile == tile { end += 1 }
            // Three across, most precious first. A fourth becomes visible when a space opens.
            let n = min(3, end - first), width = 1 / Float(n)
            for j in 0..<n {
                let d = drops[first + j], m = model(d, r), old = placed[d.id]
                let scale = min(1.55, 32 / m.size.x, 34 * width / m.size.y)
                let offset = SIMD2<Float>(j == 0 ? 0 : j == 1 ? 0.04 : -0.04, (Float(j) + 0.5) * width - 0.5)
                let at = SIMD3(r.land.middle(tile) + offset, z - d.depth), size = m.size * (scale / 36)
                var x = Instance(model: m.name, position: at, scale: scale); x.solid = false
                let low = at - size * SIMD3(0.5, 0.5, 0)
                visible.append(d.id); bounds[d.id] = LooseShape(low: low, high: low + size, at: at, scale: scale, boxes: m.boxes)
                if whole || old?.instance != x {
                    let id = old?.id ?? r.instance(); placed[d.id] = Placed(id: id, tile: tile, depth: d.depth, instance: x)
                    r.news.scene.append(.put(id, x))
                }
            }
            first = end
        }
        if placed.count > visible.count {
            for k in placed.keys.filter({ bounds[$0] == nil }).sorted() { r.news.scene.append(.remove(placed.removeValue(forKey: k)!.id)) }
        }
    }
}
