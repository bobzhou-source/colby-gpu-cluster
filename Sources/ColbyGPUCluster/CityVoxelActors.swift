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
        } else if walking && field.policy.pedestrianUmbrellas && role != .worker && role != .courier && state != .hurry {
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
        let pace = walking && role != .corgi ? field.policy.pedestrianHurryFactor : 1
        beat = reduceMotion ? 0 : Int(floor((field.time + phase) * fps * speed * pace)) & (frames - 1)
    }

    var key: String { "actor:\(role.rawValue):\(variant):\(state.rawValue):\(beat):\(lantern ? 1 : 0)" }

    private var stride: Int { beat == 0 ? 1 : beat == 2 ? -1 : 0 }
    private var walking: Bool { state == .walk || state == .hurry || state == .umbrellaWalk }
    private var jump: Int { state == .cheer ? [0, 3, 5, 3][beat] : 0 }
    private var bob: Int { walking ? beat & 1 : 0 }
    private var lean: Int { state == .hurry ? 2 : state == .work ? 1 - stride : 0 }
    private var waist: Int { (state == .sit ? CityScale.humanSittingHeightTexels : CityScale.humanHeightTexels) - 15 + bob + jump }
    private var headZ: Int { waist + 8 + (state == .idle ? beat : 0) }
    private var lamp: SIMD3<Int> { SIMD3(3 + lean, -4, waist - 2) }

    var height: CGFloat {
        let h = role == .corgi ? (state == .sit ? CityScale.corgiSittingHeightTexels : CityScale.corgiHeightTexels) + jump + bob
            : state == .umbrellaWalk ? CityScale.umbrellaHeightTexels + bob : headZ + 7
        return CityScale.world(h)
    }

    func bounds(at foot: CGPoint) -> CGRect {
        let half: CGFloat = switch state {
        case _ where role == .corgi: 2.3
        case .work: 2.8
        case .umbrellaWalk: 2.5
        case .hurry: 1.9
        default: 1.6
        }
        let h = height * IsoProjection.fz
        return CGRect(x: foot.x - half, y: foot.y - h - 1, width: 2 * half, height: h + 2)
    }

    @MainActor
    static func forEachLight(for agent: CityAgentFrame, field: CityVoxelFrame, reduceMotion: Bool,
                             _ emit: (SIMD3<Float>, UInt32, Float, Float) -> Void) {
        guard field.sample.night >= 0.28, agent.carriesLantern else { return }
        let pose = Self(agent: agent, field: field, reduceMotion: reduceMotion)
        guard pose.lantern else { return }
        let p = SIMD3<Float>(pose.lamp) / Float(CityScale.groundTexelsPerWorldUnit)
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
    private static let leather: UInt32 = 0x79432E
    private static let gold: UInt32 = 0xFFBA35
    private static let hiVis: UInt32 = 0xFF8F2B
    private static let reflective: UInt32 = 0xE9EEF0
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
        case .scholar: variant & 1 == 0 ? 0x34406A : 0x63355A
        default: Self.coats[variant & 7]
        }
    }

    /// Three quarters brightness, per channel.
    private static func shade(_ c: UInt32) -> UInt32 { ((c >> 1) & 0x7F7F7F) + ((c >> 2) & 0x3F3F3F) }
    /// A quarter of the way to white, per channel; never carries.
    private static func tint(_ c: UInt32) -> UInt32 { c + ((~c >> 2) & 0x3F3F3F) }

    /// 9 leg + 8 torso + 6 head + 1 hair or hat texels. Legs and arms are
    /// two-texel columns; each role reads from one bold cue.
    private func human(_ s: inout CityVoxelStack) {
        let z = waist, x = lean, robe = role == .scholar
        let pants: UInt32 = robe ? 0x2B2A3C : variant & 2 == 0 ? 0x343951 : 0x47506C
        let shoe: UInt32 = role == .worker ? Self.leather : 0x2E2939
        for y in [-3, 1] {
            let side = y < 0 ? -1 : 1
            if state == .sit {
                s.box(-1, y, z - 3, 5, 2, 3, pants)
                s.box(2, y, 1, 2, 2, z - 4, pants)
                s.box(2, y, 0, 3, 2, 1, shoe)
                continue
            }
            let swing = walking ? stride * side * (state == .hurry ? 3 : 2) : 0
            let lift = walking && beat == (side == 1 ? 3 : 1) ? (state == .hurry ? 2 : 1) : 0
            let sole = jump + lift, knee = (z + sole + 1) / 2
            s.box(swing / 2 - 1, y, knee, 2, 2, z - knee, pants)
            s.box(swing - 1, y, sole + 1, 2, 2, knee - sole - 1, pants)
            s.box(swing - 1, y, sole, 3, 2, 1, shoe)
        }
        let body = role == .worker ? Self.hiVis : coat
        s.box(-2, -3, z - 1, 4, 6, 2, pants)
        if robe && state != .sit {
            s.box(-2, -3, jump + 3, 4, 6, z - jump - 3, coat)
            s.box(-2, -3, jump + 3, 4, 6, 1, Self.shade(coat))
        }
        s.box(-2 + x / 2, -3, z, 4, 6, 4, body)
        s.box(-2 + x, -3, z + 4, 4, 6, 4, body)
        s.box(-2 + x, -3, z + 7, 4, 6, 1, Self.tint(body))
        if !robe { s.box(-2 + x / 2, -3, z, 4, 6, 1, Self.shade(body)) }
        switch role {
        case .worker:
            s.box(-2 + x / 2, -3, z + 2, 4, 6, 1, Self.reflective)
        case .own:
            let flutter = walking ? 1 : 0
            s.box(-3 + x, -4, z + 6, 6, 8, 2, Self.gold)
            s.box(-3 + x - flutter, 1, z + 3 + flutter, 1 + flutter, 2, 3, Self.gold)
        case .courier:
            let satchel: UInt32 = 0xC9772F
            s.box(-3, 3, z - 2, 3, 2, 3, satchel)
            s.box(-3, 3, z, 3, 2, 1, Self.shade(satchel))
            for i in 0..<6 {
                let front = i < 4 ? 1 + x : 1 + x / 2
                s.box(front, -3 + i, z + 7 - i, 1, 1, 1, Self.leather)
            }
        case .scholar:
            s.box(-2 + x, -3, z + 7, 4, 6, 1, Self.gold)
            s.box(-3 + x, -2, z + 4, 1, 4, 4, Self.gold)
        case .researcher where variant & 1 != 0:
            let pack: UInt32 = variant & 2 == 0 ? 0x6A4343 : 0x33506B
            s.box(-4 + x, -2, z + 2, 2, 4, 5, pack)
            s.box(-4 + x, -2, z + 6, 2, 4, 1, Self.shade(pack))
        default:
            break
        }
        arms(&s)
        head(&s)
        if state == .umbrellaWalk { umbrella(&s) }
    }

    private func head(_ s: inout CityVoxelStack) {
        let x = lean, z = headZ
        s.box(x - 2, -3, z, 5, 6, 6, skin)
        let helmet = role == .worker || state == .work
        let cap = !helmet && role == .courier
        let beanie = !helmet && role == .visitor && variant & 3 == 0
        let back = variant & 4 == 0 ? 2 : 0
        s.box(x - 3, -3, z + 5, 6, 6, 2, hair)
        s.box(x - 3, -3, z + back, 2, 6, 6 - back, hair)
        if !helmet && !cap && !beanie {
            s.box(x + 2, variant & 1 == 0 ? -3 : 0, z + 4, 1, 3, 1, hair)
        }
        for y in [-2, 1] { s.box(x + 2, y, z + 2, 1, 1, 1, Self.ink) }
        if helmet {
            s.box(x - 3, -4, z + 5, 7, 8, 1, 0xE5A01E)
            s.box(x - 2, -3, z + 6, 5, 6, 1, 0xFFC93A)
        } else if cap {
            let red: UInt32 = 0xD9483B
            s.box(x - 3, -3, z + 5, 6, 6, 2, red)
            s.box(x + 3, -3, z + 5, 2, 6, 1, Self.shade(red))
        } else if beanie {
            s.box(x - 3, -3, z + 5, 6, 6, 2, Self.coats[(variant + 3) & 7])
        }
    }

    private func arms(_ s: inout CityVoxelStack) {
        let z = waist, x = lean
        let halfShoulder = CityScale.humanShoulderTexels / 2
        for y in [-halfShoulder, halfShoulder - 2] {
            let side = y < 0 ? -1 : 1
            if state == .cheer {
                let reach = y + 2 * side
                s.box(x - 1, y + side, z + 7, 2, 2, 3, coat)
                s.box(x - 1, reach, z + 10, 2, 2, 2, coat)
                s.box(x - 1, reach, z + 12 + ((side + beat) & 1), 2, 2, 1, skin)
                continue
            }
            let swing = walking ? -side * stride * (state == .hurry ? 3 : 2) : 0
            s.box(x - 1 + swing / 2, y, z + 4, 2, 2, 4, coat)
            if side < 0 && lantern {
                s.box(x, y, z + 1, 2, 2, 3, coat)
                s.box(lamp.x - 1, y, lamp.z + 2, 2, 2, 1, skin)
            } else if side > 0 && state == .umbrellaWalk {
                s.box(x + 1, y, z + 4, 2, 2, 2, coat)
                s.box(x + 1, y, z + 6, 2, 2, 1, skin)
            } else if side > 0 && state == .work {
                s.box(x + 1, y, z + 5, 3, 2, 2, coat)
                s.box(x + 4, y, z + 5, 1, 2, 2, skin)
            } else if side > 0 && state == .chat {
                s.box(x + 1, y, z + 4, 2, 2, 2, coat)
                s.box(x + 3, y, z + 5 + stride, 1, 2, 1, skin)
            } else if state == .sit || state == .wait {
                s.box(x, y, z + 3, 3, 2, 2, coat)
                s.box(x + 3, side < 0 ? -3 : 1, z + 3, 1, 2, 2, skin)
            } else {
                s.box(x - 1 + swing, y, z + 2, 2, 2, 2, coat)
                s.box(x - 1 + swing, y, z + 1, 2, 2, 1, skin)
                if side < 0 && role == .scholar { s.box(x + 1 + swing, y, z, 1, 2, 3, 0xB03A3E) }
            }
        }
        if lantern {
            s.box(lamp.x - 1, lamp.y - 1, lamp.z + 1, 2, 2, 1, Self.ink, material: .metal)
            s.box(lamp.x - 1, lamp.y - 1, lamp.z - 1, 2, 2, 2, 0xFFCA53, material: .glass, emission: 255)
        } else if state == .work {
            s.box(x + 5, 3, z + 5 + stride, 2, 2, 1, 0xCAD6DC, material: .metal)
            s.box(x + 5, 4, z + 3 + stride, 1, 1, 2, 0x8D9EB3, material: .metal)
            if stride < 0 {
                s.box(x + 7, 2, z + 5, 1, 1, 1, 0xFFD452, emission: 255)
                s.box(x + 8, 5, z + 3, 1, 1, 1, 0xFFD452, emission: 255)
            }
        } else if state == .sit || state == .wait {
            let h = z + 3 + beat
            if state == .wait && variant & 1 == 0 {
                s.box(x + 3, -1, h, 1, 2, 3, 0x2F3446)
            } else {
                s.box(x + 3, -1, h, 2, 2, 2, Self.cream)
            }
        }
    }

    /// An eight-gore dome, one texel per ring, centred over the head. Each
    /// row is inked as runs of one gore colour.
    private func umbrella(_ s: inout CityVoxelStack) {
        let z = CityScale.umbrellaHeightTexels - 5 + bob, panel = Self.coats[variant & 7]
        s.box(1, 4, waist + 7, 1, 1, z - waist - 7, Self.ink, material: .metal)
        for (i, r) in [8, 7, 5, 3].enumerated() {
            for y in -r..<r {
                let row = Double(y) + 0.5
                let half = Int((Double(r * r) - row * row).squareRoot().rounded())
                var start = -half, light = false
                for x in -half...half {
                    let gore = x < half && Int(floor((atan2(row, Double(x) + 0.5) / .pi + 1) * 4)) & 1 == 1
                    if x == -half { light = gore; continue }
                    guard x == half || gore != light else { continue }
                    s.box(1 + start, 2 + y, z + i, x - start, 1, 1, light ? Self.cream : panel)
                    start = x
                    light = gore
                }
            }
        }
        s.box(0, 1, z + 4, 2, 2, 1, Self.ink)
    }

    /// Low loaf body, two-texel legs, upright ears and a tail nub.
    private func dog(_ s: inout CityVoxelStack) {
        let fur: UInt32 = 0xED973F, white: UInt32 = 0xFFF2CE
        let saddle: UInt32 = variant == 0 ? 0xD27E34 : 0x39313A
        if state == .sit {
            s.box(-5, -3, 0, 5, 6, 4, fur)
            s.box(-5, -3, 3, 4, 6, 1, saddle)
            s.box(-2, -3, 3, 5, 6, 4, fur)
            s.box(2, -2, 2, 1, 4, 5, white)
            for y in [-3, 1] {
                s.box(2, y, 0, 2, 2, 3, fur)
                s.box(2, y, 0, 2, 2, 1, white)
                s.box(0, y, 0, 2, 2, 1, white)
            }
            s.box(-6, -1 + stride, 1, 1, 2, 2, fur)
            dogHead(&s, x: 2, z: CityScale.corgiSittingHeightTexels - 6, fur: fur, white: white)
            return
        }
        let base = jump + bob
        for x in [-5, 1] {
            for y in [-3, 1] {
                let side = y < 0 ? -1 : 1, front = x > 0 ? 1 : -1
                let swing = walking ? side * front * stride : state == .cheer ? front : 0
                let lift = walking && beat == (side * front == 1 ? 3 : 1) ? 1 : 0
                s.box(x + swing, y, jump + lift, 2, 2, base + 2 - jump - lift, fur)
                s.box(x + swing, y, jump + lift, 2, 2, 1, white)
            }
        }
        s.box(-6, -3, base + 2, 10, 6, 4, fur)
        s.box(-6, -3, base + 5, 8, 6, 1, saddle)
        s.box(3, -2, base + 2, 1, 4, 3, white)
        s.box(10 - CityScale.corgiLengthTexels, -1 + stride, base + 4, 1, 2, 2, fur)
        dogHead(&s, x: 2, z: base + CityScale.corgiHeightTexels - 6, fur: fur, white: white)
    }

    private func dogHead(_ s: inout CityVoxelStack, x: Int, z: Int, fur: UInt32, white: UInt32) {
        s.box(x - 1, -3, z, 1, 6, 1, 0xBA4141)
        s.box(x, -3, z, 5, 6, 4, fur)
        s.box(x + 4, -1, z + 1, 1, 2, 3, white)
        s.box(x + 5, -2, z, 2, 4, 2, white)
        s.box(x + 7, -1, z + 1, 1, 2, 1, Self.ink)
        for y in [-2, 1] { s.box(x + 4, y, z + 2, 1, 1, 1, Self.ink) }
        for y in [-3, 1] {
            s.box(x, y, z + 4, 2, 2, 2, fur)
            s.box(x + 1, y < 0 ? -2 : 1, z + 4, 1, 1, 1, 0xEC8973)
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
            let elevation = CityScale.texels(lift)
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
