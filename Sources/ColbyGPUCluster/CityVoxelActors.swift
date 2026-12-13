import SwiftUI

/// The rig faces +X, with +Y across the shoulders. A pose is a small, reusable
/// model; the common voxel rasterizer turns it in world space and inks it.
struct CityVoxelActors {
    let role: AgentArchetype
    let state: AgentState
    let angle: Int
    let variant: Int
    let beat: Int
    let lantern: Bool

    private static func angle(_ heading: AgentHeading) -> Int {
        switch heading {
        case .se: 0
        case .sw: 4
        case .nw: 8
        case .ne: 12
        }
    }

    /// Activity actors have projected motion vectors rather than graph headings.
    static func angle(projected heading: CGSize) -> Int {
        let a = heading.width / IsoProjection.s, b = heading.height / IsoProjection.fy
        return (Int((atan2(b - a, b + a) * 4 / .pi).rounded()) * 2) & 15
    }

    @MainActor
    init(agent: CityAgentFrame, field: CityVoxelFrame, reduceMotion: Bool) {
        self.init(role: agent.archetype, state: agent.state, angle: Self.angle(agent.heading),
                  seed: agent.appearanceSeed, phase: agent.animationPhase, field: field,
                  reduceMotion: reduceMotion, nightWalk: agent.carriesLantern && field.sample.night >= 0.28)
    }

    @MainActor
    init(role: AgentArchetype, state: AgentState, angle: Int, seed: Int, phase: Double,
         field: CityVoxelFrame, reduceMotion: Bool, speed: Double = 1, nightWalk: Bool = false) {
        self.role = role
        self.angle = angle
        variant = seed & (role == .corgi ? 1 : 15)
        let walking = state == .walk || state == .hurry || state == .umbrellaWalk
        if role == .corgi {
            self.state = walking ? .walk : state == .cheer ? .cheer : .sit
        } else if walking && field.mood.tier >= .surge && role != .worker && role != .courier && state != .hurry {
            self.state = .umbrellaWalk
        } else {
            self.state = state == .repair ? .work : state
        }
        lantern = nightWalk && walking && (role == .own || (role == .courier && seed & 1 == 0))
        let fps: Double = switch self.state {
        case .walk: role == .corgi ? 8 : 5.5
        case .hurry, .cheer: 9
        case .umbrellaWalk: 6.5
        case .work, .repair: 4
        case .chat: 2.5
        case .sit, .wait, .idle: role == .corgi ? 4 : 0.85
        }
        let frames = role != .corgi && (self.state == .idle || self.state == .sit || self.state == .wait) ? 2 : 4
        beat = reduceMotion ? 0 : Int(floor((field.time + phase) * fps * speed)) & (frames - 1)
    }

    var key: String { "actor:\(role.rawValue):\(variant):\(state.rawValue):\(beat):\(lantern ? 1 : 0)" }
    private var stride: Int { beat == 0 ? 1 : beat == 2 ? -1 : 0 }
    private var walking: Bool { state == .walk || state == .hurry || state == .umbrellaWalk }
    private var jump: Int { state == .cheer ? [0, 10, 15, 10][beat] : 0 }
    private var bob: Int { walking ? beat & 1 : 0 }
    private var lean: Int { state == .hurry ? 5 : state == .work ? 2 - stride : 0 }
    private var waist: Int { (state == .sit ? 14 : 20) + bob + jump }
    private var lamp: SIMD3<Int> { SIMD3(16 + lean, -11, waist - 2 + stride) }

    var height: CGFloat {
        let h = role == .corgi ? 40 + jump : waist + (state == .umbrellaWalk ? 65 : 48)
        return CGFloat(h) / CitySpriteAtlas.groundTexelsPerWorldUnit
    }

    func bounds(at foot: CGPoint) -> CGRect {
        let half: CGFloat = state == .umbrellaWalk ? 7 : role == .corgi ? 5 : 4.5
        let h = height * IsoProjection.fz
        return CGRect(x: foot.x - half, y: foot.y - h, width: 2 * half, height: h + 1.5)
    }

    @MainActor
    static func forEachLight(for agent: CityAgentFrame, field: CityVoxelFrame, reduceMotion: Bool,
                             _ emit: (SIMD3<Float>, UInt32, Float, Float) -> Void) {
        guard field.sample.night >= 0.28, agent.carriesLantern else { return }
        let pose = Self(agent: agent, field: field, reduceMotion: reduceMotion)
        guard pose.lantern else { return }
        let p = SIMD3<Float>(pose.lamp) / Float(CitySpriteAtlas.groundTexelsPerWorldUnit)
        let offset: SIMD3<Float> = switch agent.heading {
        case .se: p
        case .sw: SIMD3(-p.y, p.x, p.z)
        case .nw: SIMD3(-p.x, -p.y, p.z)
        case .ne: SIMD3(p.y, -p.x, p.z)
        }
        emit(SIMD3(Float(agent.x), Float(agent.y), Float(agent.z)) + offset, 0xFFB94E, 2.1, 1.2)
    }

    func build() -> CityVoxelStack {
        var stack = CityVoxelStack()
        if role == .corgi { dog(&stack) } else { human(&stack) }
        return stack
    }

    private static let ink: UInt32 = 0x211E30
    private static let cream: UInt32 = 0xFFF0D1
    private static let brass: UInt32 = 0xE99F39
    private static let leather: UInt32 = 0x79432E
    private static let hairColors: [UInt32] = [0x332939, 0x773F30, 0x42303B, 0xBA683F, 0x283149, 0x603831, 0xAFA5AB, 0x392333]
    private static let skinColors: [UInt32] = [0xFFCE9B, 0xCB825A, 0xF6B682, 0x96553D]
    private static let coats: [UInt32] = [0xC45738, 0x418F93, 0x637EB5, 0x99456A, 0x66965D, 0xE08D43, 0x8B66A1, 0x4EA0B9]
    private var skin: UInt32 { Self.skinColors[(variant >> 1) & 3] }
    private var hair: UInt32 { role == .own ? 0x55302A : Self.hairColors[(variant * 5 + variant / 8) & 7] }
    private var coat: UInt32 {
        switch role {
        case .own: 0x3F6092
        case .worker: variant & 1 == 0 ? 0x426F9F : 0x3F818F
        case .courier: variant & 1 == 0 ? 0x367860 : 0x376877
        case .scholar: variant & 1 == 0 ? 0x48968F : 0x875A93
        default: Self.coats[variant & 7]
        }
    }
    private var scarf: UInt32 { role == .own || role == .courier ? 0xFFBA35 : Self.coats[(variant + 3) & 7] }

    private func human(_ s: inout CityVoxelStack) {
        let pants: UInt32 = variant & 2 == 0 ? 0x343951 : 0x374764
        let z = waist, x = lean
        for side in [-1, 1] {
            let y = side * 4
            let swing = stride * side * (state == .hurry ? 10 : 7)
            let step = walking ? swing : state == .sit ? 10 : state == .cheer ? side * 5 : side
            let lift = walking && beat == (side == 1 ? 3 : 1) ? (state == .hurry ? 7 : 4) : 0
            let sole = jump + lift + (state == .cheer && side == 1 ? 5 : 0)
            let kneeX = state == .sit ? 11 : step / 2 + 2 + lift / 2
            let kneeZ = state == .sit ? z : z - 9 + lift / 2
            s.link((0, y, z), (kneeX, y, kneeZ), 7, pants)
            s.link((kneeX, y, kneeZ), (step, y, sole + 4), 6, pants)
            s.round(step + 1, y, sole, 10, 7, 3, Self.ink)
            s.round(step, y, sole + 2, 8, 7, 4, role == .worker ? Self.leather : 0x494056)
            s.box(step + 2, y - 2, sole + 4, 2, 4, 1, 0xCBAE92)
        }
        s.round(0, 0, z - 3, 11, 15, 6, pants)
        s.round(0, 0, z, 13, 17, 5, coat)
        s.round(x / 2, 0, z + 4, 12, 16, 8, coat)
        s.round(x, 0, z + 10, 12, 18, 6, coat)
        s.round(x, 0, z + 15, 9, 13, 3, skin)
        if role == .worker {
            s.round(0, 0, z, 14, 18, 3, Self.leather)
            s.box(7, -2, z, 1, 4, 3, Self.brass, material: .metal)
            s.round(x, 0, z + 10, 13, 19, 2, 0xFFE398)
        } else {
            for i in 0..<3 {
                let edge = (i == 0 ? 0 : i == 1 ? x / 2 : x) + 6
                s.box(edge, -2, z + 3 + i * 4, 1, 4, 4, role == .own ? 0x90B7DC : Self.cream)
                s.box(edge + 1, -1, z + 4 + i * 4, 1, 1, 1, Self.leather)
            }
        }
        if role == .own || role == .visitor || role == .courier {
            s.round(x, 0, z + 14, 15, 18, 4, scarf)
            s.link((x - 5, 4, z + 16), (-14, 5, z + 12 + stride), 4, scarf)
            s.link((-14, 5, z + 12 + stride), (-20, 6, z + 14 + stride * 2), 3, scarf)
        }
        if role == .courier || role == .scholar || variant & 1 != 0 {
            let pack: UInt32 = role == .courier ? 0xCB7D34 : variant & 2 == 0 ? 0x6A4343 : 0x33506B
            let back = x / 2 - 8
            s.round(back, 0, z + 2, 8, 14, 12, pack)
            s.round(back, 0, z + 11, 9, 14, 4, Self.leather)
            s.box(back - 5, -2, z + 7, 2, 4, 4, Self.brass, material: .metal)
            for side in [-1, 1] {
                s.link((x - 5, side * 6, z + 14), (x + 4, side * 6, z + 15), 3, Self.leather)
                s.link((x + 4, side * 6, z + 15), (x / 2 + 5, side * 6, z + 7), 2, Self.leather)
            }
        }
        arms(&s)
        head(&s, x: x + lean / 2, z: z + 18 + (state == .idle ? beat : 0))
        if state == .umbrellaWalk { umbrella(&s) }
    }

    private func head(_ s: inout CityVoxelStack, x: Int, z: Int) {
        // Tilt the face up towards the isometric camera. A continuous skin
        // plane behind both pupils keeps the far eye inside the silhouette.
        s.round(x + 4, 0, z - 1, 15, 15, 4, skin)
        s.round(x + 3, 0, z + 1, 20, 21, 5, skin)
        s.round(x + 2, 0, z + 5, 21, 23, 9, skin)
        s.box(x + 9, -8, z + 3, 5, 16, 8, skin)
        s.box(x + 9, -5, z + 1, 5, 10, 3, skin)
        s.box(x + 9, -8, z + 11, 4, 16, 4, skin)
        s.round(x, 0, z + 13, 21, 21, 5, skin)
        let smiling = state == .cheer || (state == .chat && beat == 1)
        let blush: UInt32 = skin == 0x96553D ? 0xC36447 : 0xF58971
        for side in [-1, 1] {
            let y = side * 5
            s.round(x + 2, side * 11, z + 5, 6, 5, 7, skin)
            s.round(x + 3, side * 13, z + 7, 3, 2, 3, blush)
            s.box(x + 13, y - 2, z + 12 + (state == .chat && side == 1 ? 1 : 0), 1, 4, 1, hair)
            if smiling {
                s.box(x + 14, y - 2, z + 8, 1, 4, 2, Self.ink)
                s.box(x + 14, y - 1, z + 10, 1, 2, 1, Self.ink)
            } else {
                s.box(x + 14, y - 2, z + 6, 1, 4, 5, 0x261F32)
                s.box(x + 14, y - 1, z + 5, 1, 2, 2, 0x603830)
                s.box(x + 15, y - 1, z + 9, 1, 2, 2, 0xFFFAE7, emission: 58)
            }
            s.box(x + 13, side * 7 - 2, z + 4, 1, 4, 2, blush)
        }
        s.box(x + 14, -2, z + 2, 1, 4, smiling ? 3 : 1, 0x893846)
        if smiling { s.box(x + 15, -1, z + 2, 1, 2, 1, 0xFF857E) }
        else { s.box(x + 14, 2, z + 3, 1, 1, 1, 0x893846) }
        s.box(x + 14, -1, z + 6, 1, 2, 1, 0xFFCC93)
        let helmet = state == .work || role == .worker
        let cap = !helmet && (role == .visitor || role == .courier || (role == .researcher && variant & 3 == 2))
        hairLocks(&s, x: x, z: z, covered: helmet || cap)
        if helmet {
            s.round(x + 1, 0, z + 15, 29, 28, 2, 0xD77C17)
            s.round(x, 0, z + 17, 26, 26, 4, 0xFFB322)
            s.round(x, 0, z + 21, 22, 23, 4, 0xFFC737)
            s.round(x, 0, z + 25, 15, 17, 2, 0xFFDA56)
            s.round(x, 0, z + 26, 18, 5, 2, 0xFFB322)
            s.box(x + 13, -3, z + 17, 1, 6, 3, Self.cream)
        } else if role == .own {
            s.round(x, 0, z + 17, 25, 27, 3, Self.leather)
            for side in [-1, 1] {
                s.round(x + 11, side * 5, z + 15, 6, 8, 7, Self.brass)
                s.box(x + 14, side * 5 - 3, z + 16, 1, 6, 5, 0x3A506E, material: .glass)
                s.box(x + 15, side * 5, z + 19, 1, 2, 2, Self.cream)
            }
            s.link((x - 3, 3, z + 22), (x + 2, 5, z + 26), 4, hair)
        } else if role == .scholar || (role == .researcher && variant & 3 == 1) {
            s.round(x - 12, 0, z + 15, 6, 9, 6, scarf)
            s.round(x - 16, 0, z + 10, 9, 11, 12, hair)
            s.round(x - 18, stride, z + 5, 7, 9, 8, hair)
            s.round(x - 19, stride, z + 2, 4, 6, 6, hair)
        } else if cap {
            s.round(x - 1, 0, z + 15, 26, 27, 5, scarf)
            s.round(x - 2, 0, z + 20, 24, 24, 4, coat)
            s.round(x - 3, 0, z + 24, 18, 18, 3, coat)
            s.round(x - 4, 0, z + 27, 10, 11, 2, coat)
            if role == .courier { s.round(x + 12, 0, z + 15, 11, 21, 2, coat) }
            else { s.round(x - 5, 0, z + 28, 7, 7, 5, Self.cream) }
        }
    }

    /// Separate swept clumps, not concentric discs. Each lock has its own
    /// crown, tapered point and a short specular streak along the part.
    private func hairLocks(_ s: inout CityVoxelStack, x: Int, z: Int, covered: Bool) {
        let shine = ((hair & 0xFEFEFE) >> 1) + 0x554553
        let part = variant & 1 == 0 ? 1 : -1
        s.round(x - 5, 0, z + 6, 15, 22, 12, hair)
        for side in [-1, 1] {
            s.round(x - 5, side * 9, z + 9, 13, 8, 9, hair)
            s.round(x + 4, side * 10, z + 12, 9, 6, 6, hair)
            s.round(x + 6, side * 11, z + 9, 5, 4, 6, hair)
            s.round(x + 7, side * 11, z + 7, 3, 3, 4, hair)
        }
        for i in -2...2 {
            let y = i * 4 * part
            let peak = 24 - i * i + ((i + variant) & 1)
            let front = 11 - i * i / 2
            let fall = covered ? 13 + ((i + variant) & 1) : 14 + ((i + variant) & 3)
            s.round(x - 9 + abs(i), y, z + 4 + ((i + variant) & 3), 9, 7, 12, hair)
            s.round(x + front + 1, y - part, z + fall - 1, 3, 3, 3, hair)
            if covered { continue }
            s.round(x + front, y, z + fall, 5, 6, 5, hair)
            s.round(x - 2, y, z + 15, 22 - i * i, 8, peak - 15, hair)
            s.round(x + 7, y - part, z + 17, 10 - abs(i), 7, peak - 16, hair)
            s.round(x - 5, y + part, z + peak - 2, 11, 6, 4, hair)
            if i == 0 || i == 1 {
                s.round(x + 2, y, z + peak, 6, 5, 3, hair)
                s.box(x + 2, y - 1, z + peak + 3, 3, 2, 1, shine)
            }
            if i == -1 || i == 2 {
                s.box(x + 7, y - part, z + peak + 1, 3, 2, 1, shine)
            }
        }
        if !covered && role == .researcher {
            s.link((x - 6, part * 4, z + 22), (x - 9, part * 7, z + 27), 4, hair)
            s.round(x - 11, part * 8, z + 27, 5, 3, 2, hair)
        }
    }

    private func arms(_ s: inout CityVoxelStack) {
        let z = waist, x = lean
        for side in [-1, 1] {
            let y = side * 10
            let swing = walking ? -side * stride * (state == .hurry ? 10 : 7) : 0
            var hand = (x: x + 2 + swing, y: y, z: z + 1 + abs(swing) / 2)
            var elbow = (x: x + swing / 2 - 2, y: y, z: z + 7)
            if state == .cheer {
                elbow = (x, y * 2, z + 18)
                hand = (x + 3, side * (22 + stride * 2), z + 28 + beat % 2 * 3)
            } else if side == -1 && lantern {
                hand = (lamp.x, lamp.y, lamp.z + 9)
                elbow.x = x + 6
            } else if side == 1 && state == .umbrellaWalk {
                hand = (7, 14, z + 10)
            } else if side == 1 && state == .work {
                hand = (x + 13 - stride * 3, y, z + 7 + stride * 6)
                elbow.x = x + 5
            } else if state == .sit || state == .wait {
                hand = (10, side * 5, z + 7 + beat * 3)
                elbow.x = 3
            } else if state == .chat && side == 1 {
                hand = (10, y + 2, z + 12 + stride * 5)
                elbow.x = 4
            }
            s.link((x, side * 8, z + 12), elbow, 7, coat)
            s.link(elbow, hand, 6, coat)
            s.round(hand.x, hand.y, hand.z - 3, 6, 6, 6, skin)
        }
        if lantern {
            let p = lamp
            s.box(p.x - 1, p.y - 1, p.z + 4, 2, 2, 5, Self.ink, material: .metal)
            s.round(p.x, p.y, p.z - 5, 9, 9, 2, Self.leather)
            s.box(p.x - 3, p.y - 3, p.z - 3, 6, 6, 7, 0xFFCA53, material: .glass, emission: 255)
            s.round(p.x, p.y, p.z + 4, 9, 9, 2, Self.brass)
            for dx in [-4, 3] { for dy in [-4, 3] {
                s.box(p.x + dx, p.y + dy, p.z - 3, 1, 1, 7, Self.leather)
            } }
        } else if state == .work {
            let tip = x + 23 - stride * 6, h = z + 10 + stride * 10
            s.link((x + 12 - stride * 3, 10, z + 7 + stride * 6), (tip, 10, h), 3, 0x8D9EB3)
            s.box(tip - 2, 8, h - 3, 4, 4, 7, 0xCAD6DC, material: .metal)
            for dz in [-3, 2] { s.box(tip + 1, 8, h + dz, 4, 4, 2, 0xE2E6E4, material: .metal) }
            if stride < 0 {
                for i in 0..<5 {
                    s.box(tip + 4 + i * 2, 6 + (i * 7) % 12, h + (i * 5) % 13, 2, 2, 3, 0xFFD452, emission: 255)
                }
            }
        } else if state == .wait && variant & 1 == 0 {
            let h = z + 3 + beat * 3
            s.box(10, -7, h, 2, 14, 11, Self.leather)
            s.box(9, -6, h + 1, 1, 12, 9, Self.cream)
            s.box(9, -3, h + 9, 4, 6, 3, 0x96A3AF, material: .metal)
        } else if state == .sit || state == .wait {
            let h = z + 4 + beat * 3
            s.round(11, 0, h, 7, 7, 7, Self.cream)
            s.round(11, 0, h + 6, 8, 8, 2, 0xFFFCDE)
            s.round(11, 0, h + 8, 6, 6, 1, Self.leather)
            s.box(11, -1, h + 10, 1, 2, 3, Self.cream)
            s.box(10, 0, h + 13, 1, 2, 2, Self.cream)
        }
    }

    private func umbrella(_ s: inout CityVoxelStack) {
        let z = waist + 48
        let panel: UInt32 = Self.coats[variant & 7]
        s.box(6, 13, waist + 5, 2, 2, 40, Self.ink, material: .metal)
        s.link((7, 14, z - 5), (-4, 2, z + 8), 2, Self.ink)
        // Successive conical rings, alternating gores following the slope.
        for (i, r) in [26, 25, 23, 20, 16, 11, 6].enumerated() {
            for y in Swift.stride(from: -r, to: r, by: 2) {
                let x = Int(Double(r * r - (y + 1) * (y + 1)).squareRoot().rounded())
                let seam = min(x, abs(y + 1))
                let h = z + i * 2
                s.box(-4 - x, y + 2, h, x - seam, 2, 2, panel)
                s.box(-4 - seam, y + 2, h, seam * 2, 2, 2, Self.cream)
                s.box(-4 + seam, y + 2, h, x - seam, 2, 2, panel)
            }
        }
        s.round(-4, 2, z + 14, 4, 4, 4, Self.ink)
    }

    private func dog(_ s: inout CityVoxelStack) {
        let sitting = state == .sit, airborne = state == .cheer
        let fur: UInt32 = 0xED973F, white: UInt32 = 0xFFF2CE
        let saddle: UInt32 = variant == 0 ? fur : 0x39313A
        let base = jump + bob, haunch = base + (sitting ? 2 : 6)
        let neck = base + (sitting ? 14 : 11)
        for side in [-1, 1] {
            for front in [-1, 1] {
                let x = front * 9, y = side * 5
                let swing = walking ? side * front * stride * 4 : airborne ? front * 5 : 0
                let lift = walking && beat == (side * front == 1 ? 3 : 1) ? 3 : 0
                let tip = sitting && front < 0 ? x + 5 : x + swing
                s.link((x, y, front > 0 ? neck : haunch + 3), (tip, y, jump + lift + 3), 5, fur)
                s.round(tip + 1, y, jump + lift, 8, 6, 4, white)
            }
        }
        s.round(-6, 0, haunch, 19, 17, 10, fur)
        s.round(-5, 0, haunch + 7, 19, 16, 6, saddle)
        s.round(-5, 0, haunch + 12, 14, 12, 3, saddle)
        s.round(2, 0, neck - 5, 16, 15, 8, white)
        s.round(4, 0, neck, 15, 17, 9, saddle)
        s.round(9, 0, neck - 2, 11, 18, 12, white)
        s.round(10, 0, neck + 8, 13, 18, 3, 0xBA4141)
        s.box(16, -2, neck + 6, 2, 4, 4, Self.brass, material: .metal)
        let wag = stride * 5
        s.link((-12, 0, haunch + 6), (-18, wag, haunch + 10), 6, fur)
        s.round(-19, wag, haunch + 8, 8, 8, 7, fur)
        s.link((-20, wag, haunch + 12), (-19, wag + 1, haunch + 18), 5, white)
        let h = neck + 7
        s.round(12, 0, h, 17, 19, 7, white)
        s.round(11, 0, h + 4, 18, 21, 8, fur)
        s.round(10, 0, h + 11, 16, 18, 4, saddle)
        s.round(10, 0, h + 14, 12, 13, 2, saddle)
        for side in [-1, 1] {
            let y = side * 5
            for i in 0..<5 {
                let w = 9 - i * 2, ear = side * (7 + i)
                s.round(8, ear, h + 11 + i * 2, max(3, w - 1), w, 3, saddle)
                if i < 4 { s.box(8 + w / 2, ear - max(1, w / 2 - 1), h + 12 + i * 2, 1, max(1, w - 2), 2, 0xEC8973) }
            }
            s.round(18, y, h + 7, 5, 5, 5, Self.ink)
            s.box(21, y, h + 10, 1, 2, 2, 0xFFFFFF)
            s.round(17, y + side, h + 12, 3, 4, 2, 0xFFBF69)
        }
        s.box(19, -2, h + 6, 2, 4, 6, white)
        s.box(17, -1, h + 11, 2, 3, 4, white)
        s.round(21, 0, h + 1, 7, 11, 3, Self.ink)
        s.round(22, 0, h + 3, 8, 12, 5, white)
        s.round(25, 0, h + 6, 5, 6, 4, Self.ink)
        s.box(26, -1, h + 10, 1, 2, 1, 0x99A1BC)
        s.round(24, 0, h - 1, 4, 5, 4, 0xEB6370)
    }
}

private extension CityVoxelStack {
    /// Compact chamfered cross-section, centered on the joint in XY.
    mutating func round(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32) {
        let r = min(w, d) / 4, left = x - w / 2, back = y - d / 2
        box(left, back + r, z, w, d - 2 * r, h, color)
        if r > 0 {
            box(left + r, back, z, w - 2 * r, d, h, color)
            if r > 1 { box(left + r / 2, back + r / 2, z, w - 2 * (r / 2), d - 2 * (r / 2), h, color) }
        }
    }

    mutating func link(_ from: (Int, Int, Int), _ to: (Int, Int, Int), _ size: Int, _ color: UInt32) {
        let dx = to.0 - from.0, dy = to.1 - from.1, dz = to.2 - from.2
        let n = max(1, max(abs(dx), abs(dy), abs(dz)) / max(2, size / 2))
        for i in 0...n {
            round(from.0 + dx * i / n, from.1 + dy * i / n, from.2 + dz * i / n - size / 2,
                  size, size, size, color)
        }
    }
}

extension CityRenderer {
    func drawVoxelActor(_ actor: CityVoxelActors, context: inout GraphicsContext, at foot: CGPoint,
                        date: Date, sample: CityPalette.Sample, surfaceZ: CGFloat = 0, lift: CGFloat = 0, opacity: Double = 1,
                        emote: String? = nil, phase: Double = 0) {
        var canvas = context
        canvas.opacity *= opacity
        if shadowLighting != nil {
            let ground = CGPoint(x: foot.x, y: foot.y + lift * IsoProjection.fz)
            let elevation = Int((lift * CitySpriteAtlas.groundTexelsPerWorldUnit).rounded())
            drawVoxelShadow(context: &canvas, key: actor.key, at: ground, angle: actor.angle,
                            elevation: elevation, build: actor.build)
            return
        }
        drawVoxel(context: &canvas, key: actor.key, at: foot, angle: actor.angle, surfaceZ: surfaceZ + lift, build: actor.build)
        if let emote {
            drawEmoteBubble(key: emote, context: &canvas, at: foot, aboveWorldHeight: actor.height,
                            date: date, sample: sample, phaseSeed: phase)
        }
    }
}
