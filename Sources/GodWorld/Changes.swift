import simd
import VoxelEngine
import WorldSim

/// Short pieces of business on the actual crowd rows, not orders to the actors.
/// The old costume lasts half a beat longer than the old species. None of this is saved.
enum Change: UInt8, CaseIterable {
    case face, unmask, vampire, wolf, undead, monster, stone, crumble
    case drink, breath, illness, possession, release, spell, curse, blessing, soul
    case oath, wedding, betrayal, secret, friend, gift, theft, belief, rite, level, heal
    case revolt, forge, hunger, meal, chat, touch, brood, smile, struggle, scrap, fold, unfold, claim

    var duration: UInt64 { switch self {
    case .face, .drink, .undead: 66
    case .unmask, .vampire, .wolf, .monster, .stone, .crumble: 42
    case .illness, .soul, .curse, .blessing, .secret: 54
    case .scrap: 120
    case .struggle: 14
    case .fold, .unfold: 14
    case .chat, .meal, .touch, .forge: 18
    default: 30
    } }
    var priority: Int { switch self {
    case .face, .unmask, .wolf, .undead, .monster, .stone, .crumble, .soul, .struggle, .fold, .unfold: 4
    case .vampire, .drink, .breath, .illness, .possession, .release, .curse, .blessing, .wedding, .betrayal, .revolt: 3
    case .spell, .secret, .rite, .theft, .hunger: 2
    case .touch, .chat, .meal, .forge: 0
    default: 1
    } }
}

final class Changes {
    struct Beat {
        let sign: Change, who: BodyID, other: BodyID?, start: UInt64, origin: SIMD3<Float>, serial: UInt8
        let before: (kind: BodyKind, look: UInt16)?, size: UInt8, coat: UInt32
    }
    var enabled = true { didSet { if !enabled && oldValue { cancel() } } }
    private var active: [Beat] = [], serial: UInt8 = 16
    private var flying: [BodyID: (bat: Bool, last: UInt64?)] = [:]
    private struct Scrap {
        let at: SIMD3<Float>, start: UInt64, kind: UInt8, dye: Int, serial: UInt8
        var colour: UInt32?
    }
    private var scraps: [Scrap] = []
    func cancel() { active.removeAll(keepingCapacity: true); flying.removeAll(keepingCapacity: true); scraps.removeAll(keepingCapacity: true) }

    func lost(_ face: Being, _ r: Realm) {
        guard enabled else { return }
        if scraps.count == 8 { scraps.removeFirst() }
        serial = serial == 255 ? 16 : serial + 1
        let dye = Int(face.look & 255)
        let colour = banner(face.id, r) ?? FiguresPeoples.byKind[face.kind].map { $0.cloth[dye % $0.cloth.count].x }
        scraps.append(Scrap(at: face.place * 64 + [11, -5, -24], start: r.frames, kind: face.kind.rawValue, dye: dye, serial: serial, colour: colour))
    }

    private func banner(_ id: BodyID, _ r: Realm) -> UInt32? {
        guard let s = r.souls[id] else { return nil }
        return r.groups[s[.kingdom]]?.banner.colour ?? r.groups[s[.village]]?.banner.colour
    }

    func turn(_ was: Being, into kind: BodyKind, _ species: String, _ r: Realm) {
        guard enabled else { return }
        let sign: Change
        if was.kind == .shapeshifter { sign = .face }
        else if kind == .shapeshifter { sign = .unmask }
        else if kind == .werewolf || was.kind == .werewolf { sign = .wolf }
        else if (kind == .bat || was.kind == .bat) && (r.has(was.id, "vampirism") || kind == .vampire || was.kind == .vampire) {
            sign = kind == .bat ? .fold : .unfold
            flying[was.id] = (kind == .bat, r.frames)
        }
        else if kind == .vampire || was.kind == .vampire { sign = .vampire }
        else if Lore.find(.species, species)?.tags.contains(.undead) == true { sign = .undead }
        else { sign = .monster }
        show(sign, was.id, r, before: (was.kind, was.look))
    }
    func onset(_ status: String, _ id: BodyID, _ r: Realm) {
        guard enabled else { return }
        switch status {
        case "possessed": show(.possession, id, r)
        case "petrified": show(.stone, id, r)
        case "blessed": show(.blessing, id, r)
        case "cursed": show(.curse, id, r)
        default: if Illnesses.byStatus[status] != nil || status == "moonfever" { show(.illness, id, r) }
        }
    }
    func hear(_ t: Tiding, _ r: Realm) {
        guard t.who != nil || t.event == .discovered, t.word != "news" else { return }
        if t.event == .discovered, let ear = t.other { show(.secret, ear, r); return }
        guard let id = t.who else { return }
        switch t.event {
        case .died: show(.soul, id, r)
        case .drained: if let by = t.other { show(.drink, by, r, other: id) }
        case .joined: if case let .group(g)? = t.subject, let k = r.groups[g]?.kind, k == .kingdom || k == .army || k == .clan { show(.oath, id, r) }
        case .fellInLove, .befriended:
            let s: Change = t.event == .fellInLove ? .wedding : .friend
            show(s, id, r, other: t.other); if let o = t.other { show(s, o, r, other: id) }
        case .mated: show(.brood, id, r)
        case .betrayed: show(.betrayal, id, r)
        case .learned, .discovered: show(.secret, id, r)
        case .rebelled: show(.revolt, id, r)
        case .rite: show(.rite, id, r)
        case .stole: if let by = t.other { show(.theft, by, r, other: id) }
        case .gave: if t.word != "tax" { show(.gift, id, r, other: t.other) }
        case .converted: if t.word != "stone" && t.word != "vampire" { show(.belief, id, r) }
        case .levelled: show(.level, id, r)
        case .healed:
            if let i = active.firstIndex(where: { $0.who == id && $0.sign == .soul }) { active.remove(at: i) }
            show(.heal, id, r)
        case .starved: show(.hunger, id, r)
        case .made: show(.forge, id, r)
        case .claimed: show(.claim, id, r)
        case .touched: show(.touch, id, r)
        case .talked: show(.chat, id, r)
        case .ate, .feasted: show(.meal, id, r)
        default: break // e.g. .spell is cast, not landed; .possessed can also mean it ended.
        }
    }

    func show(_ sign: Change, _ id: BodyID, _ r: Realm, other: BodyID? = nil, before: (BodyKind, UInt16)? = nil) {
        guard enabled, let b = r.people.being(id), !b.isIndoors, sign == .soul || !b.isDead else { return }
        // A crowd swearing together needs a few standards, not a forest of them.
        // Keep room for changes of body even in a busy market.
        let frame = r.frames, rank = sign.priority
        var replace: Int?
        for (i, old) in active.enumerated() {
            if frame >= old.start + old.sign.duration { replace = i; continue }
            if old.who == id {
                if old.sign.priority > rank || (old.sign == sign && before == nil && sign != .struggle) { return }
                replace = i; break
            }
            if old.sign == sign, before == nil, sign != .wedding, sign != .friend,
               simd_distance_squared(old.origin, b.place) < (rank == 0 ? 36 : 2.25) { return }
        }
        if replace == nil, active.count >= (rank < 1 ? 6 : rank < 3 ? 16 : 36) {
            guard let i = active.firstIndex(where: { $0.sign.priority < rank }) else { return }; replace = i
        }
        serial = serial == 255 ? 16 : serial + 1
        let size = before == nil ? 1 : r.builds[id]?.stats[.size] ?? 1
        let beat = Beat(sign: sign, who: id, other: other, start: frame, origin: b.place, serial: serial,
                        before: before, size: UInt8(clamping: Int((size * 32).rounded())), coat: before == nil ? 0 : banner(id, r) ?? 0)
        if let i = replace { active[i] = beat } else { active.append(beat) }
    }

    /// Use the wearer's own costumes. A passing conversation never interrupts
    /// fighting, sleeping or being carried. Only paired gestures face a partner.
    private func gesture(_ body: inout CrowdBody, _ sign: Change, _ stage: Int, _ pulse: Float, _ partner: CrowdBody?) {
        let atRest = body.posture == Posture.standing.rawValue || body.posture == Posture.walking.rawValue
        guard atRest || sign.priority >= 2 else { return }
        func pose(_ posture: Posture, _ phase: UInt8 = 0) {
            body.posture = posture.rawValue; body.phase = phase; body.stands = 0
        }
        func dye(_ colour: UInt32, _ opacity: Float = 112) {
            body.tint = UInt32(pulse * opacity) << 24 | colour
        }
        func turnToPartner() {
            guard let p = partner, body.x != p.x || body.y != p.y else { return }
            body.yaw = UInt8(truncatingIfNeeded: Int(atan2(Float(p.y) - Float(body.y), Float(p.x) - Float(body.x)) * 128 / .pi))
        }
        switch sign {
        case .possession:
            if stage < 2 { pose(.staggered) } else if stage < 5 { pose(.grabbed, 120) } else { pose(.standing) }
            dye(0x9C2667, 145)
        case .release:
            if stage < 2 { pose(.grabbed) } else if stage < 4 { pose(.rising, 32) } else { pose(.standing) }
            dye(0xB0F2EA)
        case .spell:
            if stage < 4 { pose(.staggered, 96) }; dye(0x71CDFF, 140)
        case .curse:
            if stage < 2 { pose(.staggered) } else if stage < 5 { pose(.rising, 0) }
            dye(0x803296, 145)
        case .blessing:
            if stage < 2 { pose(.rising) } else if stage < 5 { pose(.standing); body.glow = max(body.glow, 112) }
            dye(0xFFE184)
        case .oath, .belief:
            if stage < 4 { pose(.rising, 0) } else { pose(.standing) }
            dye(sign == .oath ? 0x5A8AC9 : 0xD5E5FA, 76)
        case .revolt:
            if stage < 4 { pose(.striking, 0) }; dye(0xE65333)
        case .wedding, .friend:
            turnToPartner()
            if stage < 2 { pose(.standing) } else if stage < 5 { pose(.carrying, 64) }
            dye(sign == .wedding ? 0xFFACAB : 0x67CCBC, 94)
        case .betrayal:
            if stage < 3 { pose(.staggered) } else { pose(.standing); body.yaw &+= 128 }
            dye(0xC93745)
        case .secret:
            if stage < 4 { pose(.standing); body.yaw &+= stage < 2 ? 24 : 232 }
            dye(0xFBD799, 76)
        case .gift, .theft, .chat:
            turnToPartner()
            if stage < 4 { pose(sign == .theft ? .aiming : sign == .gift ? .carrying : .standing, 64) }
        case .rite, .heal:
            if stage < 3 { pose(.rising) } else { pose(.standing) }
            dye(sign == .rite ? 0xED6725 : 0x8AF5A0)
        case .level:
            if stage < 4 { pose(.standing); body.glow = max(body.glow, 96) }; dye(0xFFD56A)
        case .claim, .forge:
            if stage < 5 { pose(.working, UInt8(stage * 49)) }
        case .meal, .hunger, .brood:
            if stage < 4 { pose(sign == .meal ? .seated : .rising) }
            if sign == .hunger { dye(0xC9925A) }
        case .touch: dye(0xFFE4BB)
        default: break
        }
    }

    /// The GPU interpolates these like all the other rows. A moved slot carries a
    /// different generation, so a new effect never streaks from the last one's feet.
    func draw(_ rows: UnsafeMutableBufferPointer<CrowdBody>, _ count: Int, _ r: Realm, city: [CrowdCostume] = []) -> Int {
        let now = r.frames, horror = r.part(HorrorDomain.self)
        guard enabled, !active.isEmpty || !scraps.isEmpty || !horror.masks.isEmpty || !flying.isEmpty || !horror.veins.isEmpty else { return count }
        var n = count
        func row(_ id: BodyID) -> Int? {
            let i = Int(id.index)
            guard i < count, rows[i].generation != 0, rows[i].generation == UInt8(truncatingIfNeeded: id.generation) else { return nil }
            return i
        }
        func place(_ b: CrowdBody) -> SIMD3<Float> { SIMD3(Float(b.x), Float(b.y), Float(b.z)) }
        func dress(_ actor: inout CrowdBody, _ pose: ChangeBody) {
            if actor.coat == 0, let k = BodyKind(rawValue: actor.kind) {
                let dye = Int(actor.look & 255)
                if let cloth = FiguresPeoples.byKind[k]?.cloth { actor.coat = cloth[dye % cloth.count].x }
                else if let c = city.first(where: { $0.kind == actor.kind && !$0.cloth.isEmpty }) { actor.coat = c.cloth[dye % c.cloth.count].x }
            }
            actor.kind = BodyKind.shapeshifter.rawValue; actor.posture = ChangeBody.posture
            actor.look = UInt16(pose.rawValue) << 8; actor.stands = 0; actor.phase = 0
        }
        func shift(_ actor: inout CrowdBody, _ x: Float, _ y: Float) {
            actor.x = Int16(clamping: Int(actor.x) + Int(x)); actor.y = Int16(clamping: Int(actor.y) + Int(y))
        }
        func put(_ sign: Change, _ p: SIMD3<Float>, _ phase: UInt8, _ generation: UInt8, yaw: UInt8 = 0, size: UInt8 = 0) {
            guard n < rows.count else { return }
            var v = CrowdBody(x: Int16(clamping: Int(p.x)), y: Int16(clamping: Int(p.y)), z: Int16(clamping: Int(p.z)), yaw: yaw, phase: phase, kind: ChangeArt.kind, look: UInt16(sign.rawValue) << 8, generation: generation)
            v.size = size; rows[n] = v; n += 1
        }
        // A running vampire is already drawn as a bat, without ever turning.
        // Only watch the court; never search the crowd. Ignore short starts and stops.
        if !flying.isEmpty || !horror.veins.isEmpty {
            for id in flying.keys where horror.veins[id] == nil { flying[id] = nil }
            for id in horror.veins.keys {
                guard let i = row(id), rows[i].kind == BodyKind.vampire.rawValue else { continue }
                let runs = rows[i].posture == Posture.running.rawValue
                if let state = flying[id] {
                    guard state.bat != runs else { continue }
                    flying[id]?.bat = runs
                    if let last = state.last, now < last + 75 { continue }
                    flying[id]?.last = now
                } else { flying[id] = (runs, runs ? now : nil); if !runs { continue } }
                show(runs ? .fold : .unfold, id, r)
            }
        }
        active.removeAll { now < $0.start || now >= $0.start + $0.sign.duration }
        for beat in active {
            let elapsed = now - beat.start, t = Float(elapsed) / Float(beat.sign.duration)
            guard let i = row(beat.who) else { continue }
            var body = rows[i], sign = beat.sign
            let baseZ = body.z
            if sign != .soul && body.posture == Posture.dead.rawValue { continue }
            if let old = beat.before, t < 0.5 {
                body.kind = old.kind.rawValue; body.look = old.look; body.tint = 0; body.coat = beat.coat; body.size = beat.size
                if sign == .face { body.posture = Posture.standing.rawValue }
            }
            let pulse = 1 - abs(2 * t - 1), stage = min(5, Int(6 * t))
            var yaw: UInt8 = 0
            if sign == .fold || sign == .unfold {
                let frame = sign == .fold ? stage : 5 - stage
                switch frame {
                case 0: body.posture = Posture.standing.rawValue
                case 1, 2, 3:
                    dress(&body, frame == 1 ? .wrap : frame == 2 ? .closed : .bundle)
                    body.z = Int16(clamping: Int(baseZ) + (frame - 1) * 2)
                default:
                    if body.kind == BodyKind.vampire.rawValue { body.posture = Posture.running.rawValue }
                    body.phase = frame == 4 ? 128 : 0
                    body.z = Int16(clamping: Int(baseZ) + (frame == 4 ? 4 : 14))
                }
            } else if sign == .struggle {
                guard let o = beat.other.flatMap(row), rows[o].kind == BodyKind.shapeshifter.rawValue,
                      rows[o].posture != Posture.dead.rawValue, r.has(status: "held", beat.who) else { continue }
                let d = place(body) - place(rows[o])
                guard simd_length_squared(d) < 96 * 96 else { continue }
                let direction = simd_length_squared(d) > 1 ? simd_normalize(d) : SIMD3<Float>(1, 0, 0)
                var thief = rows[o]
                dress(&body, .struggle); dress(&thief, .grasp)
                thief.yaw = UInt8(truncatingIfNeeded: Int(atan2(d.y, d.x) * 128 / .pi)); body.yaw = thief.yaw &+ 128
                let delta = direction * (22 + pulse * 4) - d
                shift(&thief, -delta.x * 0.5, -delta.y * 0.5); shift(&body, delta.x * 0.5, delta.y * 0.5)
                rows[o] = thief
            } else if sign == .face {
                if stage < 3 {
                    dress(&body, stage == 0 ? .grasp : stage == 1 ? .thief : .straighten)
                    body.yaw = 224; body.tint = 0x32FFF6DF
                    shift(&body, Float(stage - 2) * 6, Float(2 - stage) * 6)
                } else {
                    body.posture = Posture.standing.rawValue
                    body.yaw = stage == 4 ? 16 : 32; body.phase = stage == 4 ? 192 : 0
                    if stage == 5 { put(.smile, place(body) - [0, 0, 24], 128, 15, yaw: body.yaw) }
                }
            } else if sign == .illness {
                yaw = body.yaw
                if stage == 1 || stage == 3 {
                    if body.kind == BodyKind.civilian.rawValue || body.kind == BodyKind.elf.rawValue { dress(&body, stage == 1 ? .cough : .coughAgain) }
                    else { body.posture = Posture.feeding.rawValue }
                } else if stage == 2 { body.posture = Posture.staggered.rawValue }
                body.tint = UInt32(min(100, stage * 24)) << 24 | 0xB7C97A
            } else if sign == .undead {
                switch stage {
                case 0: body.posture = Posture.sleeping.rawValue
                case 1: dress(&body, .twitch)
                case 2: dress(&body, .halfUp)
                case 3: body.posture = Posture.staggered.rawValue
                case 4: body.posture = Posture.striking.rawValue; body.phase = 92
                default: body.posture = Posture.standing.rawValue
                }
                body.tint = UInt32(126 * pulse) << 24 | 0xAFCCAD
            } else if beat.before != nil || sign == .stone || sign == .crumble || sign == .vampire {
                body.edge = UInt8(70 * pulse)
                if sign == .stone || sign == .crumble { body.tint = UInt32(153 * (sign == .stone ? t : 1 - t)) << 24 | 0x9A9A92 }
                else if pulse > 0.35 { body.tint = UInt32(200 * (pulse - 0.35)) << 24 | ChangeArt.colour(sign) }
            } else if sign != .drink {
                gesture(&body, sign, stage, pulse, beat.other.flatMap(row).map { rows[$0] })
            }
            var p = place(body)
            if sign == .drink {
                guard let o = beat.other.flatMap(row) else { continue }
                var victim = rows[o]
                let d = place(victim) - p
                guard simd_length_squared(d) < 128 * 128 else { continue }
                let direction = simd_length_squared(d) > 1 ? simd_normalize(d) : SIMD3<Float>(1, 0, 0)
                yaw = UInt8(truncatingIfNeeded: Int(atan2(d.y, d.x) * 128 / .pi))
                if r.gore == .off { sign = .breath }
                if stage < 5 {
                    let spacing: Float = stage == 0 ? 21 : stage == 4 ? 24 : 16
                    let delta = direction * spacing - d
                    shift(&body, -delta.x * 0.5, -delta.y * 0.5); shift(&victim, delta.x * 0.5, delta.y * 0.5)
                    if body.kind == BodyKind.vampire.rawValue || body.kind == BodyKind.civilian.rawValue {
                        dress(&body, stage == 0 || stage == 4 ? .lean : .drink)
                    }
                    body.yaw = yaw
                    if victim.posture != Posture.dead.rawValue {
                        if stage >= 2 && (victim.kind == BodyKind.civilian.rawValue || victim.kind == BodyKind.elf.rawValue) { dress(&victim, .limp) }
                        else { victim.posture = Posture.grabbed.rawValue }
                        victim.yaw = yaw; victim.tint = UInt32(stage * 33) << 24 | 0xD7DCE7
                    }
                    rows[o] = victim; p = place(victim)
                } else if body.kind == BodyKind.vampire.rawValue || body.kind == BodyKind.civilian.rawValue { dress(&body, .wipe); p = place(victim) }
            } else if sign == .gift || sign == .theft, let o = beat.other.flatMap(row) {
                let q = place(rows[o])
                if simd_distance_squared(q, p) < 192 * 192 { p = t < 0.5 ? q : p }
            }
            rows[i] = body
            // No fake shadow under a spark: the costume's origin is below ground.
            if sign == .fold || sign == .unfold { p.z = Float(baseZ) }
            let scale = body.size == 0 ? Float(1) : Float(body.size) / 32
            p.z -= 24 * scale
            put(sign, p, UInt8(t * 255), beat.serial, yaw: yaw, size: body.size)
        }
        scraps.removeAll { now < $0.start || now >= $0.start + Change.scrap.duration }
        for i in scraps.indices where n < rows.count {
            let scrap = scraps[i]
            if scrap.colour == nil, let c = city.first(where: { $0.kind == scrap.kind && !$0.cloth.isEmpty }) {
                scraps[i].colour = c.cloth[scrap.dye % c.cloth.count].x
            }
            put(.scrap, scrap.at, UInt8((now - scrap.start) * 255 / Change.scrap.duration), scrap.serial, yaw: 96)
            rows[n - 1].coat = scraps[i].colour ?? 0
        }
        // A beat late, as if remembering that this face was meant to smile.
        for id in horror.masks.keys where (now + UInt64(id.index) * 37) % 110 >= 78 {
            guard let i = row(id), let pose = Posture(rawValue: rows[i].posture), pose == .walking || pose == .standing || pose == .running,
                  rows[i].kind != BodyKind.shapeshifter.rawValue, r.has(id, "borrowedface") else { continue }
            let b = rows[i], scale = b.size == 0 ? Float(1) : Float(b.size) / 32
            let phase = UInt8(((now + UInt64(id.index) * 37) % 110 - 78) * 8)
            guard let k = BodyKind(rawValue: b.kind) else { continue }
            let height = FiguresPeoples.byKind[k].map { $0.leg + $0.trunk - 18 } ?? 0
            var p = place(b)
            p.z += (height * 64 / 36 - 24) * scale
            put(.smile, p, phase, UInt8(id.index % 14) + 2, yaw: b.yaw, size: b.size)
        }
        return n
    }
}

extension Desk {
    /// Only from the simulation queue, after dressing the real rows and before publishing them.
    public func dressChanges(_ rows: UnsafeMutableBufferPointer<CrowdBody>, _ n: Int, city: [CrowdCostume]) -> Int {
        guard let realm else { return n }
        return realm.changes.draw(rows, n, realm, city: city)
    }
}
