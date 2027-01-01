import Foundation
import simd
import VoxelEngine
import WorldSim

// The god's own hand on ruin, what the windows say about it, and how it looks.

extension RuinDomain {
    /// What is on its way because of a stroke is called back with it; what has landed is time gone by.
    public func wield(_ s: Stroke, _ r: Realm) -> String? { strokes += 1; stroke = strokes; defer { stroke = 0 }; let mine = strokes
        r.onUndo { [weak self] r in guard let me = self else { return }; for p in me.kept.falling.filter({ $0.stroke == mine }).map(\.picture) + me.kept.sleighs.filter({ $0.stroke == mine }).map(\.picture) where p != 0 { r.news.scene.append(.remove(p)) }
            me.kept.falling.removeAll { $0.stroke == mine }; me.kept.sleighs.removeAll { $0.stroke == mine }; me.kept.whirls.removeAll { $0.stroke == mine }; me.kept.troubles.removeAll { $0.stroke == mine } }
        return act(s, r) }
    private func act(_ s: Stroke, _ r: Realm) -> String? { let id = String(s.power.dropFirst(5)), p = s.at
        if id == "fate" { let bag = Calamity.all.filter { $0.side <= max(r.land.width, r.land.depth) }; for _ in 0..<8 { if let c = r.dice.pick(bag), call(c.id, r) { return Lore.find(.disaster, c.id)?.name } }; return "Nothing comes. That is suspicious." }
        guard let here = r.land.index(p) else { return nil }
        func each(_ makes: (SIMD2<Float>) -> Void) { // A drag drops them in a loose row, a wide brush in a cluster.
            guard s.isFirst || r.dice.below(3) == 0 else { return }; s.cluster(seed: r.plan.seed, makes) }
        switch id {
        case "popper", "thumper", "hermit", "shower": each { drop(id, at: SIMD3($0, floor($0, r) + 12), r) }; return nil
        case "eraser", "button", "bigbutton": drop(id, at: SIMD3(p, floor(p, r) + 16), r); if id != "eraser" { r.record("You pressed the \(id == "button" ? "big" : "bigger") red button and dropped a bomb.", 0xD1493F, at: p, in: .god) }; return id == "eraser" ? nil : "You pressed it."
        case "parcel", "clock", "squeaker", "bath", "wick", "rockets": guard let c: Cover = ["parcel": .parcel, "clock": .clock, "squeaker": .squeaker, "bath": .bath, "wick": .wick, "rockets": .rockets][id] else { return nil }; var n = 0
            for i in r.land.under(p, id == "wick" ? Brush(radius: 0) : s.brush) where isPlaceable(i, r) && r.land[i].cover != c { kept.creep[i] = nil; r.land.edit(i) { $0.cover = c; $0.depth = c == .clock ? 30 : 1; $0.isTouched = true }; n += 1 }; return n == 0 && s.isFirst ? "It cannot lie here." : nil
        case "bitrot": var n = 0; for i in r.land.under(p, Brush(radius: max(0, s.brush.radius - 1), shape: s.brush.shape)) where isPlaceable(i, r) { kept.creep[i] = nil; r.land.edit(i) { $0.cover = .bitrot; $0.depth = 6; $0.isTouched = true }; n += 1 }; return !s.isFirst ? nil : bare(r) ? "The ground is unbreakable by law: it will not spread." : n == 0 ? "It cannot live here." : nil
        case "tangle", "slumber", "gourd", "foundry": guard let ref = settle(id, at: p, r) else { return "It needs nine free tiles of dry land." }; r.structures[ref]!.isGodmade = true; r.record("\(Lore.find(.landmark, id)!.name) has settled\(near(r, p)).", 0xE88A3A, at: p, in: .god); return Lore.find(.landmark, id)!.name + " has settled."
        case "backup": guard let ref = erect(id, at: p, side: 1, r) else { return "It cannot stand here." }; r.structures[ref]!.isGodmade = true; let all = r.land.under(p, Brush(radius: 8)); kept.memories[ref] = Memories(places: all, ground: all.map { r.land[$0] }); return "The land has been remembered."
        case "egg", "harp", "mould", "screen": if r.structures.values.contains(where: { $0.kind == id }) { return "There is one already, and one is plenty." }; guard let ref = erect(id, at: p, side: 2, r) else { return "It cannot stand here." }; r.structures[ref]!.isGodmade = true; return Lore.find(.landmark, id)!.line
        case "gust": guard s.isLast else { return nil }; blowOut(p, 3 + 2 * min(3, s.held), by: nil, r); return nil
        case "marble": guard s.isLast else { return nil }; guard let velocity = s.marbleVelocity else { return "Pull back, then let go." }; drop("marble", at: SIMD3(p, floor(p, r) + 2), velocity: velocity, r); return nil
        case "glass": focus(here, held: s.held, s, r); return nil
        case "sleigh": let isEast = p.x < r.land.origin.x + Float(r.land.width) / 2; kept.sleighs.append(Sleigh(at: SIMD2(isEast ? r.land.origin.x + 0.5 : r.land.origin.x + Float(r.land.width) - 0.5, p.y), way: isEast ? 1 : -1, next: r.time + 0.6, stroke: stroke)); return "Something jingles."
        case "wake": return wake(s, here, r)

        case "ratking": guard let rat = everybody(p, 8, r).first(where: { r.souls[$0.id]?.species == "rat" }), crown(rat.id, r) else { return "It takes eight rats to elect one." }; return "Long live."
        default: if id == "gourd" { return nil }; return call(id, at: p, r) ? Lore.find(.disaster, id)?.line : "It cannot happen here." } }

    /// Throws whoever is near, and harms nobody. Big bodies stay; small storms do not.
    func blowOut(_ p: SIMD2<Float>, _ radius: Float, by id: BodyID?, _ r: Realm) { let e = Lore.find(.power, "gust")
        for b in everybody(p, radius, r, living: false) where b.id != id { let d = SIMD2(b.place.x, b.place.y) - p, l = max(0.1, simd_length(d)), f = 1 - l / (radius + 0.5); r.people.launch(b.id, SIMD3(d / l * (2 + 5 * f), 1.5 + 2 * f) / max(0.5, b.isDead ? 1 : r.stats(b.id)[.mass]))
            if !b.isDead { r.cure(b.id, "burning"); for rule in e?.rules ?? [] { r.follow(rule, Moment(me: b.id, other: id, at: SIMD2(b.place.x, b.place.y), key: "power.gust")) } } }
        kept.whirls.removeAll { simd_distance($0.at, p) < radius && $0.size < 2 }; if !bare(r) { for i in r.land.under(p, Brush(radius: Int(radius))) where r.land[i].fire > 0 { r.land.edit(i) { $0.fire = $0.fire > 90 ? $0.fire - 90 : 0 } } }
        for k in kept.sleighs.indices.reversed() where simd_distance(kept.sleighs[k].at, p) < radius { crash(k, r) }; flash(SIMD3(p, floor(p, r) + 0.2), radius, 0xF4F1E6, .dust, lasts: 0.7); r.tell(Tiding(.touched, by: id, at: p, radius: radius, word: "gust")) }

    /// The sun through a lens: thaws, dries, lights, bakes earth to sand and sand to solder, one after the other as the heat climbs.
    func focus(_ i: Int, held: Float, _ s: Stroke, _ r: Realm) { let p = r.land.middle(i); guard let e = Lore.find(.power, "glass") else { return }
        for rule in e.rules { if rule.when == .by(.touched) { if !bare(r) { r.follow(rule, Moment(me: Self.nobody, other: nil, at: p, key: e.key)) } } else { for b in everybody(p, 1.3, r) { r.follow(rule, Moment(me: b.id, other: nil, at: p, key: e.key)) } } }
        for b in kept.whirls where simd_distance(b.at, p) < b.size { split(b.id, r) }; flash(SIMD3(p, floor(p, r) + 0.05), 0.9, 0xF3CF55, .glow, lasts: 0.25)
        for ref in ours where r.structures[ref].map({ inside($0, p) < 0.5 }) ?? false { r.heed(.structure(ref)); r.structures[ref]!.fire = min(1, r.structures[ref]!.fire + 0.15); r.batter(ref, 0.02) }
        guard !bare(r) else { return }
        for n in r.land.under(p, Brush(radius: 1)) { let t = r.land[n]; if t.isBuilt { continue }
            if t.cover == .wallIce { r.land.edit(n) { $0.cover = .none; $0.depth = 0; $0.water = 120 } } else if t.cover == .bitrot || t.cover == .slag { r.land.edit(n) { $0.cover = t.cover == .slag ? .solder : .none } }
            else if t.heat >= 90, t.water == 0, !t.soil.isSea, t.cover == .none, t.growth == .none || t.fire == 0 { r.land.edit(n) { t in if t.growth != .none { t.growth = .none; t.stage = 0; t.char = 200 } else if t.soil == .soil { t.soil = .sand; t.biome = .none; t.heat = 60 } else { t.cover = .solder; t.depth = 2 }; t.isTouched = true } }
            else if t.heat >= 45, t.growth != .none, t.water < 20, t.growth.rawValue <= Growth.wheat.rawValue { r.land.edit(n) { $0.fire = max($0.fire, 140) } } } }

    private func wake(_ s: Stroke, _ here: Int, _ r: Realm) -> String { if case let .structure(ref)? = s.hit, let x = r.structures[ref], Lore.find(.building, x.kind) != nil { guard let id = r.create("walkingHouse", at: x.middle) else { return "It would rather not." }; if !x.name.isEmpty { r.souls[id]?.name = x.name }; r.batter(ref, 2); return "It stretches. Something falls off a shelf." }
        var n = 0; for i in r.land.under(s.at, s.brush) where r.land[i].growth == .tree && n < 6 { if r.create("walkingTree", at: r.land.middle(i)) != nil { r.land.edit(i) { $0.growth = .none; $0.stage = 0 }; n += 1 } }; return n == 0 ? "Nothing here wants to get up." : n == 1 ? "A tree gets up." : "\(n) trees get up." }

    public func foretell(_ s: Stroke, _ r: Realm) -> String? { guard s.power.hasPrefix("ruin."), let i = r.land.index(s.at) else { return nil }; let id = String(s.power.dropFirst(5))
        if let b = Bomb.all[id], id != "marble" { let n = everybody(s.at, b.radius, r).count; return n == 0 ? "Nobody is near." : n == 1 ? "One is near." : "\(n) are near." }
        if NestKind.all[id] != nil || Self.desires.contains(id) || id == "backup" { return !isPlaceable(i, r) ? "It cannot stand here." : Self.desires.contains(id) && r.structures.values.contains { $0.kind == id } ? "There is one already." : r.land[i].cover == .saltsand || r.land[i].soil == .sand ? "It cannot spread over sand." : nil }
        return nil }
    public func describe(_ s: Subject, _ r: Realm) -> [Page.Section] { switch s {
        case let .structure(ref): guard let x = r.structures[ref] else { return [] }; let health = Page.Line("Health", "\(Int(max(0, x.health) * 100)) %", bar: max(0, x.health), colour: 0xD1493F)
            if let n = kept.nests[ref], let k = NestKind.all[n.kind] { return [Page.Section("Nest", [health, Page.Line("Ground it holds", "\(n.held) tiles"), Page.Line("Its young", "\(n.brood.count) of 5"), Page.Line("Stopped by", k.cover == .tracks ? "water, sand, axes" : "fire, sand, axes")] + n.brood.map { Page.Line(r.souls[$0]?.displayName ?? Words.species(k.guest), link: .being($0)) })] }
            if Self.desires.contains(x.kind) { let all = kept.flock.filter { $0.value.thing == ref }.keys.sorted(); return [Page.Section("Admirers", [health, Page.Line("Cannot leave", "\(all.count) of 12")] + all.map { Page.Line(r.souls[$0]?.displayName ?? "", link: .being($0)) })] }
            if let m = kept.memories[ref] { return [Page.Section("Memory", [health, Page.Line("Remembers", "\(m.places.count) tiles")])] }
            if x.kind == "meteorstone" { return [Page.Section("Fallen star", [Page.Line("Star metal", "\(x.goods[.starmetal] ?? 0)")])] }; return []
        case let .tile(i): guard r.land.tiles.indices.contains(i) else { return [] }; let t = r.land[i]; if t.cover == .clock { return [Page.Section("Charge", [Page.Line("Goes off in", "\(t.depth) s")])] }; if t.cover.isCreep, let n = kept.creep[i], kept.nests[n] != nil { return [Page.Section("Creep", [Page.Line("Belongs to", Lore.find(.landmark, kept.nests[n]!.kind)?.name ?? "", link: .structure(n))])] }; return []
        case .world: return [Page.Section("Disasters", tab: "Ruin", [Page.Line("So far", "\(Calamity.all.reduce(0) { $0 + (kept.drawn[$1.id] ?? 0) } + (kept.drawn["ratking"] ?? 0))"), Page.Line("Nests", "\(kept.nests.count)"), Page.Line("Nests torn down", "\(r.counts["nests fell"] ?? 0)")] + kept.seen.reversed().compactMap { Lore.find(.disaster, $0) }.map { Page.Line($0.name, "\(kept.drawn[$0.id] ?? 0)") })]
        default: return [] } }

    // MARK: Looks. 36 texels to a unit.
    func show(_ picture: inout InstanceID, _ model: ModelID, _ at: SIMD3<Float>, yaw: UInt8 = 0, scale: Float = 1, _ r: Realm) { if !isModelled { isModelled = true; r.news.scene += Self.models
            if let art = r.placeArt { r.news.scene.append(.define("ruin.meteor", art.prop("meteor", variant: 0, lit: false, load: 0))) } }
        if picture == 0 { picture = r.instance(); var i = Instance(model: model, position: at, yaw: yaw, scale: scale); i.castsShadow = model != "ruin.meteor"; i.solid = false; r.news.scene.append(.put(picture, i)) } else { r.news.scene.append(.move(picture, to: at, yaw: yaw, duration: 1 / 30)) } }
    static let models: [SceneChange] = { func box(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .metal, glow: UInt8 = 0) -> Box { Box(low: [x, y, z], high: [x + w, y + d, z + h], color: c, material: m, emission: glow) }
        func ball(_ n: Float, _ c: UInt32, _ m: VoxelEngine.Material, glow: UInt8 = 0) -> [Box] { let a = n / 2, b = (n * 0.36).rounded(); return [box(-a, -b, n / 2 - b, n, 2 * b, 2 * b, c, m, glow: glow), box(-b, -a, n / 2 - b, 2 * b, n, 2 * b, c, m, glow: glow), box(-b, -b, 0, 2 * b, 2 * b, n, c, m, glow: glow)] }
        func shell(_ w: Float, _ h: Float, _ c: UInt32, _ band: UInt32) -> [Box] { let a = w / 2; return [box(-a, -a, 4, w, w, h, c), box(-a + 2, -a + 2, 0, w - 4, w - 4, 4, c), box(-a - 0.5, -a - 0.5, 4 + h * 0.6, w + 1, w + 1, 3, band), box(-1, -a - 3, h, 2, w + 6, 8, 0x4F5561), box(-a - 3, -1, h, w + 6, 2, 8, 0x4F5561)] }
        return [.define("ruin.popper", ball(8, 0x4E9A45, .metal) + [box(-1, -1, 8, 2, 2, 3, 0xF3CF55, glow: 180)]), .define("ruin.thumper", shell(12, 18, 0x1B1F2A, 0xD1493F)), .define("ruin.hermit", ball(14, 0xD1493F, .matte) + [box(-10, -10, 0, 3, 3, 5, 0x8A2A2C, .matte), box(7, -10, 0, 3, 3, 5, 0x8A2A2C, .matte), box(-10, 7, 0, 3, 3, 5, 0x8A2A2C, .matte), box(7, 7, 0, 3, 3, 5, 0x8A2A2C, .matte)]), .define("ruin.shell", ball(7, 0xD1493F, .matte)),
            .define("ruin.shower", shell(12, 14, 0xE88A3A, 0xF3CF55)), .define("ruin.eraser", [box(-14, -7, 0, 18, 14, 9, 0xF4F1E6, .matte), box(4, -7, 0, 10, 14, 9, 0xE889B5, .matte)]), .define("ruin.button", shell(18, 26, 0x8A8F98, 0xD1493F)), .define("ruin.bigbutton", shell(28, 44, 0x4F5561, 0xD1493F)),
            .define("ruin.marble", ball(26, 0x5FC9D6, .glass) + [box(-6, -3, 9, 12, 6, 8, 0xA35BC9, .glass, glow: 60)]), .define("ruin.rocket", [box(-2, -2, 0, 4, 4, 10, 0xD1493F, .matte), box(-1, -1, -3, 2, 2, 3, 0xF3CF55, .matte, glow: 255)]),
            .define("ruin.present", [box(-6, -6, 0, 12, 12, 10, 0x3E7BD1, .matte), box(-1.5, -6.5, 0, 3, 13, 10.5, 0xF3CF55, .matte), box(-6.5, -1.5, 0, 13, 3, 10.5, 0xF3CF55, .matte)]),
            .define("ruin.sleigh", [box(-26, -9, 6, 44, 18, 10, 0xD1493F, .wood), box(-26, -9, 16, 10, 18, 8, 0xD1493F, .wood), box(-28, -10, 0, 52, 3, 3, 0xF3CF55), box(-28, 7, 0, 52, 3, 3, 0xF3CF55), box(-14, -7, 16, 14, 14, 12, 0x9A6A43, .matte), box(4, -4, 16, 8, 8, 9, 0x8A8F98), box(12, -2, 20, 1, 4, 2, 0x5FC9D6, glow: 220), box(24, -2, 8, 3, 4, 4, 0xD1493F, glow: 255)])] }()
    public func plumes(_ r: Realm) -> (plumes: [Plume], lights: [Light]) { var plumes: [Plume] = [], lights: [Light] = []; let base: UInt64 = 0x5255_494E_0000_0000
        for f in flashes { let age = Float((r.seconds - f.born) / f.lasts); guard age >= 0, age <= 1 else { continue }
            if f.kind == .fire, let flash = r.placeArt?.blast(at: f.at, id: base + 0x6000_0000 + f.id, age: Float(r.seconds - f.born), energy: f.radius) { plumes.append(flash) }
            plumes.append(Plume(id: base + f.id, kind: f.kind, base: f.at, reach: [0, 0, f.radius * (f.kind == .smoke ? 2 : 0.9)], radius: [f.radius * 0.5, f.radius], strength: 1, rate: 1, color: f.colour, age: age, style: .flow)); let light = f.kind == .glow ? 1 : LandDomain.firelight(r); if (f.kind == .fire || f.kind == .glow) && light > 0 { lights.append(Light(position: f.at + [0, 0, 0.8], color: f.colour == 0 ? 0xFFB060 : f.colour, radius: f.radius * (f.kind == .glow ? 2.2 : 1.25), intensity: light * 1.6 * (1 - age))) } }
        for w in kept.whirls { let z = floor(w.at, r); plumes.append(Plume(id: base + 0x1000_0000 + UInt64(w.id), kind: .dust, base: SIMD3(w.at, z), reach: [cos(w.way) * 0.6, sin(w.way) * 0.6, 3 + w.size * 1.6], radius: [w.size * 0.13, w.size * 0.92], strength: 1, rate: 2.2, style: w.solder > 0 ? .molten : w.water > 200 ? .waterspout : .whirlwind)) }
        for (j, t) in kept.troubles.enumerated() where t.kind == "quake" { for k in 0..<4 { let a = Float(k) * 1.57 + t.left, q = t.at + SIMD2(cos(a), sin(a)) * t.radius * 0.6; plumes.append(Plume(id: base + 0x2000_0000 + UInt64(k) + UInt64(j) * 8, kind: .dust, base: SIMD3(q, floor(q, r)), reach: [0, 0, 1.2], radius: [0.8, 2], strength: 0.7, rate: 1, style: .flow)) } }
        for (k, t) in kept.troubles.enumerated() where t.kind == "heatwave" {
            let z = floor(t.at, r), pulse = 0.5 + 0.2 * sin(t.left * 3)
            plumes.append(Plume(id: base + 0x5000_0000 + UInt64(k), kind: .glow, base: SIMD3(t.at, z + 0.25), reach: [0, 0, 1.2], radius: [t.radius * 0.65, t.radius], strength: pulse, rate: 0.4, color: 0xFFAC45, style: .flow))
        }
        for (k, f) in kept.falling.enumerated() where f.what == "meteor" || f.what == "pebble" || f.what == "rocket" {
            let id = base + 0x3000_0000 + UInt64(k)
            if f.what == "rocket" {
                plumes.append(Plume(id: id, kind: .fire, base: f.at, reach: -simd_normalize(f.velocity) * 2, radius: [0.1, 0.2], strength: 1, rate: 3, style: .trail))
            } else if let art = r.placeArt {
                let height = f.at.z - floor(SIMD2(f.at.x, f.at.y), r)
                let fall = max(0, min(1, 1 + Double(height / f.velocity.z)))
                plumes.append(art.meteorTrail(id: id, at: f.at, path: -f.velocity, grand: f.what == "meteor", fall: fall))
            }
            let night = LandDomain.firelight(r); if night > 0 { lights.append(Light(position: f.at, color: 0xFFB060, radius: 3, intensity: night)) } }
        for ref in kept.nests.keys.sorted() { guard let s = r.structures[ref], let k = kept.nests[ref]?.kind else { continue }; let at = SIMD3(s.middle, floor(s.low - 0.5, r) + 1.6), id = base + 0x4000_0000 + UInt64(ref)
            switch k { case "foundry": plumes.append(Plume(id: id, kind: .smoke, base: at + [0, 0, 0.6], reach: [0.6, 0, 3], radius: [0.25, 0.8], strength: 0.8, rate: 0.6, style: .flow)); lights.append(Light(position: at, color: 0xFF9A40, radius: 4, intensity: 0.9))
            case "tangle": lights.append(Light(position: at, color: 0xFF6A50, radius: 4, intensity: 0.6 + 0.3 * sin(Float(r.seconds * 2))))
            case "slumber": plumes.append(Plume(id: id, kind: .glow, base: at, reach: [0, 0, 1.2], radius: [0.8, 1.6], strength: 0.4, rate: 0.2, color: 0xB99AE0, style: .flow))
            default: lights.append(Light(position: at, color: 0xFFC860, radius: 3.5, intensity: r.isNight ? 1 : 0.3)) } }
        return (plumes, lights) }
}
