import simd
import VoxelEngine

/// Width across the shoulders and extra length on either side along the spine.
public struct BodyRoom: Sendable {
    public let width, length, height, hover, offset: Float
    public var radius: Float { width + length }
    public init(_ original: BodyKind, size stature: Float = 1, posture: Posture = .standing) {
        let flying = original == .vampire && posture == .running
        let kind: BodyKind = flying ? .bat : original, size: Float = flying ? 1 : stature
        let n = Nature.all[Int(kind.rawValue)]
        offset = flying ? 20.0 / 64 : 0
        hover = flying ? 0 : n.hover * max(0.7, size)
        switch posture {
        case .down, .dead, .crawling, .sleeping: height = min(0.2, n.tall) * size
        default: height = n.tall * size
        }
        let base: (Float, Float)
        switch kind {
        case .sheep, .goat, .alpaca: base = (0.205, 0.075)
        case .deer, .wolf, .hyena, .boar, .dog: base = (0.20, 0.12)
        case .buffalo, .cow, .unicorn, .rhino, .bear, .headlessRider: base = (n.radius, 0.16)
        case .crocodile, .marshmaw: base = (n.radius, 0.22)
        case .snake, .cableSnake: base = (n.radius, 0.15)
        case .fox, .seal, .capybara: base = (n.radius + 0.025, 0.09)
        default: base = (n.isUpright ? max(n.radius, 0.195) : n.radius, 0)
        }
        width = base.0 * size; length = base.1 * size
    }
    /// Fine steps around a shoulder or trunk, tile-scale steps in search of a bank.
    public static func nearest(_ p: SIMD2<Float>, within limit: Float, fits: (SIMD2<Float>) -> Float?) -> SIMD3<Float>? {
        if let z = fits(p) { return SIMD3(p, z) }
        var r: Float = 0.05
        while r <= limit {
            let n = max(8, Int(6.284 * r / (r <= 1 ? 0.11 : 0.35)))
            for k in 0..<n {
                let angle = Float(k) * (2 * .pi / Float(n)), q = p + SIMD2(cos(angle), sin(angle)) * r
                if let z = fits(q) { return SIMD3(q, z) }
            }
            r += r < 1 ? 0.05 : 0.25
        }
        return nil
    }
}

extension CrowdWorld {
    /// Local half-widths and height, in texels, exactly as submitted to the solid feed.
    public func obstacle(_ id: InstanceID, at p: SIMD3<Float> = .zero, size: SIMD3<Float>? = nil) {
        if let size {
            on()
            let d = SIMD2(size.x, size.y) / 36, q = SIMD2(p.x, p.y)
            folk.turf.view.walls.put(id, .init(id: id, low: q - d, high: q + d, base: p.z, top: p.z + size.z / 36))
        } else if folk.isOn { folk.turf.view.walls.put(id, nil) }
    }
    /// After construction, growth, or reopening a map. Never leave someone inside
    /// a freshly placed solid, even on a frame in which time is stopped.
    public func clearObstacles() {
        guard folk.isOn else { return }
        let t = folk.turf.view
        for i in 0..<store.rows where c.flags[i].contains(.alive) && folk.isOwn(i, c) && !folk.errants[i].isHidden {
            let n = Nature.all[Int(c.kind[i].rawValue)], s = folk.errants[i].tuning.size, room = BodyRoom(c.kind[i], size: s)
            let z = n.element == .air || c.flags[i].contains(.airborne) ? c.height[i] : -Float.infinity
            let p = c.place[i], q = t.escape(p, room.width, n.isGiant ? n.tall * s * 0.32 : 0, above: z, n.element)
            if q != p { put(i, at: SIMD3(q, c.height[i])); folk.arrived(i) }
        }
    }
    /// Same column queried by Turf, including the roof rather than the nearest walkable street.
    public func strikeHeight(_ p: SIMD2<Float>, ground: Float) -> Float {
        let support = solids.support(SIMD3(p, Turf.top)).z
        var z = max(ground, support, solids.water(at: p) ?? -.infinity)
        if folk.isOn {
            z = max(z, folk.turf.view.walls.top(p, p, 0))
            near(p, 3) { b in
                let i = Int(b.id.index), radius = bodyRoom(b).radius
                if simd_distance_squared(p, self.c.place[i]) <= radius * radius {
                    z = max(z, b.place.z + self.folk.tall(i, self.c))
                }
                return true
            }
        }
        return z
    }
    public func clearShot(from a: SIMD3<Float>, to b: SIMD3<Float>) -> Bool {
        solids.trace(from: a, to: b) == nil
    }
    /// An already reserved spot from a single synchronous placement batch. The
    /// terrain on the solid feed may still be one patch behind the brush.
    public func arrive(_ kind: BodyKind, at p: SIMD3<Float>, look: UInt16, yaw: Float) -> BodyID? {
        on()
        guard !kind.isThing, let id = add(kind, p, look, level: p.z - Nature.of(kind).hover) else { return nil }
        c.yaw[Int(id.index)] = UInt16(truncatingIfNeeded: Int((yaw * (32768 / .pi)).rounded()))
        return id
    }
    public func bodyRoom(_ b: Being) -> BodyRoom {
        let i = Int(b.id.index)
        return folk.isOn ? folk.shape(i, store.columns) : BodyRoom(b.kind)
    }
}
// `CrowdWorld` as the God Box knows it.
extension CrowdWorld: Populace {
    /// A world without streets has no city and no crowd's ground: only the realm lives there.
    var isWild: Bool { streetPoints.isEmpty }
    private var c: Columns { store.columns }
    private func on() { folk.begin(self) }
    /// The city's own giants have a fight of their own and take no orders.
    private func row(_ id: BodyID) -> Int? { let i = Int(id.index); return store.contains(id) && !c.kind[i].isThing && (traits[Int(c.kind[i].rawValue)].mass <= 100 || folk.isOwn(i, c)) ? i : nil }
    /// In the building by the city's own doing.
    private func isAtWork(_ i: Int) -> Bool { c.posture[i] == .working && !(folk.isOn && folk.isOwn(i, c) && folk.errants[i].isHidden) }

    public var rows: Int { store.rows }
    public func being(_ i: Int) -> Being? { guard i >= 0, i < store.rows, c.flags[i].contains(.alive), !c.kind[i].isThing else { return nil }
        var b = Being(id: store.id(i), kind: c.kind[i], place: SIMD3(c.place[i].x, c.place[i].y, c.height[i]), velocity: SIMD3(c.velocity[i].x, c.velocity[i].y, c.lift[i]), health: Float(c.health[i]) / 255, posture: c.posture[i], look: c.look[i], home: c.home[i] == Store.none ? nil : Int(c.home[i]))
        // Whoever a doll carries moves as its hips do.
        if let v = life.tumble(i, c) { b.velocity = v }
        b.isIndoors = c.posture[i] == .working; if b.isIndoors, folk.isOn, folk.isOwn(i, c) { b.posture = c.health[i] == 0 ? .dead : .standing }; return b }
    public func being(_ id: BodyID) -> Being? { store.contains(id) ? being(Int(id.index)) : nil }
    /// The same wall-clipped step that moves a crowd costume, before quantising for the GPU.
    public func gait(of id: BodyID) -> (yaw: Float, phase: Float)? {
        guard store.contains(id) else { return nil }; let i = Int(id.index)
        return (Float(c.yaw[i]) * (2 * .pi / 65536), Float(c.stride[i]) / 65536)
    }
    public func striker(of id: BodyID) -> BodyID? { guard folk.isOn, let i = row(id), folk.isKnown(i, c), let s = folk.errants[i].striker, store.contains(s) else { return nil }; return s }

    public func near(_ p: SIMD2<Float>, _ r: Float, _ visit: (Being) -> Bool) { var on = true
        func see(_ i: Int) { guard c.flags[i].contains(.alive), c.posture[i] != .working, simd_distance_squared(c.place[i], p) <= r * r, let b = being(i) else { return }; on = visit(b) }
        grid.view.near(p, r + 0.3) { i in if i < store.rows, !(folk.isOn && folk.isNew(i)) { see(i) }; return on }
        if folk.isOn && on { for i in folk.newcomers { see(Int(i)); if !on { break } } } }

    public func footing(near p: SIMD2<Float>) -> SIMD3<Float>? { on(); return stand(near: p, .land) }
    private func stand(near p: SIMD2<Float>, _ e: Nature.Element, room: BodyRoom? = nil, ignoring row: Int? = nil) -> SIMD3<Float>? {
        let t = folk.turf.view, high = t.low + SIMD2(Float(t.width), Float(t.depth)) * Turf.cell
        guard all(p .> t.low - 6), all(p .< high + 6) else { return nil }
        let radius = room?.width ?? 0.195, edge = max(0.7, radius)
        return BodyRoom.nearest(p, within: e == .water ? 12 : 6) { q in
            guard all(q .>= t.low + edge), all(q .<= high - edge) else { return nil }
            let k = t.cellOf(q), wet = t.wet[k]; guard t.z[k] > -.infinity else { return nil }
            if e == .land && !t.isDry(k) || e == .water && wet <= 0.12 { return nil }
            if e != .air, t.built[k], !(k > t.width && k < t.width * (t.depth - 1) && min(t.z[k - 1], t.z[k + 1], t.z[k - t.width], t.z[k + t.width]) > t.z[k] - 0.66) { return nil }
            var floor = t.z[k]
            if e == .water || e == .both { floor += max(0, wet - 0.2) }
            if e == .air { floor += wet }
            let z = floor + (room?.hover ?? 0)
            guard !t.walls.blocked(q, q, radius, above: e == .air ? z : -.infinity) else { return nil }
            if let room {
                var free = true
                near(q, room.radius + 3) { b in
                    if Int(b.id.index) != row, !b.isDead, abs(b.place.z - z) < max(0.5, room.height) {
                        let d = room.radius + bodyRoom(b).radius
                        if simd_distance_squared(q, SIMD2(b.place.x, b.place.y)) < d * d { free = false }
                    }
                    return free
                }
                if !free { return nil }
            }
            return floor
        }
    }
    public func isFree(_ low: SIMD2<Float>, _ high: SIMD2<Float>) -> Bool { on(); let t = folk.turf.view; guard all(low .> t.low + 0.7), all(high .< t.low + SIMD2(Float(t.width), Float(t.depth)) * Turf.cell - 0.7), all(low .<= high), !t.walls.touches(low, high) else { return false }
        let a = t.cellOf(low), b = t.cellOf(high); var least = Float.infinity, most = -Float.infinity
        for y in a / t.width...b / t.width { for x in a % t.width...b % t.width { let k = y * t.width + x; guard t.isDry(k), !t.built[k] else { return false }; least = min(least, t.z[k]); most = max(most, t.z[k]) } }
        return most - least < 0.9 }

    /// Nobody tells them what to do any more: the God Box's own are gone, the city's people are themselves again.
    func disband() { guard folk.isOn else { return }
        for i in 0..<store.rows where c.flags[i].contains(.alive) && folk.isOwn(i, c) { folk.own[i] = 0; if life.minds[i].doll != Store.none { life.drop(Int(life.minds[i].doll)) }
            if c.home[i] == Store.none || isWild { remove(store.id(i)); continue }
            let g = c.generation[i]; life.minds[i] = Mind(); life.minds[i].generation = g; life.minds[i].post = c.place[i]; c.kind[i] = .civilian; c.health[i] = 255; c.flags[i] = .alive; c.posture[i] = .standing; c.velocity[i] = .zero; c.lift[i] = 0; c.timer[i] = 0
            if hasDoor(i) { goIn(i) } else { frame.settle(i) } }
        for m in folk.flying where m.row >= 0 { store.remove(BodyID(index: UInt32(m.row), generation: m.generation)) }
        for shaft in folk.embedded { store.remove(shaft.id) }; folk.embedded = []
        clearDeck()
        folk.end() }

    // MARK: Coming, going, changing

    public func reopen(_ kind: BodyKind, at p: SIMD3<Float>, look: UInt16, health: Float) -> BodyID? {
        on()
        guard !kind.isThing, let id = add(kind, p, look, level: p.z - Nature.of(kind).hover) else { return nil }
        let i = Int(id.index)
        c.health[i] = UInt8((min(1, max(0, health)) * 255).rounded())
        if c.health[i] == 0 { life.minds[i].act = .dead; c.posture[i] = .dead; c.flags[i].insert(.limp) }
        return id
    }
    public func spawn(_ kind: BodyKind, at p: SIMD3<Float>, look: UInt16) -> BodyID? {
        on(); let n = Nature.of(kind), room = BodyRoom(kind), at = SIMD2(p.x, p.y)
        guard !kind.isThing else { return nil }
        // The first terrain patch may still be on its way from the companion.
        guard var q = stand(near: at, n.element, room: room) ?? (n.element == .water ? stand(near: at, .both, room: room) : nil) else { return nil }
        let level = q.z; q.z += room.hover; return add(kind, q, look, level: level)
    }
    private func add(_ kind: BodyKind, _ q: SIMD3<Float>, _ look: UInt16, level: Float) -> BodyID? {
        guard let id = store.spawn(kind, at: SIMD2(q.x, q.y), height: q.z) else { return nil }
        let i = Int(id.index), r = keyed.bits(i, id.generation, 0, .look); c.look[i] = look; c.yaw[i] = UInt16(truncatingIfNeeded: r >> 16); c.stride[i] = UInt16(truncatingIfNeeded: r >> 32); c.flags[i] = [.alive, .ordered]
        life.minds[i] = Mind(); life.minds[i].generation = id.generation; life.minds[i].post = c.place[i]
        folk.own[i] = id.generation; let e = folk.fresh(i, c); e.pointee.level = level; folk.arrived(i); note(.born(id)); return id }
    public func turn(_ id: BodyID, into kind: BodyKind, look: UInt16) { on(); guard let i = row(id), !kind.isThing, !isAtWork(i) else { return }; c.look[i] = look
        guard c.kind[i] != kind else { return } // Changing clothes is not a transformation.
        become(i); c.kind[i] = kind; c.infection[i] = 0; c.fear[i] = 0; life.minds[i].turned = 0; folk.fresh(i, c).pointee.swing = 0 }

    /// From now on it does as the companion says.
    func become(_ i: Int) { guard !folk.isOwn(i, c) else { return }; let g = c.generation[i]; if life.minds[i].generation != g { life.greet(frame, i) }; life.letGo(frame, i)
        if life.minds[i].act != .dead, life.minds[i].act != .limp { life.minds[i].act = .none }; life.minds[i].squad = Store.none; life.minds[i].target = -1
        folk.own[i] = g; c.goal[i] = Store.none; c.seat[i] = Seat.none; c.wish[i] = .zero; c.push[i] = .zero; c.infection[i] = 0; c.fear[i] = 0; c.flags[i].insert(.ordered); c.flags[i].remove([.lingering, .holding, .stray, .fighting])
        if c.gait[i].raise > 0 { c.gait[i].level() }; let e = folk.fresh(i, c); e.pointee.home = c.place[i]; e.pointee.level = c.height[i] }
    /// Back to the city's own day.
    private func release(_ i: Int) { guard folk.isOwn(i, c), c.home[i] != Store.none, c.posture[i] != .dead, !folk.errants[i].isHidden, c.flags[i].isDisjoint(with: [.limp, .airborne]), folk.errants[i].camp == 0 || folk.hosts.isEmpty, !isWild, !c.kind[i].isOfTheRealm else { return }
        folk.own[i] = 0; life.minds[i].act = .none; c.flags[i] = .alive; c.posture[i] = .standing; c.goal[i] = Store.none; c.seat[i] = Seat.none; c.wish[i] = .zero; c.push[i] = .zero; c.timer[i] = 0; frame.settle(i) }

    // MARK: Hurting and healing

    public func hurt(_ id: BodyID, _ amount: Float, push: SIMD3<Float>, cause: Wound) { on(); guard let i = row(id), !isAtWork(i) else { return }; wound(i, amount, push, cause, by: nil, report: false) }
    /// `dealt`: by the crowd's own blows and shots, which armour, shields and a longer life take from. Otherwise the share is as given.
    func wound(_ i: Int, _ share: Float, _ push: SIMD3<Float>, _ cause: Wound, by: BodyID?, at: SIMD3<Float>? = nil, dealt: Bool = false, report: Bool = true) {
        guard c.flags[i].contains(.alive), c.posture[i] != .dead, share > 0 || push != .zero else { return }
        let e = folk.fresh(i, c), n = folk.nature(i, c).pointee, f = frame; if let by { e.pointee.striker = by }
        let along = simd_length(push) > 1e-3 ? simd_normalize(push) : SIMD3(0, 0, cause == .crush ? -1 : 1), spot = at ?? SIMD3(c.place[i].x, c.place[i].y, c.height[i] + folk.tall(i, c) * 0.65)
        if dealt, e.pointee.tuning.isShielded { note(.impact(at: spot, normal: -along, along: along, stuff: .metal)); return }
        e.pointee.owed += share * 255 / (dealt ? max(0.05, e.pointee.tuning.armour * e.pointee.tuning.life) : 1); let damage = Int(min(1000, e.pointee.owed)); e.pointee.owed -= Float(damage); if damage >= 1000 { e.pointee.owed = 0 }
        let isBlow: Bool = switch cause { case .sickness, .hunger, .age, .drowning, .drained, .curse: false; default: true }, isBloody: Bool = switch cause { case .bullet, .bite, .claw, .blast, .crush, .drained: true; default: false }
        if damage > 0, !e.pointee.isHidden { if report { note(.wound(store.id(i), at: spot, along: along, force: Float(damage) / 255, cause: cause)) }
            if isBloody, n.bleeds, damage > 1 { life.minds[i].bleed(damage < 40 ? 1 : 2 + damage / 80) } }
        let left = Int(c.health[i]) - damage
        guard left > 0 else { become(i); let force = Float(damage) / 100, velocity = n.isUpright && folk.mass(i, c) < 8 ? push : .zero, hidden = e.pointee.isHidden
            if hidden { c.health[i] = 0; life.minds[i].act = .dead; life.minds[i].marks &= Mind.shown; note(.fell(store.id(i))); return }
            let shove = SIMD2(velocity.x, velocity.y)
            life.fell(f, self, i, push: shove)
            // Populace supplies velocity, not the impulse that the city's fell divides by mass.
            c.velocity[i] = shove; c.lift[i] = velocity.z
            if folk.gore > 0, folk.gore > 1 || cause == .blast { life.tear(f, self, i, cause, nil, along, force) }
            return }
        c.health[i] = UInt8(left); if damage > 0 || push != .zero, folk.isOwn(i, c), !e.pointee.isHidden { if c.posture[i] == .sleeping { c.posture[i] = .standing }
            if simd_length(push) > 2.2 || push.z > 1 { launch(store.id(i), push) } else { c.velocity[i] += SIMD2(push.x, push.y); if damage >= 45, folk.mass(i, c) < 10, isBlow, c.flags[i].isDisjoint(with: [.limp, .airborne]) { e.pointee.shut = max(e.pointee.shut, 7) } } } }

    public func heal(_ id: BodyID, _ amount: Float) { on(); guard let i = row(id), amount > 0 else { return }
        let was = c.health[i]; c.health[i] = UInt8(max(1, min(255, Float(was) + (amount * 255).rounded(.up)))); let e = folk.fresh(i, c); e.pointee.owed = 0
        if c.health[i] == 255 { life.minds[i].marks &= ~0x7F00 } else if amount > 0.02 { life.minds[i].rinse() }
        guard c.posture[i] == .dead || life.minds[i].act == .dead else { return }
        if life.minds[i].doll != Store.none { life.drop(Int(life.minds[i].doll)) }
        become(i); let lost = life.minds[i].marks & 0x3F; life.minds[i] = Mind(); life.minds[i].generation = id.generation; life.minds[i].marks = lost; life.minds[i].post = c.place[i]
        guard !e.pointee.isHidden else { return }
        c.flags[i] = [.alive, .ordered]; c.posture[i] = .rising; c.timer[i] = 18; c.velocity[i] = .zero; c.lift[i] = 0; c.gait[i].level(); e.pointee.errand = nil; e.pointee.foe = nil; e.pointee.home = c.place[i]; e.pointee.level = c.height[i] }

    public func sever(_ id: BodyID, _ part: Part, velocity: SIMD3<Float>) { on(); guard let i = row(id), !isAtWork(i) else { return }; if life.minds[i].generation != id.generation { life.greet(frame, i) }
        guard folk.gore > 0, !folk.fresh(i, c).pointee.isHidden, folk.gore > 1 || life.limbCount < 24 else { life.minds[i].marks |= part.mark; return }
        life.sever(frame, self, i, part, velocity) }
    public func restore(_ id: BodyID, _ part: Part) { guard let i = row(id), life.minds[i].generation == id.generation else { return }; life.minds[i].marks &= ~part.mark; if folk.isOn, folk.isOwn(i, c), c.posture[i] == .crawling { c.posture[i] = .standing } }
    public func lost(_ id: BodyID) -> UInt16 { guard let i = row(id), life.minds[i].generation == id.generation else { return 0 }; return life.minds[i].marks & 0x3F }
    public var showsBlood: Bool { folk.gore != 0 }
    public func setGore(_ level: UInt8) { on(); let next = min(2, level); if folk.gore != next { folk.gore = next; posed = false } }

    public func shoot(_ shot: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, harm: Float) { on(); folk.fire(self, shot, from: a, to: b, by: id, harm: harm) }
    public func seeShots(_ watch: any ShotWatch) { folk.watch = watch }
    public func safeArea(_ p: SIMD3<Float>, radius: Float, by id: BodyID, target: BodyID?) -> Bool {
        on(); guard let i = row(id) else { return false }
        return folk.danger(frame, i, folk.row(target, frame) ?? -1, folk.errants[i].camp, p, p, 0, 0, 0, radius) == nil
    }
    public func send(_ shot: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, target: BodyID?, camp: UInt16, radius: Float, land: any Landing) -> Bool {
        on(); return folk.fire(self, shot, from: a, to: b, by: id, harm: 0, target: target, camp: camp, area: radius, judge: true, land: land)
    }

    // MARK: Moving about

    // Severed parts have a row and a generation but never a mind or a soul of their own.
    public struct LoosePart: Codable, Sendable {
        public var id: BodyID { BodyID(index: index, generation: generation) }
        public var place: SIMD3<Float>
        var index, generation: UInt32
        var look, yaw, marks: UInt16, part, source: UInt8
    }
    public func loosePart(_ row: Int) -> LoosePart? {
        guard row >= 0, row < store.rows, c.flags[row].contains(.alive), c.kind[row] == .limb else { return nil }
        return LoosePart(place: SIMD3(c.place[row], c.height[row]), index: UInt32(row), generation: c.generation[row], look: c.look[row], yaw: c.yaw[row],
                         marks: life.minds[row].marks, part: c.health[row], source: c.infection[row])
    }
    public func parts(_ visit: (LoosePart) -> Void) {
        for k in 0..<life.limbCount where !life.limbs[k].held {
            if let part = loosePart(Int(life.limbs[k].row)), part.id.generation == life.limbs[k].generation { visit(part) }
        }
    }
    public func isHeldPart(_ id: BodyID) -> Bool {
        (0..<life.limbCount).contains { life.limbs[$0].row == Int32(id.index) && life.limbs[$0].generation == id.generation && life.limbs[$0].held }
    }
    public func movePart(_ id: BodyID, to p: SIMD3<Float>, held: Bool, hidden: Bool = false) {
        let i = Int(id.index)
        guard store.contains(id), c.kind[i] == .limb,
              let k = (0..<life.limbCount).first(where: { life.limbs[$0].row == Int32(i) && life.limbs[$0].generation == id.generation }) else { return }
        life.limbs[k].held = held
        c.place[i] = SIMD2(p.x,p.y); c.height[i] = p.z; c.velocity[i] = .zero; c.lift[i] = 0
        c.posture[i] = hidden ? .working : .dead
    }
    public func reopenPart(_ part: LoosePart) -> LoosePart? {
        guard life.limbCount < Life.maxLimbs,
              let id = store.spawn(.limb, at: SIMD2(part.place.x, part.place.y), height: part.place.z) else { return nil }
        let i = Int(id.index)
        c.flags[i].insert([.limp, .ordered]); c.posture[i] = .dead; c.look[i] = part.look; c.yaw[i] = part.yaw
        c.health[i] = part.part; c.infection[i] = part.source
        life.minds[i] = Mind(); life.minds[i].generation = id.generation; life.minds[i].marks = part.marks
        life.limbs[life.limbCount] = Limb(row: Int32(i), generation: id.generation); life.limbCount += 1
        return loosePart(i)
    }
    public func suspend(_ id: BodyID, at p: SIMD3<Float>) {
        place(id, at: p)
        guard let i = row(id), !isAtWork(i) else { return }
        c.place[i] = SIMD2(p.x,p.y); c.height[i] = p.z
        if life.minds[i].act != .dead { c.posture[i] = .grabbed }
    }

    public func hide(_ id: BodyID, _ isHidden: Bool) { on(); guard let i = row(id), !isAtWork(i) else { return }; become(i); let e = folk.fresh(i, c); guard e.pointee.isHidden != isHidden else { return }; e.pointee.isHidden = isHidden
        if life.minds[i].doll != Store.none { life.drop(Int(life.minds[i].doll)) }
        c.velocity[i] = .zero; c.lift[i] = 0; c.push[i] = .zero; e.pointee.turns = 0; e.pointee.swing = 0
        if isHidden { c.posture[i] = .working; c.flags[i] = [.alive, .limp, .ordered]; return }
        let isDead = life.minds[i].act == .dead; if !isDead { life.minds[i].act = .none }; c.posture[i] = isDead ? .dead : .standing; c.flags[i] = isDead ? [.alive, .limp, .ordered] : [.alive, .ordered]; folk.arrived(i); put(i, at: SIMD3(c.place[i].x, c.place[i].y, c.height[i])) }
    public func place(_ id: BodyID, at p: SIMD3<Float>) { on(); guard let i = row(id), !isAtWork(i) else { return }; become(i); if life.minds[i].doll != Store.none { let isDead = life.minds[i].act == .dead; life.drop(Int(life.minds[i].doll)); if !isDead { life.minds[i].act = .none; c.flags[i] = [.alive, .ordered]; c.posture[i] = .standing } }
        c.velocity[i] = .zero; c.lift[i] = 0; c.flags[i].remove(.airborne); put(i, at: p); if !folk.errants[i].isHidden { folk.arrived(i) } }
    /// On the ground there, unless it is meant to be above it.
    public func landing(_ id: BodyID, at p: SIMD3<Float>) -> SIMD3<Float>? {
        guard let i = row(id), !isAtWork(i) else { return nil }
        return landing(i, at: p).position
    }
    private func landing(_ i: Int, at p: SIMD3<Float>) -> (position: SIMD3<Float>, level: Float) {
        let t = folk.turf.view, edge = t.low + 0.7, far = t.low + SIMD2(Float(t.width), Float(t.depth)) * Turf.cell - 0.7, e = folk.fresh(i, c)
        let n = folk.nature(i, c).pointee, room = BodyRoom(c.kind[i], size: e.pointee.tuning.size)
        let at = simd_clamp(SIMD2(p.x, p.y), edge, far)
        let q = t.escape(at, room.width, n.isGiant ? room.height * 0.32 : 0, above: n.element == .air ? p.z : -.infinity, n.element), k = t.cellOf(q)
        let under = solids.support([q.x, q.y, max(p.z, t.z[k]) + 0.3]).z, low = under > -.infinity ? under : t.z[k], sea = t.wet[k] > Turf.deep ? t.z[k] + t.wet[k] - 0.4 : -.infinity
        return (SIMD3(q, max(p.z, low, sea)), low)
    }
    private func put(_ i: Int, at p: SIMD3<Float>) {
        let (position, low) = landing(i, at: p), q = SIMD2(position.x, position.y), e = folk.errants + i
        c.place[i] = q; c.height[i] = position.z; e.pointee.level = low; e.pointee.home = q; e.pointee.turns = 0; e.pointee.held = 0; e.pointee.patience = 0; if c.gait[i].raise > 0 { c.gait[i].level() } }

    public func airborne(_ id: BodyID) -> UInt8? {
        guard let i = row(id) else { return nil }
        if c.flags[i].contains(.airborne) { return c.posture[i].rawValue }
        // Limp in a doll's hands and not yet at rest.
        guard c.posture[i] != .dead, let v = life.tumble(i, c), simd_length(v) > 0.5 else { return nil }
        return Posture.down.rawValue
    }
    public func resumeThrow(_ id: BodyID, velocity: SIMD3<Float>, posture: UInt8) {
        guard let i = row(id), let pose = Posture(rawValue: posture) else { return }
        c.velocity[i] = SIMD2(velocity.x, velocity.y); c.lift[i] = velocity.z
        c.flags[i].insert(.airborne); c.posture[i] = pose
    }
    public func launch(_ id: BodyID, _ v: SIMD3<Float>) { on(); guard let i = row(id), !isAtWork(i), simd_length(v) > 0.01 else { return }; become(i); let e = folk.fresh(i, c); guard !e.pointee.isHidden else { return }
        if life.minds[i].doll != Store.none { return }
        c.velocity[i] = SIMD2(v.x, v.y); c.lift[i] = v.z; e.pointee.turns = 0; e.pointee.swing = 0
        if c.posture[i] == .dead { if life.freshCount < life.capacity { life.fresh[life.freshCount] = Int32(i); life.freshCount += 1 }; return }
        c.flags[i].insert(.airborne); c.flags[i].remove(.limp)
        // A dash or a leap of its own stays on its feet; whoever is thrown does not.
        let isOwnDoing: Bool = if case .steer? = e.pointee.errand { true } else { v.z < 1 || v.z > 2.5 * simd_length(SIMD2(v.x, v.y)) && v.z < 4.5 }
        c.posture[i] = isOwnDoing ? .running : folk.nature(i, c).pointee.isUpright && folk.mass(i, c) < 8 ? .down : .staggered }

    public func order(_ id: BodyID, _ errand: Errand?) { on(); guard let i = row(id), !isAtWork(i) else { return }
        guard let errand else { let e = folk.fresh(i, c); if e.pointee.errand != nil { e.pointee.errand = nil; e.pointee.home = c.place[i]; e.pointee.turns = 0 }; release(i); return }
        become(i); let e = folk.fresh(i, c); guard e.pointee.errand != errand else { return }
        // Going on to much the same place keeps the way already found; `heading` lets go of it when the goal has moved.
        e.pointee.errand = errand; if e.pointee.patience > 20 { e.pointee.patience = 20 } }
    public func tune(_ id: BodyID, _ tuning: Tuning) { on(); guard let i = row(id) else { return }; folk.fresh(i, c).pointee.tuning = tuning }
    public func enlist(_ id: BodyID, camp: UInt16) { on(); guard let i = row(id) else { return }; let e = folk.fresh(i, c); guard e.pointee.camp != camp else { return }; e.pointee.camp = camp; e.pointee.foe = nil; if folk.hosts.contains(camp), !isAtWork(i) { become(i) } }
    public func setWar(_ a: UInt16, _ b: UInt16, _ on: Bool) { self.on(); guard a != b, a != 0, b != 0 else { return }; if on { folk.wars.insert(Folk.pair(a, b)) } else { folk.wars.remove(Folk.pair(a, b)) }
        folk.hosts = Set(folk.wars.flatMap { [UInt16($0 >> 16), UInt16($0 & 0xFFFF)] })
        for i in 0..<store.rows where c.flags[i].contains(.alive) && folk.isKnown(i, c) && folk.errants[i].camp != 0 && folk.hosts.contains(folk.errants[i].camp) && !isAtWork(i) { become(i) } }
}
