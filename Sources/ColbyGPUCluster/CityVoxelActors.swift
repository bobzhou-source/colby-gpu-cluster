import Foundation
import SwiftUI
import simd

// MARK: - People & companions

/// The immutable sculpt and its exact extents share the rasterizer's transform.
final class CityVoxelActorModel: Sendable {
    let stack: CityVoxelStack
    let angle: Int
    let scale: CGFloat
    private let world: CityWorldBox
    private let projected: CGRect

    init(_ stack: CityVoxelStack, angle: Int = 0, scale: CGFloat = 1) {
        self.stack = stack
        self.angle = angle
        self.scale = scale
        world = stack.worldBox(at: .zero, angle: angle, scale: scale)
        projected = stack.projectedBounds(at: .zero, angle: angle, scale: scale)
    }

    func worldBox(at center: CGPoint, z: CGFloat = 0) -> CityWorldBox {
        world.offsetBy(dx: center.x, dy: center.y, dz: z)
    }

    func projectedBounds(at anchor: CGPoint) -> CGRect { projected.offsetBy(dx: anchor.x, dy: anchor.y) }

    static func projected(_ p: SIMD3<Float>, scale: CGFloat, at anchor: CGPoint) -> CGPoint {
        let pitch = scale / CityVoxelStack.groundTexelsPerWorldUnit
        let offset = IsoProjection.project(CGFloat(p.x) * pitch, CGFloat(p.y) * pitch, CGFloat(p.z) * pitch)
        return CGPoint(x: anchor.x + offset.x, y: anchor.y + offset.y)
    }

    // Immutable assets; NSCache serializes publication and can evict under pressure.
    final class Library: @unchecked Sendable {
        private let cache = NSCache<NSString, CityVoxelActorModel>()

        init(capacity: Int) { cache.countLimit = capacity }

        func model(_ key: String, _ build: () -> CityVoxelActorModel) -> CityVoxelActorModel {
            let key = key as NSString
            if let model = cache.object(forKey: key) { return model }
            let model = build()
            cache.setObject(model, forKey: key)
            return model
        }

        func posed(_ key: String, angle: Int, scale: CGFloat = 1, _ build: () -> CityVoxelStack) -> CityVoxelActorModel {
            let yaw = angle & 15
            if yaw == 0 { return model(key) { .init(build(), scale: scale) } }
            return model("\(key):\(yaw)") {
                let source = model(key) { .init(build(), scale: scale) }
                return .init(source.stack, angle: yaw, scale: scale)
            }
        }
    }
}

/// The rig faces +X, with +Y across the shoulders. A pose is a small, reusable
/// model; the common voxel rasterizer turns it in world space and inks it.
struct CityVoxelActors {
    let role: AgentArchetype
    let state: AgentState
    let angle: Int
    let variant: Int
    let beat: Int
    let lantern: Bool
    private let seatTop: Int?
    private let oarGripX: Int?

    private static func angle(_ heading: AgentHeading) -> Int {
        switch heading {
        case .se: 0
        case .sw: 4
        case .nw: 8
        case .ne: 12
        }
    }

    @MainActor
    init(agent: CityAgentFrame, field: CityVoxelFrame, reduceMotion: Bool, oarGripX: Int? = nil) {
        let mutationProgress: Double? = if case let .mutation(progress)? = agent.effect { progress } else { nil }
        self.init(role: agent.archetype, state: agent.state, angle: agent.angle ?? Self.angle(agent.heading),
                  seed: agent.appearanceSeed, phase: agent.animationPhase, field: field,
                  reduceMotion: reduceMotion, nightWalk: agent.carriesLantern && field.sample.night >= 0.28,
                  chair: agent.activity != .picnic, oarGripX: oarGripX, mutationProgress: mutationProgress)
    }

    @MainActor
    init(role: AgentArchetype, state: AgentState, angle: Int, seed: Int, phase: Double,
         field: CityVoxelFrame, reduceMotion: Bool, speed: Double = 1, nightWalk: Bool = false,
         chair: Bool = false, oarGripX: Int? = nil, mutationProgress: Double? = nil) {
        self.role = role
        self.angle = angle
        let seated = role != .corgi && state == .sit
        self.oarGripX = seated ? oarGripX : nil
        seatTop = seated ? (oarGripX != nil ? CityVoxelWatercraft.rowerSeatHeightTexels
                            : chair ? CityScale.benchSeatHeightTexels : nil) : nil
        variant = seed & (role == .corgi ? 1 : 15)
        let walking = state == .walk || state == .hurry || state == .umbrellaWalk
        if role == .corgi {
            self.state = switch state {
            case .barkCorgi, .cheer: state
            case .sprintPanic, .walk, .hurry, .umbrellaWalk: .walk
            default: .sit
            }
        } else if state == .walk && field.policy.pedestrianUmbrellas && role != .worker && role != .courier {
            self.state = .umbrellaWalk
        } else {
            self.state = state == .repair ? .workRepair : state
        }
        lantern = nightWalk && walking && (role == .own || (role == .courier && seed & 1 == 0))
        let fps: Double = switch self.state {
        case .walk: role == .corgi ? 8 : 5.5
        case .hurry, .cheer: 9
        case .sprintPanic: 12
        case .umbrellaWalk, .barkCorgi: 6.5
        case .mutateBurst: 8
        case .work, .repair, .workRepair: 5
        case .shambleZombie, .cower: 3.5
        case .chat, .studyInspect: 2.5
        case .carcosaTrance: 1.8
        case .sit, .wait, .idle: role == .corgi ? 4 : 0.85
        }
        let frames = role != .corgi && (self.state == .idle || self.state == .sit || self.state == .wait) ? 2 : 4
        let pace = walking && role != .corgi ? field.policy.pedestrianHurryFactor : 1
        // Still poses keep the beat that actually communicates the action.
        if reduceMotion {
            beat = self.state == .barkCorgi ? 1 : self.state == .mutateBurst ? 2 : 0
        } else if self.state == .mutateBurst, let mutationProgress {
            beat = min(3, max(0, Int(4 * mutationProgress)))
        } else {
            beat = Int(floor((field.time + phase) * fps * speed * pace)) & (frames - 1)
        }
    }

    var key: String {
        let pose = "actor:\(role.rawValue):\(variant):\(state.rawValue):\(beat):\(lantern ? 1 : 0)"
        if let oarGripX { return "\(pose):row:\(oarGripX)" }
        return seatTop != nil ? "\(pose):chair" : pose
    }

    private var stride: Int { beat == 0 ? 1 : beat == 2 ? -1 : 0 }
    private var walking: Bool {
        switch state {
        case .walk, .hurry, .umbrellaWalk, .sprintPanic, .shambleZombie: true
        default: false
        }
    }
    private var repairing: Bool { state == .workRepair || state == .work }
    private var infected: Bool { state == .shambleZombie || (state == .mutateBurst && beat >= 2) }
    private var jump: Int { state == .cheer ? [0, 3, 5, 3][beat] : 0 }
    private var bob: Int { walking ? beat & 1 : 0 }
    private var lean: Int {
        switch state {
        case .sprintPanic: 3
        case .cower: 4
        case .mutateBurst: 2 + stride
        case .shambleZombie: 4 + stride
        case .studyInspect: 2 + stride
        case .hurry: 2
        case .work, .workRepair: 1 - stride
        default: 0
        }
    }
    private var sway: Int { state == .carcosaTrance || infected ? stride : 0 }
    private var waist: Int {
        if state == .cower { return 5 + (beat & 1) }
        if state == .sit { return seatTop.map { $0 + 1 } ?? CityScale.humanSittingHeightTexels - 15 }
        return CityScale.humanHeightTexels - 15 + bob + jump - (infected ? 1 : 0)
    }
    private var headZ: Int {
        switch state {
        case .cower: waist + 4
        case .mutateBurst: waist + 6 + (beat & 1)
        case .shambleZombie: waist + 5 + (beat == 1 ? 1 : 0)
        case .carcosaTrance: waist + 7 - (beat & 1)
        case .studyInspect: waist + 7
        case .sit where seatTop != nil: waist + 7
        default: waist + 8 + (state == .idle ? beat : 0)
        }
    }
    private var headX: Int {
        switch state {
        case .cower, .shambleZombie, .carcosaTrance, .studyInspect: lean + 2
        default: lean
        }
    }
    private var lamp: SIMD3<Int> { SIMD3(3 + lean, -4, waist - 2) }

    private static let library = CityVoxelActorModel.Library(capacity: 512)

    private var model: CityVoxelActorModel { Self.library.posed(key, angle: angle, sculpt) }

    var height: CGFloat { CityScale.world(Int(model.stack.heightRange.upperBound)) }
    func bounds(at foot: CGPoint) -> CGRect { model.projectedBounds(at: foot) }
    func worldBox(at center: CGPoint, surfaceZ: CGFloat = 0) -> CityWorldBox {
        model.worldBox(at: center, z: surfaceZ)
    }

    @MainActor
    static func forEachLight(for agent: CityAgentFrame, field: CityVoxelFrame, reduceMotion: Bool,
                             _ emit: (SIMD3<Float>, UInt32, Float, Float) -> Void) {
        guard field.sample.night >= 0.28, agent.carriesLantern else { return }
        let pose = Self(agent: agent, field: field, reduceMotion: reduceMotion)
        guard pose.lantern else { return }
        let offset = CityVoxelStack.rotated(SIMD3<Float>(pose.lamp), angle: pose.angle)
            / Float(CityVoxelStack.groundTexelsPerWorldUnit)
        emit(SIMD3(Float(agent.x), Float(agent.y), Float(agent.z)) + offset, 0xFFB94E, 2.1, 1.2)
    }

    func build() -> CityVoxelStack { model.stack }

    private func sculpt() -> CityVoxelStack {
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
    private var skin: UInt32 {
        infected ? (variant & 1 == 0 ? 0xA0B878 : 0x80A47C) : Self.skinColors[(variant >> 1) & 3]
    }
    private var hair: UInt32 { role == .own ? 0x55302A : Self.hairColors[(variant * 5 + variant / 8) & 7] }
    private var coat: UInt32 {
        if state == .carcosaTrance { return variant & 1 == 0 ? 0xAC782F : 0x9F672C }
        return switch role {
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
        let z = waist, x = lean, sy = sway, trance = state == .carcosaTrance
        let robe = trance || (role == .scholar && !walking && state != .cower && state != .mutateBurst)
        let pants: UInt32 = robe ? 0x2B2A3C : variant & 2 == 0 ? 0x343951 : 0x47506C
        let shoe: UInt32 = role == .worker ? Self.leather : 0x2E2939
        for y in [-3, 1] {
            let side = y < 0 ? -1 : 1
            if state == .sit {
                let thigh = seatTop ?? z - 3
                let kneeX = seatTop != nil ? 2 : 3
                s.box(-2, y, thigh, kneeX + 4, 2, z + 1 - thigh, pants)
                s.box(kneeX, y, 1, 2, 2, thigh - 1, pants)
                s.box(kneeX, y, 0, 3, 2, 1, shoe)
                continue
            }
            if state == .cower {
                s.box(-3, y, 0, 5, 2, 1, shoe)
                s.box(-1, y, 1, 3, 2, z - 1, pants)
                s.box(1, y, z - 2, 3, 2, 3, pants)
                continue
            }
            let running = state == .sprintPanic || state == .hurry
            let step = state == .sprintPanic ? 5 : running || infected ? 3 : 2
            let drag = infected && side == -1 ? -1 : 0
            let swing = walking ? stride * side * step + drag : 0
            let lift = walking && beat == (side == 1 ? 3 : 1) ? (running ? 3 : infected && side < 0 ? 0 : 1) : 0
            let sole = jump + lift, knee = (z + sole + 1) / 2
            s.box(swing / 2 - 1, y, knee, 2, 2, z - knee, pants)
            s.box(swing - 1, y, sole + 1, 2, 2, knee - sole - 1, pants)
            s.box(swing - 1, y, sole, 3, 2, 1, shoe)
        }
        let body = role == .worker && !trance && !infected ? Self.hiVis : coat
        let torsoTop = min(waist + 8, headZ)
        s.box(-2, -3, z - (seatTop != nil ? 0 : 1), 4, 6, 2, pants)
        if robe && state != .sit {
            s.box(-2, -3, jump + 3, 4, 6, z - jump - 3, coat, emission: trance ? 60 : 0)
            s.box(-2, -3, jump + 3, 4, 6, 1, Self.shade(coat))
        }
        s.box(-2 + x / 2, -3, z, 4, 6, 3, body)
        s.box(-2 + x, -3 + sy, z + 3, 4, 6, torsoTop - z - 3, body)
        s.box(-2 + x, -3 + sy, torsoTop - 1, 4, 6, 1, Self.tint(body))
        if !robe { s.box(-2 + x / 2, -3, z, 4, 6, 1, Self.shade(body)) }
        if trance {
            s.box(2, -3 + sy, z + 1, 1, 2, torsoTop - z - 1, 0xE1AE47, emission: 135)
            s.box(-2, -3, 3, 4, 6, 1, 0xDE9E35, emission: 120)
        } else if state != .cower && !infected {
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
        }
        arms(&s)
        head(&s)
        if state == .umbrellaWalk { umbrella(&s) }
    }

    private func head(_ s: inout CityVoxelStack) {
        let x = headX, z = headZ, y = sway
        s.box(x - 2, y - 3, z, 5, 6, 6, skin, emission: infected ? 78 : 0)
        if state == .carcosaTrance {
            s.box(x - 3, y - 3, z + 5, 6, 6, 2, 0xC59745, emission: 115)
            s.box(x - 3, y - 3, z, 2, 6, 6, 0x996229, emission: 72)
            s.box(x + 2, y - 2, z + 2, 1, 1, 1, 0xFFF0A2)
            s.box(x + 2, y + 1, z + 2, 1, 1, 1, 0xFFF0A2)
            return
        }
        let helmet = !infected && (role == .worker || repairing)
        let cap = !helmet && !infected && role == .courier
        let beanie = !helmet && role == .visitor && variant & 3 == 0
        let back = variant & 4 == 0 ? 2 : 0
        s.box(x - 3, y - 3, z + 5, 6, 6, 2, hair)
        s.box(x - 3, y - 3, z + back, 2, 6, 6 - back, hair)
        if !helmet && !cap && !beanie {
            s.box(x + 2, y + (variant & 1 == 0 ? -3 : 0), z + 4, 1, 3, 1, hair)
        }
        for eye in [-2, 1] { s.box(x + 2, y + eye, z + 2, 1, 1, 1, infected ? 0xD8DC9B : Self.ink) }
        if infected { s.box(x + 2, y - 1, z, 1, 3, 1, 0x50644A) }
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
            if let grip = oarGripX {
                s.box(-1, y, z + 4, 2, 2, 3, coat)
                let start = min(grip, 0)
                s.box(start, y, 9, max(grip, 0) - start + 1, 2, 2, coat)
                s.box(grip - 1, y, 9, 2, 2, 2, skin)
                continue
            }
            switch state {
            case .sprintPanic, .mutateBurst:
                let forearm = x + (state == .sprintPanic ? side * stride : -side * stride)
                let fistZ = z + (side * (beat < 2 ? 1 : -1) < 0 ? 14 : 16)
                s.box(x - 1, y, z + 6, 3, 2, 4, coat)
                s.box(forearm - 1, y + side, z + 9, 2, 2, fistZ - z - 9, coat)
                s.box(forearm - 1, y + side, fistZ, 2, 2, 1, skin)
                continue
            case .cower:
                s.box(x, y, z + 2, 4, 2, 3, coat)
                s.box(x + 3, y, z + 4, 2, 2, 4, coat)
                s.box(x + 3, y, z + 8, 2, 2, 2, skin)
                continue
            case .shambleZombie:
                let reach = side * stride > 0 ? 7 : 5
                let pitch = (side < 0 ? -1 : 1) + (beat == 1 ? 1 : 0)
                s.box(x - 1, y + sway, z + 3, 3, 2, 3, Self.shade(coat))
                s.box(x + 1, y + sway, z + 4 + pitch, reach - 1, 2, 2, coat)
                s.box(x + reach, y + sway, z + 4 + pitch, 2, 2, 2, skin, emission: 78)
                continue
            case .carcosaTrance:
                s.box(x, y + sway, z + 3, 2, 2, 4, coat)
                s.box(x + 1, y + sway, z + 2, 3, 2, 2, coat)
                s.box(x + 4, side < 0 ? -2 + sway : sway, z + 3, 2, 2, 1, skin)
                continue
            case .studyInspect:
                s.box(x, y, z + 4, 2, 2, 3, coat)
                s.box(x + 1, y, z + 4, 4, 2, 2, coat)
                s.box(x + 5, y, z + 5, 1, 2, 2, skin)
                continue
            default:
                break
            }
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
            } else if side > 0 && repairing {
                let handZ = z + 5 + stride
                s.box(x + 1, y, min(handZ, z + 6), 3, 2, 2, coat)
                s.box(x + 4, y, handZ, 1, 2, 2, skin)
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
        } else if state == .studyInspect {
            s.box(x + 5, -4, z + 5, 2, 8, 1, 0x5B4234, material: .wood)
            s.box(x + 5, -3, z + 6, 2, 6, 1, Self.cream)
            s.box(x + 5, -3, z + 7, 1, beat < 2 ? 2 : 5, 1, 0x9CA6AA)
        } else if repairing {
            s.box(x + 5, 3, z + 5 + stride, 2, 2, 1, 0xCAD6DC, material: .metal)
            s.box(x + 5, 4, z + 3 + stride, 1, 1, 2, 0x8D9EB3, material: .metal)
            if stride < 0 {
                s.box(x + 7, 2, z + 5, 1, 1, 1, 0xFFD452, emission: 255)
                s.box(x + 8, 5, z + 3, 1, 1, 1, 0xFFD452, emission: 255)
            }
        } else if oarGripX == nil && (state == .sit || state == .wait) {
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

    /// The ears top out at seven texels on four paws or sitting. Short
    /// legs stay planted as the trot alternates the lifted diagonal pairs.
    private func dog(_ s: inout CityVoxelStack) {
        let fur: UInt32 = 0xED973F, white: UInt32 = 0xFFF2CE
        let saddle: UInt32 = variant == 0 ? 0xD27E34 : 0x39313A
        if state == .sit {
            s.box(-5, -3, 0, 6, 6, 3, fur)
            s.box(-5, -3, 2, 5, 6, 1, saddle)
            s.box(-1, -3, 2, 5, 6, 3, fur)
            s.box(3, -2, 1, 1, 4, 4, white)
            s.box(-6, -1 + stride, 0, 1, 2, 2, fur)
            for y in [-3, 1] {
                s.box(2, y, 0, 3, 2, 1, white)
            }
            dogHead(&s, x: 2, z: CityScale.corgiSittingHeightTexels - 4, fur: fur, white: white)
            return
        }
        let bark = state == .barkCorgi
        let base = jump
        for x in [-5, 1] {
            for y in [-3, 1] {
                let side = y < 0 ? -1 : 1, front = x > 0 ? 1 : -1
                let swing = walking || bark ? side * front * stride : state == .cheer ? front : 0
                let lift = (walking || bark) && beat == (side * front == 1 ? 3 : 1) ? 1 : 0
                s.box(x + swing, y, base + lift, 2, 2, 2 - lift, fur)
                s.box(x + swing, y, base + lift, 2, 2, 1, white)
            }
        }
        s.box(-6, -3, base + 2, 10, 6, 3, fur)
        s.box(-6, -3, base + 4, 8, 6, 1, saddle)
        s.box(3, -2, base + 2, 1, 4, 2, white)
        s.box(10 - CityScale.corgiLengthTexels, -1 + stride, base + 3, 1, 2, 2, fur)
        dogHead(&s, x: 2, z: base + CityScale.corgiHeightTexels - 4, fur: fur, white: white)
    }

    private func dogHead(_ s: inout CityVoxelStack, x: Int, z: Int, fur: UInt32, white: UInt32) {
        let bark = state == .barkCorgi && beat & 1 == 1
        s.box(x - 1, -3, z, 1, 6, 1, 0xBA4141)
        s.box(x, -3, z, 5, 6, 3, fur)
        s.box(x + 4, -1, z + 1, 1, 2, 2, white)
        s.box(x + 5, -2, z + (bark ? 1 : 0), 2, 4, 2, white)
        s.box(x + 7, -1, z + 1, 1, 2, 1, Self.ink)
        if bark {
            s.box(x + 5, -2, z - 1, 2, 4, 1, white)
            s.box(x + 5, -2, z, 2, 4, 1, Self.ink)
            s.box(x + 6, -1, z, 2, 2, 1, 0xD37774)
        }
        for y in [-2, 1] { s.box(x + 4, y, z + 2, 1, 1, 1, Self.ink) }
        for y in [-3, 1] {
            s.box(x, y, z + 2, 2, 2, 2, fur)
            s.box(x + 1, y < 0 ? -2 : 1, z + 3, 1, 1, 1, 0xEC8973)
        }
    }
}

extension CityRenderer {
    func drawVoxelActor(_ actor: CityVoxelActors, context: inout GraphicsContext, at foot: CGPoint,
                        date: Date, sample: CityPalette.Sample, surfaceZ: CGFloat = 0, lift: CGFloat = 0, opacity: Double = 1,
                        emote: String? = nil, phase: Double = 0, hitSink: CitySceneHitSink? = nil, hit: CitySceneEntity? = nil) {
        var canvas = context
        canvas.opacity *= opacity
        if shadowLighting != nil {
            let ground = CGPoint(x: foot.x, y: foot.y + lift * IsoProjection.fz)
            let elevation = CityScale.texels(lift)
            drawVoxelShadow(context: &canvas, key: actor.key, at: ground, angle: actor.angle,
                            elevation: elevation, build: actor.build)
            return
        }
        drawVoxel(context: &canvas, key: actor.key, at: foot, angle: actor.angle, surfaceZ: surfaceZ + lift,
                  hitSink: hitSink, hit: hit, build: actor.build)
        if let emote {
            drawEmoteBubble(key: emote, context: &canvas, at: foot, aboveWorldHeight: actor.height,
                            date: date, sample: sample, phaseSeed: phase)
        }
    }
}

// MARK: - Kaiju

enum CityVoxelKaiju {
    static func worldBox(_ pose: CityWorldDirector.KaijuPose, still: Bool = false) -> CityWorldBox {
        KaijuRig(pose, still: still).geometry.world
    }

    static func bounds(_ pose: CityWorldDirector.KaijuPose, still: Bool) -> CGRect {
        KaijuRig(pose, still: still).geometry.projected
    }
}

/// The two patrol directions are mirror images in projection: swapping world
/// X and Y preserves depth. Local +X is the muzzle, +Y the camera-side flank.
struct KaijuRig {
    private static let library = CityVoxelActorModel.Library(capacity: 128)
    static let density = CityScale.groundTexelsPerWorldUnit / CityScale.kaijuScale
    let pose: CityWorldDirector.KaijuPose
    let heave: CGFloat
    let rear: CGFloat
    let wag: CGFloat
    let curl: CGFloat
    let beam: CGFloat
    let power: Float
    let clock: CGFloat
    /// Skyward atomic beam under heavy load (Wave 8), 0...1.
    let sky: CGFloat
    var open: Bool { rear > 0.38 || beam > 0 }
    var angle: Int { pose.heading < 0 ? 4 : 0 }
    /// The head glances a sixteenth-turn toward the ferry or the saucer.
    var headAngle: Int { (angle + pose.glance) & 15 }
    var side: Int { pose.heading < 0 ? -1 : 1 }

    init(_ pose: CityWorldDirector.KaijuPose, still: Bool, night: Double = 0) {
        self.pose = pose
        clock = pose.step * 2 * .pi
        let charge = CGFloat(pose.dorsalCharge)
        sky = pose.skyBeam
        rear = max(pose.roar, pose.skyBeam * 0.9)
        beam = max(pose.state == .roarSalute ? rear : 0, pose.skyBeam)
        let breath = still ? 0 : sin(pose.tailPhase * 1.45) * (0.9 + charge)
        heave = pose.bob * 3 + breath + abs(sin(clock)) * pose.liveliness * 1.5
        wag = still ? 0 : sin(pose.tailPhase) * (2 + 3 * charge)
        curl = still ? 0 : sin(pose.tailPhase - 0.65) * (3 + 5 * charge)
        power = (0.18 + 0.86 * Float(charge) + 0.46 * Float(rear)) * (1 + 0.42 * Float(night))
    }

    func world(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SIMD3<Float> {
        let dx = (side > 0 ? x : y) / Self.density
        let dy = (side > 0 ? y : x) / Self.density
        return SIMD3(Float(pose.x + dx), Float(pose.y + dy), Float(z / Self.density))
    }

    static func screen(_ p: SIMD3<Float>) -> CGPoint {
        IsoProjection.project(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z))
    }

    func step(_ near: Bool) -> (x: CGFloat, lift: CGFloat, lane: CGFloat, swing: CGFloat) {
        let phase = (pose.step + (near ? 0.5 : 0)).truncatingRemainder(dividingBy: 1)
        let travel = phase < 0.5 ? -cos(phase * 2 * .pi) : 3 - 4 * phase
        let lift = max(0, sin(phase * 2 * .pi)) * pose.liveliness
        let swing = sin(clock) * pose.liveliness * (near ? 1 : -1)
        return (travel * pose.stride * Self.density, lift * 6, near ? 15 : -15, swing)
    }

    func forEachPart(_ visit: (String, CityVoxelActorModel, SIMD3<Float>) -> Void) {
        func part(_ name: String, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, yaw: Int? = nil,
                  _ sculpt: () -> CityVoxelStack) {
            let direction = yaw ?? angle
            let key = "kaiju.\(name)"
            let model = Self.library.posed(key, angle: direction, scale: CityScale.kaijuScale, sculpt)
            visit(key, model, world(x, y, z))
        }
        func limbs(_ near: Bool) {
            let (x, lift, lane, swing) = step(near)
            part("leg", x, lane, lift, KaijuSculpt.leg)
            let flank = near ? side : -side
            part("arm.\(flank).\(open)", 2 * swing, 0, heave + swing * 3) {
                KaijuSculpt.arm(side: flank, raised: open)
            }
        }
        part("tip.\(side)", 0, curl, curl * 0.38) { KaijuSculpt.tail(tip: true, side: side) }
        part("tail.\(side)", 0, wag, heave * 0.28) { KaijuSculpt.tail(tip: false, side: side) }
        limbs(false)
        part("trunk", 0, 0, heave, KaijuSculpt.trunk)
        limbs(true)
        part("head.\(open)", headShift, 0, headLift, yaw: headAngle) { KaijuSculpt.skull(open: open) }
    }

    var geometry: (world: CityWorldBox, projected: CGRect) {
        var world: CityWorldBox?
        var projected = CGRect.null
        forEachPart { _, model, p in
            let part = model.worldBox(at: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)), z: CGFloat(p.z))
            world = world.map { $0.union(part) } ?? part
            projected = projected.union(model.projectedBounds(at: Self.screen(p)))
        }
        return (world!, projected)
    }

    private func socket(_ p: SIMD3<Float>, angle: Int, pivot: SIMD3<Float>) -> SIMD3<Float> {
        pivot + CityVoxelStack.rotated(p, angle: angle) / Float(Self.density)
    }

    func headSocket(_ p: SIMD3<Float>) -> SIMD3<Float> {
        socket(p, angle: headAngle, pivot: world(headShift, 0, headLift))
    }

    var crest: SIMD3<Float> { headSocket(KaijuSculpt.crestLight) }
    var dorsal: SIMD3<Float> { socket(KaijuSculpt.dorsalLight, angle: angle, pivot: world(0, 0, heave)) }
    var tailLight: SIMD3<Float> {
        socket(KaijuSculpt.tailLight * SIMD3(1, Float(side), 1), angle: angle, pivot: world(0, wag, heave * 0.28))
    }

    var headLift: CGFloat { heave * 1.32 + rear * 6 }
    var headShift: CGFloat { -rear * 2 + sin(clock) * pose.liveliness }
    var mouth: SIMD3<Float> { headSocket(KaijuSculpt.mouth) }
    /// The beam launches from between the open jaws.
    var beamOrigin: SIMD3<Float> {
        sky > 0 ? headSocket(KaijuSculpt.mouth + SIMD3(14, 0, 14)) : mouth
    }
    /// A skyward beam is one straight, steep ray forward and up out of the
    /// jaws, leaning clear of the snout so it never paints across the face.
    var beamTip: SIMD3<Float> {
        if sky > 0 { return headSocket(KaijuSculpt.mouth + SIMD3(Float(14 + 170 * sky), 0, Float(14 + 340 * sky))) }
        return headSocket(KaijuSculpt.mouth + SIMD3(Float(73 * beam), Float(-14 * beam), Float(58 * beam)))
    }
}

extension CityVoxelStack {
    /// Horizontal ellipsoid chords with rounded flank normals. A waterline
    /// can clip the volume without moving the sampled color/normal.
    fileprivate mutating func sculptOval(
        _ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int,
        step: Int, material: CityVoxelMaterial = .matte, glow: UInt8,
        clipAtWaterline: Bool = false,
        trim: (Int, Int, Int) -> Int = { _, _, depth in depth },
        tone: (Float, Float, Float, Int, Int) -> UInt32
    ) {
        for k in stride(from: -rz, to: rz, by: step) {
            let full = min(step, rz - k), base = z + k
            let row = clipAtWaterline ? max(0, base) : base
            let height = base + full - row
            guard height > 0 else { continue }
            let v = (Float(k) + Float(full) * 0.5) / Float(rz)
            let ring = 1 - v * v
            let extent = max(1, Int((Float(rx) * sqrt(ring)).rounded()))
            for i in stride(from: -extent, to: extent, by: step) {
                let width = min(step, extent - i)
                let u = (Float(i) + Float(width) * 0.5) / Float(rx)
                let t = sqrt(max(0, ring - u * u))
                let px = x + i
                let depth = trim(px, row, max(1, Int((Float(ry) * t).rounded())))
                let inner = depth * 2 / 3
                let nx = u * Float(ry) / Float(rx), nz = v * Float(ry) / Float(rz)
                if inner > 0 {
                    box(px, y - inner, row, width, inner * 2, height, tone(u, v, 0, px, row),
                        material: material, emission: glow, normal: SIMD3(nx, 0, nz))
                }
                for sign in [-1, 1] {
                    let w = Float(sign) * t
                    box(px, y + (sign > 0 ? inner : -depth), row, width, depth - inner, height,
                        tone(u, v, w, px, row), material: material, emission: glow, normal: SIMD3(nx, w, nz))
                }
            }
        }
    }
}

/// Each articulated piece is sliced once, independently of the animation clocks.
private struct KaijuSculpt {
    private var stack = CityVoxelStack()
    private static let teal: UInt32 = 0x467874
    private static let deep: UInt32 = 0x32585A
    private static let jade: UInt32 = 0x5C9186
    private static let ink: UInt32 = 0x202737
    private static let ivory: UInt32 = 0xFFF1C7
    static let mouth = SIMD3<Float>(36, 1, 65)
    static let crestLight = SIMD3<Float>(-11, 5, 98)
    static let dorsalLight = SIMD3<Float>(-27, 6, 51)
    static let tailLight = SIMD3<Float>(-39, 10, 21)

    private mutating func oval(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int,
                               _ color: UInt32, step: Int = 2, scales: Bool = false,
                               breast: Bool = false, glow: UInt8 = 0) {
        func mark(_ x: Int, _ row: Int) -> Int {
            let tile = (x + 120 + (row / 4 & 1) * 2) / 4
            return (tile * 37 + row / 4 * 71 + tile * row / 4) & 31
        }
        stack.sculptOval(x, y, z, rx, ry, rz, step: step, glow: glow, trim: { x, row, depth in
            if breast && (row + 3) % 8 < 2 { return max(1, depth - 1) }
            return scales && mark(x, row) >= 28 ? depth + 1 : depth
        }) { _, _, _, x, row in
            if breast {
                let band = (row + 3) % 8
                return band < 2 ? 0xB4AD83 : band < 4 ? 0xF6EBC0 : row > 37 ? 0xE9DBAC : 0xD4C89E
            }
            guard scales else { return color }
            let tone = mark(x, row)
            return tone < 4 ? Self.deep : tone >= 28 ? Self.jade : color
        }
    }

    /// A swept, split-facet crystal with a dark socket and an ice-white edge.
    private mutating func crystal(_ x: Int, _ y: Int, _ z: Int, _ size: Int, rake: Int) {
        for j in 0..<size {
            let cx = x - rake * j / size
            let w = max(1, (size - j + 2) / 3)
            let d = max(1, (size - j + 4) / 5)
            let root = j < 2
            stack.box(cx - w, y - d, z + j, w, 2 * d, 1, root ? 0x275467 : 0x1687BB,
                      material: .glass, emission: root ? 0 : 145)
            stack.box(cx, y - d, z + j, w, 2 * d, 1, root ? 0x367A85 : 0x54EAF4,
                      material: .glass, emission: root ? 0 : 222)
            if j > size / 3 {
                stack.box(cx, y - d, z + j, 1, 2 * d, 1, 0xCAFFFF, material: .glass, emission: 255)
            }
        }
    }

    static func trunk() -> CityVoxelStack {
        var s = Self()
        s.oval(-2, 0, 34, 22, 20, 26, teal, scales: true)
        s.oval(0, 0, 55, 18, 16, 22, teal, scales: true)
        s.oval(13, 0, 35, 14, 16, 23, ivory, breast: true)
        s.oval(12, 0, 56, 10, 12, 12, ivory, breast: true)
        for (x, z, size) in [(-20, 24, 12), (-21, 35, 15), (-18, 47, 17), (-15, 60, 16)] {
            s.crystal(x, 0, z, size, rake: size - 2)
            s.crystal(x + 3, 7, z, size / 2, rake: size / 2)
            s.crystal(x + 3, -7, z, size / 2, rake: size / 2)
        }
        return s.stack
    }

    static func tail(tip: Bool, side: Int) -> CityVoxelStack {
        var s = Self()
        if tip {
            s.oval(-44, 10 * side, 9, 10, 6, 6, teal, scales: true)
            s.oval(-52, 12 * side, 11, 7, 5, 5, teal, scales: true)
            s.oval(-57, 12 * side, 14, 5, 4, 4, jade)
            s.oval(-60, 11 * side, 17, 3, 3, 4, jade)
            s.crystal(-43, 10 * side, 13, 8, rake: 4)
            s.crystal(-52, 12 * side, 14, 6, rake: 3)
        } else {
            s.oval(-18, side, 17, 15, 13, 13, deep, scales: true)
            s.oval(-29, 4 * side, 11, 13, 10, 9, teal, scales: true)
            s.oval(-37, 8 * side, 9, 9, 8, 7, teal, scales: true)
            s.oval(-32, 6 * side, 6, 11, 8, 4, 0xADA981)
            s.crystal(-27, 3 * side, 18, 14, rake: 8)
            s.crystal(-36, 7 * side, 14, 10, rake: 5)
        }
        return s.stack
    }

    static func leg() -> CityVoxelStack {
        var s = Self()
        s.oval(-2, 0, 21, 13, 11, 15, teal, scales: true)
        s.oval(1, 0, 12, 10, 9, 10, deep, scales: true)
        s.oval(6, 0, 5, 14, 10, 5, teal, scales: true)
        for lane in [-6, 0, 6] {
            let toe = lane == 0 ? 19 : 17
            s.oval(toe - 3, lane, 4, 6, 4, 4, deep)
            s.oval(toe + 2, lane, 3, 4, 2, 3, ivory, step: 1)
        }
        return s.stack
    }

    static func arm(side: Int, raised: Bool) -> CityVoxelStack {
        var s = Self()
        let lift = raised ? 10 : 0
        s.oval(0, 17 * side, 53, 8, 8, 9, teal, scales: true)
        s.oval(6, 23 * side, 49 + lift / 2, 9, 7, 7, teal, scales: true)
        s.oval(13, 27 * side, 49 + lift, 7, 6, 7, jade, scales: true)
        for finger in -1...1 {
            let tip = 53 + lift + (finger == 0 ? 2 : 0)
            let lane = (27 + finger * 4) * side
            s.oval(17, lane, tip - 2, 4, 3, 4, deep)
            s.oval(20, lane, tip, 3, 2, 3, ivory, step: 1)
        }
        return s.stack
    }

    static func skull(open: Bool) -> CityVoxelStack {
        var s = Self()
        s.oval(4, 0, 78, 20, 19, 18, teal, scales: true)
        s.oval(12, 0, 76, 16, 18, 13, teal, scales: true)
        s.crystal(-11, 0, 78, 15, rake: 12)
        s.crystal(-5, 0, 88, 13, rake: 8)
        s.crystal(4, 0, 93, 10, rake: 4)
        s.crystal(13, 0, 91, 7, rake: 3)
        let chin = open ? 58 : 66
        s.oval(21, 0, chin, 15, 14, 5, deep)
        s.oval(24, 0, open ? 66 : 70, 13, 14, open ? 8 : 3, open ? 0x562C40 : ink)
        if open {
            s.oval(29, 0, 62, 9, 11, 3, 0xEA8A7B)
            s.oval(32, 0, 65, 6, 7, 3, 0x6EF7FF, glow: 230)
        }
        s.oval(25, 0, 77, 15, 15, 7, jade)
        for side in [-1, 1] {
            // Dark eye sockets, butter sclera, glossy pupils, swept brows.
            s.oval(15, 16 * side, 85, 8, 5, 7, ink, step: 1)
            s.oval(16, 17 * side, 85, 6, 5, 6, ivory, step: 1, glow: 62)
            s.oval(19, 19 * side, 85, 4, 4, 5, ink, step: 1)
            if side > 0 {
                s.oval(20, 22, 87, 1, 1, 1, 0xFFFFFF, step: 1, glow: 255)
            }
            s.oval(11, 15 * side, 92, 7, 5, 3, jade)
            s.oval(17, 14 * side, 91, 5, 5, 2, teal)
            s.oval(33, 7 * side, 82, 5, 4, 3, teal, step: 1)
            s.oval(35, 7 * side, 84, 3, 2, 2, ink, step: 1)
            for j in 0..<(open ? 6 : 4) {
                let r = j < 3 ? 2 : 1
                s.stack.box(33 - r, 10 * side - r, 72 - j, r * 2, r * 2, 1, ivory, emission: 68)
            }
            if open { s.oval(33, 9 * side, 62, 2, 2, 3, ivory, step: 1) }
        }
        return s.stack
    }
}

extension CityRenderer {
    func gatherKaijuLights(into field: CityVoxelFrame, pose: CityWorldDirector.KaijuPose) {
        let rig = KaijuRig(pose, still: reduceMotion, night: field.sample.night)
        let cyan: UInt32 = 0x39E6FF
        field.emit(rig.crest, cyan, 8, rig.power)
        field.emit(rig.dorsal, cyan, 11, rig.power)
        field.emit(rig.tailLight, cyan, 7, rig.power * 0.84)
        if rig.beam > 0 {
            field.emit(rig.beamOrigin, 0x8AFAFF, 8, 1.65 * rig.power)
            field.emit(rig.beamTip, cyan, 12, 1.5 * rig.power * Float(rig.beam))
        }
    }

    func drawVoxelKaiju(context: inout GraphicsContext, pose: CityWorldDirector.KaijuPose,
                       hitSink: CitySceneHitSink? = nil, hit: CitySceneEntity? = nil) {
        guard let frame = voxelFrame else { return }
        let rig = KaijuRig(pose, still: reduceMotion, night: frame.sample.night)
        if let lighting = shadowLighting {
            @MainActor func shadow(_ target: inout GraphicsContext, layer: CityVoxelStack.ShadowLayer) {
                rig.forEachPart { key, model, position in
                    guard layer != .contact || key == "kaiju.leg" else { return }
                    let ground = KaijuRig.screen(SIMD3(position.x, position.y, 0))
                    let elevation = Int((CGFloat(position.z) * KaijuRig.density).rounded())
                    drawVoxelShadow(context: &target, key: key, at: ground, angle: model.angle,
                                    scale: model.scale, elevation: elevation, layer: layer) { model.stack }
                }
            }
            // Apply celestial opacity once to the union of all posed limbs.
            if lighting.shadowOpacity > 0 {
                var cast = context
                cast.opacity *= lighting.shadowOpacity
                cast.drawLayer { shadow(&$0, layer: .opaqueCast) }
            }
            shadow(&context, layer: .contact)
            return
        }
        let base = KaijuRig.screen(rig.world(0, 0, 0))
        rig.forEachPart { key, model, position in
            drawVoxel(context: &context, key: key, at: KaijuRig.screen(position), angle: model.angle,
                      surfaceZ: CGFloat(position.z), lightCenter: base, scale: model.scale,
                      hitSink: hitSink, hit: hit) { model.stack }
        }
        if rig.beam > 0 {
            let from = KaijuRig.screen(rig.beamOrigin), to = KaijuRig.screen(rig.beamTip)
            var glow = context
            glow.blendMode = .screen
            let phase = CGFloat(frame.time.truncatingRemainder(dividingBy: 1)) * 2 * .pi
            var core = Path(), sparks = Path()
            let dx = to.x - from.x, dy = to.y - from.y
            CityWeatherFX.drawAtomicBeam(context: &context, mouth: from, direction: CGVector(dx: dx, dy: dy),
                                         length: hypot(dx, dy), time: frame.time, intensity: Double(rig.beam))
            // Step along the beam's major axis so the ray stays a continuous
            // run of texels instead of a broken dotted line.
            let vertical = abs(dy) > abs(dx)
            let steps = max(1, Int(max(abs(dx), abs(dy)) / 1.25))
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = (from.x + t * dx).rounded(), y = (from.y + t * dy).rounded()
                let wave = sin(phase * 2 - t * 23)
                let width = 2 + wave.rounded()
                core.addRect(vertical ? CGRect(x: x - width, y: y - 1, width: width * 2 + 1, height: 3)
                                      : CGRect(x: x - 1, y: y - width, width: 3, height: width * 2 + 1))
                if i.isMultiple(of: 3) {
                    let offset = sin(phase + t * 47) * (5 + t * 5)
                    sparks.addRect(vertical ? CGRect(x: x + offset.rounded(), y: y, width: 2, height: 2)
                                            : CGRect(x: x, y: y + offset.rounded(), width: 2, height: 2))
                }
            }
            glow.fill(core, with: .color(Color(red: 0.54, green: 0.99, blue: 1)))
            glow.fill(sparks, with: .color(.cyan))
            if !reduceMotion {
                CityKaijuVignetteFX.drawSkySparks(context: &context, from: from, to: to, time: frame.time,
                                                 strength: Double(rig.beam))
            }
        }
    }
}

// MARK: - Golem & terrace

/// The guardian faces local +Y, a sixteenth-turn off the viewer. Dimensions are
/// in carving units: the relaxed, boulder-to-boulder span is 34 world units.
struct CityVoxelTitan {
    static let angle = 15
    static let scale = CityScale.titanScale
    static let resting = Self(wake: 0, load: 0, winking: false, date: .distantPast, reduceMotion: true)

    private static let library = CityVoxelActorModel.Library(capacity: 16)

    private var model: CityVoxelActorModel {
        Self.library.model(key) { .init(sculpt(), angle: Self.angle, scale: Self.scale) }
    }

    /// Fixed scene pivot: preserve the southern clearing through wake and wink.
    static func center(in bounds: CGRect, civicPlots: [CityPlot] = []) -> CGPoint {
        let pivot = CGPoint(x: bounds.maxX - 45, y: bounds.maxY - 32)
        guard !civicPlots.isEmpty else { return pivot }
        let footprint = resting.worldBox(at: pivot).footprint
            .union(CityVoxelGolemTerrace.deckFootprint(center: pivot))
        let dx = min(10, max(0, bounds.maxX - footprint.maxX - 3))
        let dyLimit = max(0, bounds.maxY - footprint.maxY - 3)
        var dy: CGFloat = 10
        for plot in civicPlots where footprint.maxX + dx > plot.x - 4 && footprint.minX + dx < plot.x + plot.w + 4 {
            dy = max(dy, plot.y + plot.d + 10 - footprint.minY)
        }
        return CGPoint(x: pivot.x + dx, y: pivot.y + min(dy, dyLimit))
    }

    func worldBox(at center: CGPoint, surfaceZ: CGFloat = 0) -> CityWorldBox {
        model.worldBox(at: center, z: surfaceZ)
    }

    func projectedBounds(at anchor: CGPoint) -> CGRect { model.projectedBounds(at: anchor) }

    private let rise: Int
    private let wave: Int
    private let wink: Bool
    private let lidStage: Int
    private let load: Float
    private var awake: Bool { lidStage > 0 }
    private var shoulder: Int { Self.shoulderZ(rise) }
    private var head: Int { 70 + rise * 9 }
    private var chinY: Int { 25 - rise * 2 }
    private var core: Int { 30 + rise * 6 }
    private var glow: UInt8 { UInt8(54 + rise * 42 + lidStage * 4) }
    private var rune: UInt32 { awake ? 0x63E5DD : 0xD08B51 }

    // Only these distinct joint poses enter the shared geometry and shadow caches.
    init(wake: Double, load: Double, winking: Bool, date: Date, reduceMotion: Bool) {
        rise = Self.pose(wake, winking)
        wink = winking
        lidStage = winking ? 4 : Int(ceil(CityTitanGaze.eyelidOpenness(wake: wake) * 4))
        self.load = Float(load)
        if rise == 4 && !reduceMotion {
            let beat = Int(date.timeIntervalSinceReferenceDate * 3) & 7
            wave = beat == 1 || beat == 3 ? -1 : beat == 2 ? 1 : 0
        } else {
            wave = 0
        }
    }

    private static func pose(_ wake: Double, _ winking: Bool) -> Int {
        winking ? 4 : min(4, max(0, Int((wake * 4).rounded())))
    }
    var key: String { "titan.\(rise).\(wave).\(lidStage).\(wink)" }

    private static func turned(_ position: SIMD3<Int>) -> SIMD3<Float> {
        CityVoxelStack.rotated(SIMD3<Float>(position), angle: angle)
    }

    private static func point(_ position: SIMD3<Int>, at anchor: CGPoint) -> CGPoint {
        CityVoxelActorModel.projected(turned(position), scale: scale, at: anchor)
    }

    private func eye(_ side: Int) -> SIMD3<Int> { SIMD3(-8 + side * 9, chinY + 4, head) }
    private var heartSocket: SIMD3<Int> { SIMD3(12, 17, core + 2) }
    private static func shoulderZ(_ rise: Int) -> Int { 56 + rise * 7 }
    private static func spruceRoot(_ rise: Int) -> SIMD3<Int> { SIMD3(48, -21, shoulderZ(rise) + 18) }

    func headSocket(at anchor: CGPoint) -> CGPoint {
        Self.point(SIMD3(-8, chinY - 17, head + 29), at: anchor)
    }

    static func shoulderCanopy(at anchor: CGPoint, wake: Double, winking: Bool) -> CGPoint {
        point(spruceRoot(pose(wake, winking)) &+ SIMD3(3, 0, 45), at: anchor)
    }

    static func shoulderPerches(at anchor: CGPoint, wake: Double, winking: Bool) -> [CGPoint] {
        let shoulder = shoulderZ(pose(wake, winking))
        return [point(SIMD3(-42, -14, shoulder + 19), at: anchor),
                point(SIMD3(36, -9, shoulder + 17), at: anchor)]
    }

    func drawPupils(context: inout GraphicsContext, at anchor: CGPoint, target: CGPoint?,
                    wake: Double, reduceMotion: Bool) {
        guard awake else { return }
        for side in [-1, 1] where side > 0 || !wink {
            let center = Self.point(eye(side) &+ SIMD3(0, 0, 1), at: anchor)
            let shift = CityTitanGaze.pupilOffset(from: center, toward: target, wake: wake, reduceMotion: reduceMotion)
            let iris = CGRect(x: center.x + shift.x - 0.85, y: center.y + shift.y - 0.65,
                              width: 1.7, height: 0.65 + 0.23 * CGFloat(lidStage))
            context.fill(Path(iris), with: .color(Color(red: 0.25, green: 0.16, blue: 0.17)))
            context.fill(Path(CGRect(x: iris.minX, y: iris.minY, width: 0.6, height: 0.6)),
                         with: .color(Color(red: 1, green: 0.95, blue: 0.73)))
        }
    }

    var lights: [CityPixelLight] {
        func light(_ p: SIMD3<Int>, _ color: UInt32, _ radius: Float, _ power: Float) -> CityPixelLight {
            CityPixelLight(position: Self.turned(p), color: color, radius: radius, intensity: power)
        }
        let heart = light(heartSocket &+ SIMD3(0, 6, 0), rune, 20 + 7 * load, 0.18 + 0.80 * load)
        guard awake else { return [heart] }
        let eyePower = wink ? 1 : (0.20 + 0.72 * load) * Float(lidStage) / 4
        let offset = SIMD3<Int>(0, 3, 2)
        let near = light(eye(1) &+ offset, 0xFFAC42, 15, eyePower)
        if wink { return [heart, near] }
        return [heart, near, light(eye(-1) &+ offset, 0xFFAC42, 14, 0.85 * eyePower)]
    }

    func stack() -> CityVoxelStack { model.stack }

    private func sculpt() -> CityVoxelStack {
        var carving = Carving()
        body(&carving)
        arms(&carving)
        face(&carving)
        return carving.stack
    }

    private func body(_ c: inout Carving) {
        // Talus at the base, and two folded legs. The near knee uncoils as
        // he stands; the opposite heel lifts and lands on the wave's downbeat.
        for side in [-1, 1] {
            for (x, y, r) in [(47, -32, 17), (61, -21, 13), (70, -9, 8), (75, 1, 5), (62, 14, 6)] {
                c.rock(side * x, y, r - 1, r, r - 1, r, 0x747685)
            }
            let stomp = side < 0 && wave == -1 ? 7 : 0
            let leg = side * 32
            c.rock(leg, -24, 21 + rise * 3, 22, 21, 20 + rise * 3, 0x626577)
            c.rock(leg, -6, 19 + rise * 2 + stomp, 18, 17, 17, 0x878896)
            c.rock(leg, 4, 10 + stomp, 17, 19, 10, 0x717582)
            for toe in -1...1 {
                c.rock(leg + toe * 10, 20 - abs(toe) * 2, 6 + stomp, 5, 9, 6, 0x9695A0)
            }
        }
        c.rock(-2, -22, 26 + rise * 4, 41, 26, 25 + rise * 3, 0x575C70)
        c.rock(-3, -26, shoulder - 1, 47, 27, 28, 0x777A8A)
        for side in [-1, 1] {
            c.rock(side * 21, -24, shoulder + 6, 22, 24, 23, 0x93939E, moss: 14)
            c.rock(side * 22, -6, core + 9, 20, 19, 18, 0x898A99)
            c.lichen(side * 27, 13, core + 7)
        }
        c.rock(-3, -28, shoulder + 15, 15, 22, 17, 0x858695)
        c.rock(10, 7, core, 13, 9, 13, 0x63667A)
        // Dark intaglio border around a stepped, light-filled heart.
        let heart = heartSocket
        for (row, width) in [2, 4, 6, 8, 8, 6].enumerated() {
            let z = heart.z - 9 + row * 2
            c.stack.box(heart.x - width - 1, heart.y - 3, z - 1, 2 * width + 2, 3, 4, 0x383748, material: .slate)
            let notch = max(0, row - 3)
            for x in [heart.x - width, heart.x + notch] {
                c.stack.box(x, heart.y, z, width - notch, 1, 2, rune, material: .glass, emission: glow)
            }
        }
        c.stack.box(heart.x + 2, heart.y + 1, heart.z - 2, 3, 1, 3, awake ? 0xDAFFF1 : 0xFFD184, emission: glow)
    }

    private func arms(_ c: inout Carving) {
        for side in [-1, 1] {
            let waving = side < 0 && rise >= 3
            let elbowX = side * (waving ? 67 : 56)
            let elbowZ = waving ? shoulder - 28 : 17 + rise * 2
            let upperZ = (shoulder + elbowZ) / 2
            let shoulderX = side * 46
            c.rock(shoulderX, -18, shoulder, 20, 19, 20, 0x9395A1, moss: 17)
            c.lichen(shoulderX - 4, 1, shoulder + 2)
            if side > 0 {
                let root = Self.spruceRoot(rise)
                c.spruce(root.x, root.y, root.z)
            }
            let armX = (shoulderX + elbowX) / 2
            c.rock(armX, -9, upperZ, 14, 15, upperZ - elbowZ + 6, 0x5B5F71)
            for rib in -1...1 {
                c.rock(armX + rib * 9, -3 + abs(rib) * 2, upperZ, 6, 9, upperZ - elbowZ + 2 - abs(rib) * 2, 0x848694)
            }
            c.rock(elbowX, 2, elbowZ, 15, 15, 15, 0x7E808F)
            if waving {
                waveHand(&c, elbowX, elbowZ)
            } else {
                // Two massive forearms fold in toward one another. The nearer
                // hand extends toward the viewer, the far one lies across it.
                let y = side < 0 ? 19 : 27
                c.rock(side * 47, 12, 15 + rise, 17, 15, 14, 0x848898, moss: 12)
                c.rock(side * 40, y - 4, 14, 13, 14, 13, 0x9797A4, moss: 8)
                // A narrow dark carpal joint separates the forearm from the
                // much lighter palm. Fingers curl around a recessed stone core.
                c.rock(side * 31, y, 12, 7, 14, 12, 0x45495E)
                c.rock(side * 24, y + 3, 11, 10, 14, 11, 0xA5A4B1)
                let near = side > 0
                let handX = near ? 19 : -14, handY = near ? y + 12 : y + 5
                c.rock(handX, handY, 9, near ? 14 : 7, near ? 7 : 14, 9, 0x404257)
                for finger in -1...1 {
                    let x = handX + (near ? 9 : -2) * finger
                    let fy = handY + (near ? -2 : 9) * finger
                    let tipX = x + (near ? -3 : 6), tipY = fy + (near ? 6 : 3)
                    c.rock(x, fy, 12, near ? 4 : 6, near ? 6 : 4, 6, 0x9798A9)
                    c.rock((x + tipX) / 2, (fy + tipY) / 2, 8, 5, 5, 6, 0x47495F)
                    c.rock(tipX, tipY, 6, 4, 4, 6, 0xA1A0AD)
                }
                c.rock(near ? 11 : -19, near ? y + 3 : y - 8, 11, 6, 4, 6, 0x888A9A)
            }
        }
    }

    private func waveHand(_ c: inout Carving, _ x: Int, _ z: Int) {
        let palmX = x - 6 + 8 * wave
        let palmZ = z + (rise == 3 ? 22 : 39)
        let palmY = rise == 3 ? 24 : 12
        c.rock((x + palmX) / 2, palmY / 2, (z + palmZ) / 2, 12, 12, 18, 0x8B8C9C)
        c.rock(palmX, palmY, palmZ - 10, 12, 8, 6, 0x555A70)
        c.rock(palmX, palmY, palmZ, 14, 8, 12, 0x9D9EAB)
        for finger in -1...1 {
            let fx = palmX + finger * 9
            c.rock(fx, palmY, palmZ + 13, 4, 6, 7, 0x848797)
            c.rock(fx + wave * 2, palmY + 1, palmZ + 22 - abs(finger) * 3, 4, 5, 6, 0xABABB5)
        }
        c.rock(palmX + 14, palmY + 3, palmZ + 1, 6, 5, 7, 0x8A8D9F)
        c.glyph(palmX, palmY + 8, palmZ, rune, glow)
    }

    private func face(_ c: inout Carving) {
        let x = -8, y = chinY, z = head
        c.rock(x, y - 21, z - 1, 23, 21, 28, 0x585B70)
        c.rock(x, y - 17, z + 4, 21, 17, 24, 0xA4A4AE, moss: 9, patchOffset: (-7, 6))
        c.rock(x, y - 11, z - 16, 18, 11, 12, 0x63667C)
        c.rock(x, y - 6, z - 22, 16, 9, 8, 0xA3A1AC)
        c.rock(x, y - 5, z - 10, 13, 7, 8, 0x9295A5)
        for side in [-1, 1] {
            let socket = eye(side)
            let eye = socket.x
            c.rock(x + side * 21, y - 14, z - 2, 4, 6, 8, 0x797C8E)
            c.rock(x + side * 12, y - 5, z - 9, 7, 7, 8, 0x9395A3)
            let closed = !awake || (side < 0 && wink)
            let brow = z + (closed ? 6 : 9)
            c.rock(eye, y - 1, brow - 1, 8, 5, 4, 0x555668)
            c.rock(eye, y, brow, 8, 5, 3, 0xB2AFB8)
            if closed {
                c.rock(eye, y - 1, z - 1, 6, 4, 4, 0x77788B)
                c.stack.box(eye - 5, y + 1, z - 2, 10, 3, 2, 0x38384D, material: .slate)
                c.stack.box(eye - 3, y + 2, z - 3, 6, 2, 1, 0x484A5C)
                c.stack.box(eye - 3, y + 3, z - 2, 6, 1, 1, 0xAD784F, emission: 35)
            } else {
                c.rock(eye, y, z + 1, 6, 3, 5, 0x3E394A)
                c.stack.box(eye - 4, socket.y - 1, socket.z, 8, 1, lidStage, 0xF5A036, emission: glow)
                c.stack.box(eye - 3, socket.y, socket.z, 6, 1, lidStage, 0xFFCA55, emission: glow)
            }
            // Corners of the broad smile curve up into the cheeks.
            c.stack.box(x + side * 11 - 2, y - 2, z - 16, 4, 5, 2, 0x434152)
            c.stack.box(x + side * 13 - 1, y - 3, z - 14, 2, 5, 2, 0x434152)
        }
        c.stack.box(x - 10, y - 1, z - 17, 20, 4, 2, 0x3F3B50)
        // Hewn bridge with a lit centre plane and a deep undercut at the tip.
        c.rock(x, y + 1, z - 2, 5, 6, 13, 0x777A8D)
        c.stack.box(x - 3, y + 3, z - 10, 6, 5, 17, 0xAAA9B5, material: .stone, normal: SIMD3(0, 1, 0.26))
        c.stack.box(x - 3, y + 5, z - 12, 6, 3, 2, 0x535569, material: .stone)
        c.rock(x, y + 5, z - 9, 4, 4, 3, 0xB0ADB4)
        c.glyph(x, y - 1, z + 15, rune, awake ? 155 : 30)
        // Weathered seam on the near temple and tiny quartz inclusions.
        for i in 0..<4 {
            c.stack.box(x + 13 + i, y - 5, z + 13 - 2 * i, 1, 4, 2, 0x717284, material: .stone)
        }
        c.stack.box(x + 10, y + 2, z - 7, 3, 1, 1, 0xC0B9B8, material: .stone)
        c.stack.box(x + 14, y + 2, z - 6, 1, 1, 1, 0xCAC2BB, material: .stone)
    }

    private struct Carving {
        var stack = CityVoxelStack()

        // Sample vertical chords through a slightly skewed superellipsoid.
        // The normal follows the stone, not the staircase of the voxel grid;
        // only the exposed rim needs a second, shadow-facing lower facet.
        mutating func rock(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int,
                           _ color: UInt32, moss: Int = 0, patchOffset: (Int, Int)? = nil) {
            let seed = abs(x * 53 + rx * 109 + ry * 43 + rz * 17)
            let skew = Float(seed % 11 - 5) * 0.018
            let nx = min(13, 3 + rx / 2), ny = min(13, 3 + ry / 2)
            let centerX = x + (patchOffset?.0 ?? (seed % 7 - 3))
            let centerY = y + (patchOffset?.1 ?? (seed % 5))
            let bloomX = seed % nx
            for i in 0..<nx {
                let x0 = x - rx + 2 * rx * i / nx
                let x1 = x - rx + 2 * rx * (i + 1) / nx
                let u = Float(x0 + x1 - 2 * x) / Float(2 * rx)
                for j in 0..<ny {
                    let y0 = y - ry + 2 * ry * j / ny
                    let y1 = y - ry + 2 * ry * (j + 1) / ny
                    let v = Float(y0 + y1 - 2 * y) / Float(2 * ry) + u * skew
                    let hash = (seed + i * 137 + j * 71 + i * j * 47) % 997
                    let rough = Float(hash % 13 - 6) * 0.006
                    let radial = u * u + v * v - 0.48 * u * u * v * v + rough
                    guard radial < 1 else { continue }
                    let height = (1 - radial).squareRoot()
                    let extent = max(1, Int((height * Float(rz)).rounded()))
                    let top = z + extent, base = max(0, z - extent)
                    let w = x1 - x0, d = y1 - y0
                    let mid = radial > 0.62 && v > -0.2 ? z : base
                    let facet = SIMD3<Float>(u, v, max(0.08, height - 0.28 * radial))
                    let delta = (hash % 5 - 2) * 3
                    let tint = UInt32(Int(color) + delta * 0x010101)
                    if mid > base {
                        stack.box(x0, y0, base, w, d, mid - base, tint, material: .stone,
                                  normal: SIMD3(u, v, -0.48), ao: 66)
                    }
                    stack.box(x0, y0, mid, w, d, top - mid, tint, material: .stone,
                              normal: facet, ao: radial > 0.88 ? 34 : 0)
                    let dx = (x0 + x1) / 2 - centerX, dy = (y0 + y1) / 2 - centerY
                    let reach = moss + hash % 7 - 3
                    if moss > 0 && dx * dx + dy * dy < reach * reach {
                        let fringe = hash % 4 + Int(radial * 6)
                        let green: UInt32 = hash % 3 == 0 ? 0x8CA45D : hash % 3 == 1 ? 0x769451 : 0x677F48
                        stack.box(x0, y0, top - fringe, w, d, fringe + 1, green, material: .foliage, normal: facet)
                        if moss >= 12 && (i + bloomX) % 3 == 0 && j == ny / 2 + hash % 3 {
                            flower(x0 + w / 2, y0 + d / 2, top + 1, hash)
                        } else if hash % 13 == 0 {
                            fern(x0, y0, top + 1)
                        }
                    } else if rx >= 10 && hash % 11 == 0 {
                        let grain: UInt32 = hash.isMultiple(of: 2) ? 0x787B8C : 0xBAB7B8
                        stack.box(x0, y0, top, min(2, w), 1, 1, grain, material: .stone, normal: facet)
                    }
                }
            }
        }

        mutating func glyph(_ x: Int, _ y: Int, _ z: Int, _ color: UInt32, _ glow: UInt8) {
            for i in -2...2 {
                let d = 2 - abs(i)
                stack.box(x - d - 1, y - 5, z + i * 2, d * 2 + 3, 6, 2, 0x525469, material: .slate)
                stack.box(x - d, y + 1, z + i * 2, 1, 1, 2, color, emission: glow)
                if d > 0 { stack.box(x + d, y + 1, z + i * 2, 1, 1, 2, color, emission: glow) }
            }
        }

        mutating func lichen(_ x: Int, _ y: Int, _ z: Int) {
            for (dx, dz, w, h) in [(-5, -4, 3, 2), (-3, -2, 5, 3), (0, 1, 4, 3), (3, 4, 2, 3), (-1, 5, 1, 1), (4, -1, 2, 2)] {
                stack.box(x + dx, y - 3, z + dz, w, 4, h, 0x6C8256, material: .foliage)
                stack.box(x + dx, y + 1, z + dz + h - 1, max(1, w - 1), 1, 1, 0x98A86B, material: .foliage)
            }
        }

        mutating func flower(_ x: Int, _ y: Int, _ z: Int, _ seed: Int) {
            let h = 2 + seed % 4
            let petal: UInt32 = seed % 5 < 2 ? 0xFF91A0 : 0xFFD458
            let r = 1 + seed % 2
            stack.box(x, y, z, 1, 1, h, 0x587239, material: .foliage)
            stack.box(x - r, y, z + h, r * 2 + 1, 1, 1, petal, emission: 47)
            stack.box(x, y - 1, z + h - 1, 1, 2, 3, petal, emission: 47)
            stack.box(x, y + 1, z + h, 1, 1, 1, 0xFFF2A6, emission: 95)
        }

        mutating func fern(_ x: Int, _ y: Int, _ z: Int) {
            for i in 0..<3 {
                stack.box(x - 2 - i, y + i, z + 2 * i, 5 - i, 2, 2, 0x598454, material: .foliage)
                stack.box(x - i, y + i - 1, z + 1 + 2 * i, 1, 4, 1, 0xA4BC5E, material: .foliage)
            }
        }

        mutating func spruce(_ x: Int, _ y: Int, _ z: Int) {
            stack.box(x - 2, y - 2, z, 5, 5, 34, 0x77513D, material: .wood)
            for i in 0..<3 {
                stack.box(x - 6 + i, y - 1, z + i * 2, 13 - i * 3, 3, 2, 0x8E6445, material: .wood)
                stack.box(x - 1, y - 5 + i, z + i * 2, 3, 12 - i * 3, 2, 0x694C3D, material: .wood)
            }
            for tier in 0..<4 {
                let base = z + 11 + tier * 9
                let radius = 14 - tier * 3
                for step in 0..<5 {
                    let r = max(1, radius * (5 - step) / 5)
                    let cx = x + tier + step / 2
                    let color: UInt32 = step == 0 ? 0x2F5348 : step < 3 ? 0x46745B : 0x638D5D
                    stack.box(cx - r, y - r / 2, base + step * 3, r * 2, r + 1, 3, color, material: .foliage)
                    stack.box(cx - r / 2, y - r, base + step * 3, r + 1, r * 2, 3, color, material: .foliage)
                }
                for i in -2...2 {
                    let dx = i * radius / 3
                    let dy = radius - abs(dx) / 2
                    stack.box(x + tier + dx - 2, y + dy - 4, base - abs(i) - 1, 4, 5, 5, 0x3A654E, material: .foliage)
                    stack.box(x + tier + dx - 1, y + dy - 4, base + 3, 3, 4, 2, 0x70965C, material: .foliage)
                }
            }
        }
    }
}

extension CityRenderer {
    func drawVoxelTitan(context: inout GraphicsContext, titan: CityVoxelTitan, at anchor: CGPoint,
                        surfaceZ: CGFloat, wake: Double, gazeTarget: CGPoint?,
                        hitSink: CitySceneHitSink? = nil, hit: CitySceneEntity? = nil) {
        drawVoxel(context: &context, key: titan.key, at: anchor, angle: CityVoxelTitan.angle,
                  surfaceZ: surfaceZ, scale: CityVoxelTitan.scale, extraLights: titan.lights,
                  hitSink: hitSink, hit: hit) { titan.stack() }
        titan.drawPupils(context: &context, at: anchor, target: gazeTarget, wake: wake, reduceMotion: reduceMotion)
    }
}

// MARK: - Runestone terrace


/// The guardian's low stone dais and the props planted into its top plane.
/// Positions are world offsets from the same pivot used by the guardian.
enum CityVoxelGolemTerrace {
    static let deckScale: CGFloat = 4
    static let deckZ = CityScale.world(4) * deckScale
    // Cut stone and vegetation use nested subdivisions of the paving grid.
    static let detailScale = deckScale / 2
    static let flowerScale = deckScale / 6
    static let flowerHeight = CityScale.world(18) * flowerScale
    static let riseStages = 6
    static let receiverID = "golem.terrace"
    private static let deckCuts = [32, 13, 5, 0, 0, 5, 13, 32]
    private static let deckHalfWidth = 135
    private static let courseDepth = 30
    private static let courses = deckCuts.enumerated().map { row, cut in
        (edge: deckHalfWidth - cut, y: (row - deckCuts.count / 2) * courseDepth)
    }
    private static let podium = CityVoxelActorModel(sculptDeck(), scale: deckScale)

    static func deckFootprint(center: CGPoint) -> CGRect { podium.worldBox(at: center).footprint }

    @MainActor
    static func deckSurface(center: CGPoint) -> Path {
        var surface = Path()
        let pitch = deckScale / CityScale.groundTexelsPerWorldUnit
        for course in courses {
            let x = CGFloat(course.edge) * pitch
            surface.addPath(CityRenderer.surfacePath(x: center.x - x, y: center.y + CGFloat(course.y) * pitch,
                                                     w: 2 * x, d: CGFloat(courseDepth) * pitch, z: deckZ))
        }
        return surface
    }

    static let stones = [
        CGPoint(x: -13.0, y: 3.0), CGPoint(x: -9.8, y: 10.0),
        CGPoint(x: -1.4, y: 11.9), CGPoint(x: 8.1, y: 10.1), CGPoint(x: 13.2, y: 3.5),
    ]
    static let beds = [
        CGPoint(x: -12.6, y: -2.6), CGPoint(x: -11.2, y: 6.3), CGPoint(x: -8.0, y: 10.6),
        CGPoint(x: -5.0, y: 11.7), CGPoint(x: 1.2, y: 11.3), CGPoint(x: 4.3, y: 11.5),
        CGPoint(x: 8.9, y: 9.9), CGPoint(x: 11.3, y: 6.9), CGPoint(x: 13.1, y: 0.8),
    ]
    private static let stoneHeights = [43, 39, 47, 42, 45]
    private static let cuts: [[UInt8]] = [
        [0b00100, 0b01110, 0b10101, 0b00100, 0b00100],
        [0b01010, 0b01010, 0b01110, 0b00100, 0b01110],
        [0b00100, 0b01010, 0b10001, 0b01010, 0b00100],
        [0b01100, 0b00110, 0b01100, 0b00110, 0b00100],
        [0b10001, 0b01010, 0b00100, 0b01010, 0b10001],
    ]

    static func exposedHeight(stone: Int, stage: Int) -> Int {
        stoneHeights[stone] * stage / riseStages
    }

    /// Stagger the rise of neighboring stones. An inactive or just-triggered
    /// defense has no geometry, and a settled defense shares fixed cache keys.
    static func stage(stone: Int, rise: Double) -> Int {
        let u = min(1, max(0, (rise - Double(stone) * 0.055) / 0.70))
        return Int((1 - (1 - u) * (1 - u)) * Double(riseStages))
    }

    static func runestone(stone: Int, stage: Int) -> CityVoxelStack {
        let height = stoneHeights[stone]
        let buried = height - exposedHeight(stone: stone, stage: stage)
        var s = CityVoxelStack()
        // Clip each slice against the terrace before lighting and shadowing.
        // The buried part cannot flash over the paving or cast a long shadow.
        func slice(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                   material: CityVoxelMaterial = .stone, emission: UInt8 = 0) {
            let base = max(z, buried)
            s.box(x, y, base - buried, w, d, z + h - base, color, material: material, emission: emission)
        }
        let lean = stone % 3 - 1
        let side: UInt32 = stone.isMultiple(of: 2) ? 0x777D84 : 0x7D787F
        slice(-15, -10, 0, 31, 21, 7, 0x666C74)
        slice(-17, -8, 3, 32, 17, 5, 0x82838C)
        slice(-15, -9, 7, 30, 15, height - 14, side)
        slice(-13 + lean, -8, height - 10, 28, 17, 6, 0x95979D)
        slice(-11 + 2 * lean, -7, height - 6, 23, 14, 5, 0xA4A29F)
        slice(-8 + 2 * lean, -5, height - 2, 16, 11, 2, 0xA9A9A2)
        // The front is dressed stone except where a cut exposes the inset
        // mineral. Each 5x5 cell is either face stone or an actual recess.
        slice(-15, 6, 7, 30, 3, 6, 0x91939A)
        slice(-15, 6, 13, 3, 3, 23, 0x85888E)
        slice(13, 6, 13, 2, 3, 23, 0x777C85)
        slice(-12, 6, 33, 25, 3, 3, 0x92969A)
        let pattern = cuts[stone]
        for row in 0..<5 {
            for col in 0..<5 {
                let x = -12 + 5 * col, z = 13 + 4 * (4 - row)
                if pattern[row] & (1 << col) != 0 {
                    slice(x, 6, z, 5, 1, 4, 0x4E645D)
                    slice(x, 7, z + 1, 5, 1, 3, stone.isMultiple(of: 2) ? 0xA9D6A2 : 0x97C9B3, emission: 115)
                } else {
                    let tone: UInt32 = (row + col + stone).isMultiple(of: 4) ? 0x8A8C91 : 0x858990
                    slice(x, 6, z, 5, 3, 4, tone)
                }
            }
        }
        // Broad moss pads on the shoulders and a ragged tongue down one side.
        let mossX = -10 + (stone % 3) * 3
        slice(mossX, -5, height - 3, 14, 12, 3, 0x698856, material: .foliage)
        slice(mossX + 3, -4, height - 2, 11, 8, 2, 0x86A265, material: .foliage)
        slice(-17, -6 + stone % 3, height - 13, 5, 10, 6, 0x5C7852, material: .foliage)
        slice(-16, -4, 7, 4, 8, 5, 0x6F8555, material: .foliage)
        return s
    }

    static func deck() -> CityVoxelStack { podium.stack }

    private static func sculptDeck() -> CityVoxelStack {
        var s = CityVoxelStack()
        for (row, course) in courses.enumerated() {
            let (edge, y) = course
            s.box(-edge, y, 0, edge * 2, courseDepth, 2, 0x555865, material: .stone)
            let first = -edge + 1
            var x = first
            while x < edge - 2 {
                let w = min(edge - x - 1, 16 + abs(x * 7 + row * 19) % 19)
                let hash = abs(x * 31 + row * 17)
                let tone = UInt32(0x797E80 + 0x030303 * (hash % 7))
                let exposed = row == 0 || row == courses.count - 1 || x == first || x + w + 2 >= edge
                s.box(x, y + 1, 2, w, 28, 2, tone, material: .stone)
                if exposed, hash % 4 < 2 {
                    s.box(x + w / 4, y + 4 + hash % 12, 3, max(3, w / 2), 9, 1,
                          hash.isMultiple(of: 2) ? 0x74835D : 0x667A59, material: .foliage)
                }
                x += w + 2
            }
        }
        return s
    }

    static func flowers(variant: Int, stage: Int) -> CityVoxelStack {
        let petals: UInt32 = switch variant {
        case 0: 0xEAB04F
        case 1: 0xD97CAB
        default: 0xEDE1B7
        }
        var s = CityVoxelStack()
        for (index, offset) in [(-8, -3), (0, 4), (8, -5)].enumerated() {
            let (x, y) = offset
            let z = 5 + (index * 7 + variant * 4) % 8 + stage
            s.box(x - 1, y - 1, 0, 3, 3, z, 0x557E4D, material: .foliage)
            s.box(x - 4, y - 2, 4, 7, 4, 2, 0x719357, material: .foliage)
            s.box(x - 3, y - 3, z, 6, 6, 3, petals, emission: 22)
            if stage > 0 {
                let spread = 5 + stage
                s.box(x - spread, y - 3, z + 1, spread * 2, 6, 2, petals, emission: 22)
                s.box(x - 3, y - spread, z + 1, 6, spread * 2, 2, petals, emission: 22)
                s.box(x - 2, y - 2, z + 2, 4, 4, 2, 0xF9D578, emission: 50)
            }
        }
        return s
    }

    static func shard(variant: Int) -> CityVoxelStack {
        let notch = variant * 2
        var s = CityVoxelStack()
        s.box(-3, -3, 0, 7, 6, 2, 0x535B66, material: .stone)
        s.box(-7, -4, 2, 14, 9, 5 + notch, 0x8C9196, material: .stone)
        s.box(-5 + notch, -4, 7 + notch, 10, 8, 3, 0xA1A19F, material: .stone)
        s.box(-6 + notch, -3, 8 + notch, 8, 7, 3, 0x759359, material: .foliage)
        s.box(-7 + notch, -1, 5 + notch, 4, 6, 4, 0x577451, material: .foliage)
        return s
    }
}

enum CityTitanGaze {
    static func eyelidOpenness(wake: Double) -> Double {
        min(1, max(0, wake * 2))
    }

    static func pupilOffset(from eyes: CGPoint, toward target: CGPoint?, wake: Double,
                            reduceMotion: Bool) -> CGPoint {
        guard !reduceMotion, let target else { return .zero }
        let openness = eyelidOpenness(wake: wake)
        return CGPoint(x: 1.1 * openness * min(1, max(-1, (target.x - eyes.x) / 32)),
                       y: 0.45 * openness * min(1, max(-1, (target.y - eyes.y) / 32)))
    }

    static func target(hover: CGPoint?, busyCPU: CGPoint?, ufo: CityWorldDirector.UFOEvent,
                       kaiju: CityWorldDirector.KaijuPose, seconds: Double) -> CGPoint {
        if let hover { return hover }
        let monster = IsoProjection.project(kaiju.x, kaiju.y, 12)
        if kaiju.state == .roarSalute { return monster }
        if ufo.beam > 0.72 { return ufo.projectedCenter }
        if let busyCPU { return IsoProjection.project(busyCPU.x, busyCPU.y, CivicArchetype.slabHeight) }
        return CityWorldDirector.positiveRemainder(seconds, 12) < 7 ? ufo.projectedCenter : monster
    }

}

// MARK: - Aerial landmarks

/// Aerial landmark stacks are authored at half scale, then stamped at scale 2
/// so the shared lighting pass normalizes their rim ink to city texels.
enum CityVoxelAerial {
    static let scale: CGFloat = 2
    static let ufoRadius = 108
    static let ufoKeel = -80
    static let ufoCrown = 86
    static let ufoBeaconZ = 9
    static let balloonBurnerZ = 35
    private static let balloonMouthZ = 54
    private static let cyan: UInt32 = 0x58E8F2
    private static let amber: UInt32 = 0xFFA94C
    private static let beaconPulses: [UInt8] = [255, 211, 155, 105, 140, 193]
    static let ufoSockets = (0..<16).map { index in
        let heading = Double(index) * .pi / 8
        return SIMD2(Int((103 * cos(heading)).rounded()), Int((103 * sin(heading)).rounded()))
    }

    static func world(_ texels: Int) -> CGFloat { CityScale.world(texels) * scale }

    private static let hullModel = CityVoxelActorModel(sculptHull(), scale: scale)
    private static let canopyModel = CityVoxelActorModel(sculptCanopy(), scale: scale)
    private static let balloonModels = CityVoxelActorModel.Library(capacity: 4)

    static let ufoFootprintRadius: CGFloat = {
        let footprint = hullModel.worldBox(at: .zero).footprint
        return max(footprint.width, footprint.height) / 2
    }()

    static func ufoBox(_ event: CityWorldDirector.UFOEvent) -> CityWorldBox {
        let center = CGPoint(x: event.x, y: event.y)
        return hullModel.worldBox(at: center, z: event.altitude)
            .union(canopyModel.worldBox(at: center, z: event.altitude))
    }

    static func ufoProjectedBounds(_ event: CityWorldDirector.UFOEvent) -> CGRect {
        hullModel.projectedBounds(at: event.projectedCenter).union(canopyModel.projectedBounds(at: event.projectedCenter))
    }

    static func balloonBox(x: CGFloat, y: CGFloat, altitude: CGFloat, frame: Int) -> CityWorldBox {
        balloonModel(frame).worldBox(at: CGPoint(x: x, y: y), z: altitude)
    }

    static func balloonProjectedBounds(at anchor: CGPoint, frame: Int) -> CGRect {
        balloonModel(frame).projectedBounds(at: anchor)
    }

    private static func balloonModel(_ frame: Int) -> CityVoxelActorModel {
        balloonModels.model("\(frame)") { .init(sculptBalloon(frame: frame), scale: scale) }
    }

    static func ufoFrame(at date: Date, reduceMotion: Bool) -> Int {
        guard !reduceMotion else { return 0 }
        let phase = CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate * 6, Double(beaconPulses.count))
        return Int(phase)
    }

    /// The chase gives neighboring cyan and amber sockets different peaks.
    static func beaconPulse(_ index: Int, frame: Int) -> UInt8 {
        beaconPulses[(index + frame) % beaconPulses.count]
    }

    static func beaconColor(_ index: Int) -> UInt32 { index.isMultiple(of: 2) ? cyan : amber }

    static func ufoBeaconLight(for event: CityWorldDirector.UFOEvent, frame: Int) -> CityPixelLight? {
        // During a sortie the rim drops into range of roofs and the ground.
        // Fade the pooled spill back out as the saucer climbs to patrol height.
        let hover = 1 - CityWorldPolicy.smoothstep(16, 20, Double(event.altitude))
        guard hover > 0 else { return nil }
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        let pulse = Float(beaconPulse(0, frame: frame)) / 255
        return CityPixelLight(position: SIMD3(Float(event.x), Float(event.y), Float(event.altitude)) * density,
                              color: beaconColor(frame), radius: 23 * density,
                              intensity: Float(hover) * (1.12 + 0.46 * pulse))
    }

    /// A shallow silver crown and a deeper, dark ellipsoidal belly meet
    /// at the narrow equator. Column normals follow the lens rather than
    /// each texel stair, so the shading reads as one curved piece of alloy.
    static func ufoHull() -> CityVoxelStack { hullModel.stack }
    static func ufoCanopy() -> CityVoxelStack { canopyModel.stack }
    static func balloon(frame: Int) -> CityVoxelStack { balloonModel(frame).stack }

    private static func sculptHull() -> CityVoxelStack {
        var stack = CityVoxelStack(baseZ: ufoKeel - 2)
        disc(radius: ufoRadius, pitch: 4) { x, y, px, py, radiusSquared in
            let curve = (1 - radiusSquared).squareRoot()
            let top = 2 + Int((31 * (1 - radiusSquared)).rounded())
            let underside = -2 - Int((66 * curve).rounded())
            let brush: UInt32 = y.isMultiple(of: 12) ? 0xAEC2CF : 0xA3B7C6
            stack.box(x, y, 0, 4, 4, top, brush, material: .metal,
                      normal: SIMD3(px * 0.57, py * 0.57, 1))
            // Set the band on the bowl's visible lower shoulder; the lens
            // hides smaller radii when viewed from above.
            let intake = (0.82...0.91).contains(radiusSquared)
            let belly: UInt32 = intake ? 0x57CCDF : radiusSquared > 0.76 ? 0x434E65 : 0x38455C
            stack.box(x, y, underside, 4, 4, -underside, belly, material: .metal,
                      emission: intake ? 168 : 0, normal: SIMD3(px * 0.61, py * 0.61, -curve))
        }

        // The recessed vent ring leads to a smaller, glowing emitter lip.
        metalRing(&stack, radius: 23, z: ufoKeel, height: 5, 0x54BDD6, 0x78D7EA, emission: 217)
        metalRing(&stack, radius: 29, z: ufoKeel + 5, height: 9, 0x283145, 0x344054)
        metalRing(&stack, radius: 46, z: 29, height: 6, 0x466778, 0x55778B)
        // An instrument bar and two seats peek through the translucent tint.
        stack.box(8, 10, 35, 20, 4, 9, 0x344958, material: .metal)
        stack.box(9, 11, 44, 15, 2, 2, 0x94E5D9, material: .glass, emission: 155)
        for x in [-17, 1] {
            stack.box(x, -9, 35, 10, 9, 7, 0x405663)
            stack.box(x, -9, 42, 10, 3, 10, 0x4B7578)
        }
        return stack
    }

    /// The ring occupies its own cached stamp: a new lamp phase does not
    /// rasterize the curved body again.
    static func ufoBeacons(frame: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        for (i, socket) in ufoSockets.enumerated() {
            stack.box(socket.x - 4, socket.y - 4, 2, 8, 8, 5, 0x344158, material: .metal)
            stack.box(socket.x - 3, socket.y - 3, 5, 6, 6, 4, beaconColor(i),
                      material: .glass, emission: beaconPulse(i, frame: frame))
        }
        return stack
    }

    /// An almost hemispherical screen over the equipment, drawn separately
    /// so transmission and the retained specular streak can coexist.
    private static func sculptCanopy() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let sole = 35
        disc(radius: 43, pitch: 3) { x, y, px, py, radiusSquared in
            let curve = (1 - radiusSquared).squareRoot()
            let top = 3 + Int((Float(ufoCrown - sole - 3) * curve).rounded())
            let highlight = px < -0.32 && py > 0.06 && py < 0.24
            let glass: UInt32 = highlight ? 0xBDF4F4 : px + py > 0.38 ? 0x3FB3CA : 0x73DCE5
            stack.box(x, y, sole, 3, 3, top, glass, material: .glass,
                      emission: highlight ? 231 : 174, normal: SIMD3(px * 1.14, py * 1.14, curve))
        }
        return stack
    }

    private static func disc(radius: Int, pitch: Int,
                             _ visit: (Int, Int, Float, Float, Float) -> Void) {
        for y in stride(from: -radius, to: radius, by: pitch) {
            let py = (Float(y) + Float(pitch) * 0.5) / Float(radius)
            for x in stride(from: -radius, to: radius, by: pitch) {
                let px = (Float(x) + Float(pitch) * 0.5) / Float(radius)
                let squared = px * px + py * py
                if squared <= 1 { visit(x, y, px, py, squared) }
            }
        }
    }

    static func balloonFrame(at date: Date, burner: Double, reduceMotion: Bool) -> Int {
        let flicker = reduceMotion ? 0 : Int(CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate * 7, 2))
        return (burner > 0.3 ? 2 : 0) + flicker
    }

    /// A tall dewdrop built as octagonal cross sections of eight differently
    /// dyed fabric gores. Interpolate the authored profile so that basket,
    /// ropes and canvas all keep the same texel pitch.
    private static func sculptBalloon(frame: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let palette: [UInt32] = [0xE36A54, 0xF0BB54, 0x499A9A, 0xF1C567,
                                 0xDE6960, 0xF0BD5F, 0x6B85AA, 0xEBA35B]
        let profile = [(balloonMouthZ, 13), (66, 25), (84, 39), (110, 53), (138, 61), (162, 63),
                       (181, 60), (197, 54), (213, 43), (225, 29), (232, 15), (234, 4)]
        for index in 1..<profile.count {
            let (base, lowRadius) = profile[index - 1]
            let (top, highRadius) = profile[index]
            let slope = Float(lowRadius - highRadius) / Float(top - base)
            for z in stride(from: base, to: top, by: 4) {
                let height = min(4, top - z)
                let radius = lowRadius - Int((Float(z - base) * slope).rounded())
                facetRing(&stack, radius: radius, z: z, height: height, slope: slope, palette: palette)
            }
        }
        metalRing(&stack, radius: 13, z: balloonMouthZ - 3, height: 3, 0x674554, 0x805550)

        // Corner ropes pin the real open basket to the mouth, with a short
        // crossbar carrying the burner immediately below the neck.
        for x in [-1, 1] {
            for y in [-1, 1] {
                stack.box(x * 12 - 2, y * 12 - 2, 15, 4, 4, 15, 0x54413F)
                stack.box(x * 11 - 2, y * 11 - 2, 30, 4, 4, 12, 0x74584A)
                stack.box(x * 10 - 2, y * 10 - 2, 42, 4, 4, 12, 0xA18765)
            }
        }
        // Leave the flame below the front lip in the isometric view; only
        // the tip of a full burner burst should disappear into the mouth.
        stack.box(-11, -2, balloonBurnerZ - 5, 22, 4, 3, 0x555569, material: .metal)
        stack.box(-5, -5, balloonBurnerZ - 4, 10, 10, 4, 0x945148, material: .metal)
        let flicker = frame & 1
        let burst = frame >= 2
        stack.box(-4, -4, balloonBurnerZ, 8, 8, 4 + flicker, 0xF39B47, emission: 205)
        stack.box(-2 + flicker, -2, balloonBurnerZ + 3, 4, 4, burst ? 13 : 3, 0xFFE19C, emission: 255)

        stack.box(-14, -14, 0, 28, 28, 4, 0x735039, material: .wood)
        for z in stride(from: 4, to: 16, by: 3) {
            let offset = (z / 3 & 1) * 4
            basketRail(&stack, z: z, h: 3, color: offset == 0 ? 0xA76D42 : 0xB88150)
            for i in stride(from: -12 + offset, through: 10, by: 8) {
                for side in [-14, 12] {
                    stack.box(i, side, z, 3, 2, 2, 0xD7A66C, material: .wood)
                    stack.box(side, i, z, 2, 3, 2, 0xD7A66C, material: .wood)
                }
            }
        }
        basketRail(&stack, z: 16, h: 3, color: 0xD0A06D)
        return stack
    }

    private static func basketRail(_ stack: inout CityVoxelStack, z: Int, h: Int, color: UInt32) {
        for side in [-14, 12] {
            stack.box(-14, side, z, 28, 2, h, color, material: .wood)
            stack.box(side, -12, z, 2, 24, h, color, material: .wood)
        }
    }

    /// Intersect an octagon's x bounds with the outer edge of a strip.
    private static func reach(_ radius: Int, y: Int, depth: Int) -> Int {
        min(radius, (radius * 3 + 1) / 2 - max(abs(y), abs(y + depth)))
    }

    private static func metalRing(_ stack: inout CityVoxelStack, radius: Int, z: Int, height: Int,
                                  _ base: UInt32, _ brush: UInt32, emission: UInt8 = 0) {
        for y in stride(from: -radius, to: radius, by: 4) {
            let depth = min(4, radius - y)
            let x = reach(radius, y: y, depth: depth)
            stack.box(-x, y, z, 2 * x, depth, height, (y + radius).isMultiple(of: 12) ? brush : base,
                      material: .metal, emission: emission)
        }
    }

    private static let facetNormals: [SIMD2<Float>] = [
        SIMD2(0.924, 0.383), SIMD2(0.383, 0.924), SIMD2(-0.383, 0.924), SIMD2(-0.924, 0.383),
        SIMD2(-0.924, -0.383), SIMD2(-0.383, -0.924), SIMD2(0.383, -0.924), SIMD2(0.924, -0.383),
    ]

    private static func facetRing(_ stack: inout CityVoxelStack, radius: Int, z: Int, height: Int, slope: Float,
                                  palette: [UInt32], material: CityVoxelMaterial = .matte, emission: UInt8 = 0) {
        for y in stride(from: -radius, to: radius, by: 3) {
            let depth = min(3, radius - y)
            let edge = reach(radius, y: y, depth: depth)
            let diagonal = min(edge, abs(y + depth / 2))
            let lower = y < 0
            func gore(_ x: Int, _ width: Int, _ panel: Int) {
                stack.box(x, y, z, width, depth, height, palette[panel], material: material,
                          emission: emission, normal: SIMD3(facetNormals[panel], slope))
            }
            gore(-edge, edge - diagonal, lower ? 4 : 3)
            gore(-diagonal, diagonal, lower ? 5 : 2)
            gore(0, diagonal, lower ? 6 : 1)
            gore(diagonal, edge - diagonal, lower ? 7 : 0)
        }
    }
}

// MARK: - Eldritch visitors

/// Procedural voxel models for the two eldritch legends. Like the other
/// fantasy models they face local +X at stamp angle 0 and rest on z = 0.
/// Cthulhu is sculpted at six voxels per world unit (the kaiju density) and
/// stamped at `cthulhuScale`; the Yellow King at 9 voxels per world unit,
/// stamped at `yellowKingScale`.
enum CityVoxelEldritch {
    // MARK: Cthulhu

    static let cthulhuScale: CGFloat = CityScale.kaijuScale

    private static let sea: UInt32 = 0x3C7561
    private static let teal: UInt32 = 0x28544F
    fileprivate static let deep: UInt32 = 0x173E3D
    private static let high: UInt32 = 0x74A791
    private static let ridge: UInt32 = 0x112F2D
    fileprivate static let jade: UInt32 = 0x79A994
    fileprivate static let sucker: UInt32 = 0xBFD9AF
    fileprivate static let seafoam: UInt32 = 0xB6F8DE
    fileprivate static let tipGlow: UInt32 = 0x7FE8C4
    fileprivate static let pupil: UInt32 = 0x183A32
    /// The seafoam organs are emissive; the rest retains a low storm floor.
    private static let skinGlow: UInt8 = 27

    /// Half extent of the torso where it breaks the surface (17 voxels).
    private static let waterlineRadius = 17
    static let cthulhuRadius = CityScale.world(waterlineRadius) * cthulhuScale
    static var cthulhuHeight: CGFloat { cthulhuModel(2).worldBox(at: .zero).maxZ }
    static let tentacleRing: CGFloat = cthulhuRadius + 0.8

    static func cthulhuBodyKey(beat: Int) -> String { "fantasy.cthulhu.body.\(beat & 3)" }

    static func cthulhuTentacleKey(variant: Int, beat: Int) -> String {
        "fantasy.cthulhu.tentacle.\(wrap(variant, 3)).\(beat & 3)"
    }

    static func cthulhuStirringKey(beat: Int) -> String { "fantasy.cthulhu.stirring.\(beat & 1)" }

    /// The breath lifts the head a voxel or two above the hunched shoulders.
    private static func breath(_ beat: Int) -> Int { [0, 1, 2, 1][beat & 3] }

    /// Bulbous mantle, wet pectoral plates, and the bat wings folded
    /// forward enough to show their veins behind the face.
    private static let library = CityVoxelActorModel.Library(capacity: 24)

    static func cthulhuBody(beat: Int) -> CityVoxelStack { cthulhuModel(beat).stack }

    static func cthulhuModel(_ beat: Int) -> CityVoxelActorModel {
        library.model(cthulhuBodyKey(beat: beat)) { .init(sculptCthulhu(beat: beat), scale: cthulhuScale) }
    }

    private static func sculptCthulhu(beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let h = breath(beat)
        for side in [-1, 1] { s.batWing(side: side, flex: h) }

        // Taper at the tide line; the trapezius and deltoids rise out of it.
        s.oval(-4, 0, 4, 13, waterlineRadius, 23, step: 3, material: .slate, glow: skinGlow) { _, v, w, x, z in
            hide(x, z, v, w, low: true)
        }
        s.oval(-4, 0, 29, 11, 11, 13, step: 3, material: .slate, glow: skinGlow) { _, v, w, x, z in
            hide(x, z, v, w, low: false)
        }
        for side in [-1, 1] {
            s.oval(-4, 12 * side, 24, 11, 7, 11, material: .slate, glow: skinGlow) { _, v, w, x, z in
                hide(x + 2 * side, z, v, w, low: false)
            }
            s.oval(3, 12 * side, 13, 8, 6, 12, step: 3, material: .slate, glow: skinGlow) { _, v, w, x, z in
                hide(x - 3 * side, z, v, w, low: true)
            }
            s.oval(7, 6 * side, 17, 8, 6, 9, material: .slate, glow: skinGlow) { _, v, w, x, z in
                hide(x, z + 2 * side, v, w, low: false)
            }
            s.scutes(center: SIMD3(-4, 12 * side, 24), radii: SIMD3(11, 7, 11), ink: sea, edge: high)
            s.scutes(center: SIMD3(7, 6 * side, 17), radii: SIMD3(8, 6, 9), ink: teal, edge: sea)
        }

        s.oval(-5, 0, 54 + h, 17, 15, 19, material: .slate, glow: skinGlow) { _, v, w, x, z in
            mantle(x, z, v + 0.16 * abs(w))
        }
        // Corrugations follow the skull from the crown down into the brows.
        for lane in -2...2 {
            let outer = abs(lane)
            for z in stride(from: 51 + outer, through: 70 - outer * 3, by: 2) {
                let v = Float(z - 54) / 19
                let y = Float(lane) * (5.3 - 1.7 * max(0, v))
                let w = y / 15
                let u = max(0, 1 - v * v - w * w).squareRoot()
                let x = Int((-5 + 17 * u).rounded())
                let normal = SIMD3(u, w, v)
                s.stack.box(x - 2, Int(y.rounded()) - 1, z + h, 4, 3, 2, outer == 0 ? sea : high,
                            material: .slate, emission: skinGlow, normal: normal)
                s.stack.box(x + 1, Int(y.rounded()) - 1, z + h, 1, 1, 2, sea,
                            material: .slate, emission: skinGlow, normal: normal)
            }
        }
        s.oval(4, 0, 39 + h, 11, 13, 12, material: .slate, glow: skinGlow) { _, v, w, x, z in
            hide(x, z, v, w, low: false)
        }

        // Rear strands wrap the cheeks and fill the silhouette. The longer
        // front strands have independent lengths, curl directions and phase.
        for side in [-1, 1] {
            for (j, length) in [Float(25), 29, 21].enumerated() {
                let y = Float(5 + 3 * j) * Float(side)
                let path = EldritchSculpt.curl(
                    from: SIMD3(Float(9 - j), y, Float(39 + h - j)),
                    length: length, lean: .pi - 0.26, curl: 2.3 + Float(j) * 0.37,
                    yaw: .pi + Float(side) * (0.38 + 0.28 * Float(j)),
                    sway: Float([0, 1, 0, -1][(beat + j + (side > 0 ? 1 : 0)) & 3]) * 2.3,
                    root: 3.8 - Float(j) * 0.4, tip: 0.95
                )
                s.tentacle(path, glowTip: false, jadeFrom: 0.55, tint: 1)
            }
        }
        let beard: [(y: Float, length: Float, yaw: Float)] = [
            (-10.5, 23, -1.15), (-7.3, 33, -0.62), (-3.9, 36, -0.47), (0, 33, 0.58),
            (3.6, 38, 0.22), (7, 30, 0.82), (10.4, 25, 1.12),
        ]
        for (i, strand) in beard.enumerated() {
            let f = Float([0, 1, 0, -1][(beat + i) & 3])
            let path = EldritchSculpt.curl(
                from: SIMD3(14.5 - abs(strand.y) * 0.29, strand.y, 36.5 + Float(h)),
                length: strand.length, lean: .pi - 0.38, curl: 3.4 + Float(i % 3) * 0.43 + f * 0.25,
                yaw: .pi + strand.yaw, sway: f * 2.6, root: 3.1, tip: 0.85
            )
            s.tentacle(path, glowTip: false, jadeFrom: 0.26, tint: i & 1)
        }

        s.stack.box(14, -2, 45 + h, 3, 4, 5, sea, material: .slate, emission: skinGlow, normal: SIMD3(1, 0, 0.4))
        s.stack.box(15, -1, 47 + h, 2, 2, 4, high, material: .slate, emission: skinGlow, normal: SIMD3(0.8, 0, 0.6))
        s.stack.box(14, -3, 40 + h, 3, 6, 2, ridge, material: .slate)

        // Three separated sockets per face flank, flanked by heavy brow
        // scutes. Pale irises, rather than a light sprayed over the hide.
        for side in [-1, 1] {
            s.eye(side: side, x: 16, y: 4, z: 47 + h, width: 5, height: 3)
            s.eye(side: side, x: 14, y: 8, z: 53 + h, width: 4, height: 3)
            s.eye(side: side, x: 13, y: 11, z: 43 + h, width: 4, height: 3)
        }
        return s.stack
    }

    /// The water stem stays planted; the crown rolls through a tight hook
    /// above it, tangential to the tentacle ring rather than toward the shore.
    static func cthulhuTentacle(variant: Int, beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let v = wrap(variant, 3)
        let b = beat & 3
        let height: Float = [18, 22, 25][v]
        let radius: Float = [4.1, 4.7, 5.2][v]
        let wave: Float = [0, 1, 0, -1][b]
        let root: Float = [3.4, 3.9, 4.4][v]
        var path: [EldritchSculpt.Segment] = []
        for z in stride(from: Float(0), to: height, by: 1.7) {
            let u = z / height
            let p = SIMD3(wave * u * u * 2.1, -u * u * (2 + wave * 0.7), z)
            path.append(.init(p: p, r: root - (root - 2.7) * u, inner: SIMD3(0, 1, 0), t: u * 0.5))
        }
        for i in 0...15 {
            let u = Float(i) / 15
            let a = u * (4.55 + wave * 0.32)
            let round = radius * (1 - 0.22 * u)
            let p = SIMD3(wave * (2.1 + u * 1.7), round * (1 - cos(a)) - 2 - wave * 0.7, height + round * sin(a))
            let inner = SIMD3<Float>(0, cos(a), -sin(a))
            path.append(.init(p: p, r: 2.7 - 1.8 * u, inner: inner, t: 0.5 + 0.5 * u))
        }
        s.tentacle(path, glowTip: true, jadeFrom: 0.16, tint: v & 1)
        return s.stack
    }

    /// The crown of the dome just breaking the water: brow, six seafoam
    /// eyes and a few short tentacle tips. Beat 1 blinks and twitches.
    static func cthulhuStirring(beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let blink = beat & 1 == 1
        s.oval(-7, 0, -2, 10, 10, 11, glow: skinGlow) { _, v, _, x, z in mantle(x, z, v) }
        s.oval(0, 0, -3, 16, 13, 13, glow: skinGlow) { _, v, _, x, z in mantle(x, z, v) }
        // Brow ridge.
        for side in [-1, 1] {
            for j in 0..<4 {
                let y = side > 0 ? 1 + j * 2 : -3 - j * 2
                s.stack.box(10 - j / 2, y, 8 - (j == 3 ? 1 : 0), 4, 2, 2, j % 2 == 0 ? high : sea,
                            material: .slate, emission: skinGlow, normal: SIMD3(0.4, Float(side) * 0.2, 1))
                s.stack.box(11 - j / 2, y, 7 - (j == 3 ? 1 : 0), 3, 2, 1, ridge, material: .slate)
            }
        }
        for side in [-1, 1] {
            s.eye(side: side, x: 14, y: 4, z: 4, width: 4, height: blink ? 1 : 3)
            s.eye(side: side, x: 11, y: 8, z: 6, width: 3, height: blink ? 1 : 2)
            s.eye(side: side, x: 10, y: 11, z: 2, width: 3, height: blink ? 1 : 2)
        }
        let tips: [(x: Float, y: Float, length: Float, yaw: Float)] = [
            (6, 18, 16, .pi / 2), (-4, -18, 13, -.pi / 2), (15, -12, 10, -.pi / 2),
        ]
        for (i, tip) in tips.enumerated() {
            let twitch: Float = blink ? (i == 1 ? -0.5 : 0.6) : 0
            let path = EldritchSculpt.curl(from: SIMD3(tip.x, tip.y, 0), length: tip.length, lean: -0.2,
                                           curl: 3.6 + twitch, yaw: tip.yaw, sway: 0,
                                           root: 2.4, tip: 0.8)
            s.tentacle(path, glowTip: true, jadeFrom: 0.1, tint: 0)
        }
        return s.stack
    }

    /// Scaly hide: staggered scale marks, highlights toward the light and a
    /// deep tide line near the water.
    private static func hide(_ x: Int, _ z: Int, _ v: Float, _ w: Float, low: Bool) -> UInt32 {
        let row = z / 3
        let tile = (x + 120 + (row & 1) * 2 + Int(w * 3)) / 4
        let mark = (tile * 37 + row * 71 + tile * row) & 31
        if low && z < 5 { return mark < 10 ? ridge : deep }
        if mark < 4 || v < -0.75 { return deep }
        if mark < 9 { return teal }
        if mark >= 28 || (v > 0.5 && mark > 18) { return high }
        return sea
    }

    /// The mantle is smoother than the shoulders: broad teal mottling.
    private static func mantle(_ x: Int, _ z: Int, _ v: Float) -> UInt32 {
        let cell = (x + 64) / 2 * 29 + z / 2 * 53
        let blot = (cell ^ (cell >> 3)) & 31
        if v > 0.9 { return high }
        if blot < 3 { return teal }
        if blot == 31 && v < 0.4 { return ridge }
        return v > 0.5 && blot > 26 ? high : sea
    }

    // MARK: The Yellow King

    static let yellowKingScale: CGFloat = 4
    static var yellowKingHeight: CGFloat { yellowKingModel(0).worldBox(at: .zero).maxZ }
    static var yellowSignLift: CGFloat { yellowKingHeight + 0.65 }
    static var yellowSignHeight: CGFloat { sign.worldBox(at: .zero).maxZ }

    private static let saffron: UInt32 = 0xDDA52E
    private static let shade: UInt32 = 0x88571D
    private static let ochre: UInt32 = 0xB87B27
    private static let umber: UInt32 = 0x542F17
    private static let void: UInt32 = 0x100C15
    private static let paleGold: UInt32 = 0xF7DA88
    private static let ribbonGold: UInt32 = 0xD5B05A
    private static let robeGlow: UInt8 = 50

    static func yellowKingKey(beat: Int) -> String { "fantasy.yellowking.\(beat & 3)" }
    static let yellowSignKey = "fantasy.yellowking.sign"

    static func yellowKing(beat: Int) -> CityVoxelStack { yellowKingModel(beat).stack }

    static func yellowKingModel(_ beat: Int) -> CityVoxelActorModel {
        library.model(yellowKingKey(beat: beat)) { .init(sculptKing(beat: beat), scale: yellowKingScale) }
    }

    private static func sculptKing(beat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let b = beat & 3
        let phase = Float(b) * .pi / 2

        // Flat sashes with torn ends. Long tails peel off the back, not
        // radially out of the King's reserved meadow.
        let ribbons: [(y: Float, z: Int, length: Int, gold: UInt32)] = [
            (-5, 36, 23, paleGold), (5, 35, 20, saffron), (-6, 27, 18, saffron),
            (6, 29, 17, ribbonGold), (-5, 20, 14, ochre),
        ]
        for (r, ribbon) in ribbons.enumerated() {
            let side: Float = ribbon.y < 0 ? -1 : 1
            for i in 0..<ribbon.length {
                let t = Float(i) / Float(ribbon.length - 1)
                let wave = sin(t * 8 - phase + Float(r) * 1.7) * t
                let x = -2 - Int((3.4 * t - 1.1 * wave).rounded())
                let y = Int((ribbon.y + side * (3.2 * t + wave)).rounded())
                let z = ribbon.z - i
                let width = t < 0.65 ? 3 : 1
                let ink = i % 6 == 5 ? ochre : ribbon.gold
                let n = SIMD3<Float>(0.55, side * 0.72, wave * 0.24)
                s.box(x, y - width / 2, z, 2, width, 2, ink, emission: robeGlow, normal: n)
                if width == 1 && i < ribbon.length - 2 {
                    s.box(x - 1, y + Int(side), z - 1, 1, 1, 2, ribbon.gold, emission: robeGlow, normal: n)
                }
            }
        }

        // A charcoal-ochre lining beneath deep folds, then a separate
        // embroidered overrobe with a shorter, asymmetric torn hem.
        let tears = [2, 0, 6, 3, 7, 1, 4, 2]
        for z in 0..<39 {
            let t = Float(38 - z) / 38
            let flutter = (z < 9 ? sin(phase + Float(z) * 0.43) : 0) * 0.8
            clothRow(&s, z: z, rx: 3.1 + 3.5 * t * t, ry: 4.3 + 4.6 * t, shift: -Int(max(0, 2 * t + flutter))) { lane, front in
                guard z >= tears[(lane + 24) & 7] + ((b + lane) & 1) else { return nil }
                guard front else { return lane.isMultiple(of: 3) ? umber : shade }
                if abs(lane * 2 + 1) == 1 { return umber }
                return [ochre, shade, saffron, ochre][(lane + 20) & 3]
            }
        }
        for z in 13..<39 {
            let t = Float(38 - z) / 25
            clothRow(&s, z: z, rx: 4.3 + 2.3 * t, ry: 5.7 + 2.4 * t, shift: 0) { lane, front in
                let seam = abs(lane * 2 + 1)
                let end = 13 + tears[(lane + 21) & 7] + (lane > 0 ? 4 : 0)
                guard z >= end, !front || seam > 1 else { return nil }
                if !front { return z <= end + 1 ? ochre : shade }
                if z <= end + 1 || seam == 3 { return paleGold }
                return [saffron, ochre, shade, saffron][(lane + 20) & 3]
            }
        }

        // Broad shoulder cape, shorter scalloped lapels, and deep sleeves.
        for z in 28...38 {
            let t = Float(38 - z) / 10
            clothRow(&s, z: z, rx: 4.7 + 1.8 * t, ry: 5.8 + 2.7 * t, shift: 0) { lane, front in
                let end = 28 + tears[(lane + 25) & 7] / 2
                let seam = abs(lane * 2 + 1)
                guard z >= end, !front || seam >= 3 else { return nil }
                if !front { return shade }
                return z == end || seam == 3 ? paleGold : seam % 4 == 1 ? ochre : saffron
            }
        }
        for side in [-1, 1] {
            for z in 19...34 {
                let t = Float(34 - z) / 15
                let y = side * (5 + Int(t * 2))
                let x = 2 + Int(t * 2)
                let w = t > 0.45 ? 4 : 3
                let n = SIMD3<Float>(0.65, Float(side) * 0.7, 0.1)
                s.box(x, y - 2, z, w, 4, 1, z <= 20 ? shade : saffron, emission: robeGlow, normal: n)
                s.box(x + w - 1, y - 1, z, 1, 2, 1, z <= 21 ? paleGold : ochre,
                      emission: robeGlow, normal: SIMD3(1, 0, 0.2))
            }
            s.box(5, side * 7 - 1, 17, 2, 2, 2, void, normal: SIMD3(1, 0, -0.2))
            s.box(6, side * 7 - 1, 16, 1, 1, 2, paleGold, emission: 52, normal: SIMD3(1, 0, 0))
        }
        s.box(6, -1, 34, 1, 2, 3, paleGold, material: .metal, emission: 94, normal: SIMD3(1, 0, 0.4))
        s.box(7, -1, 35, 1, 2, 1, umber, material: .metal, normal: SIMD3(1, 0, 0))

        // The opening is inset between the hood's thick sides. The dark
        // interior has no eye dots or light sources.
        for z in 36..<52 {
            let t = Float(max(0, z - 44)) / 8
            let shift = Int((3 * t).rounded())
            let ry = 4.8 - 3.5 * t
            let rx = 5.1 - 3.6 * t
            let half = Int(ry.rounded(.up))
            for y in -half..<half {
                let u = (Float(y) + 0.5) / ry
                guard abs(u) < 1 else { continue }
                let v = (1 - u * u).squareRoot()
                let extent = max(1, Int((rx * v).rounded()))
                let aperture = (39...47).contains(z) && abs(y * 2 + 1) < (z >= 46 || z == 39 ? 5 : 7)
                s.box(-shift - extent, y, z, extent * 2 - (aperture ? extent - 1 : 1), 1, 1, shade,
                      emission: robeGlow, normal: SIMD3(-0.4, u, t))
                if aperture {
                    s.box(-shift + 1, y, z, 1, 1, 1, void, normal: SIMD3(1, 0, 0))
                } else {
                    let edge = ((38...48).contains(z) && (abs(y * 2 + 1) == 7 || z == 48 || z == 38))
                    s.box(-shift + extent - 1, y, z, 1, 1, 1, edge ? ribbonGold : saffron,
                          emission: robeGlow, normal: SIMD3(v, u, t))
                }
            }
        }

        // A broken, tilted diadem: one continuous hammered band and
        // staggered, torn metal points rising from its front and rear.
        for y in -5...4 {
            let tilt = (y + 5) / 4
            let x = 2 - abs(y + 1) / 2
            s.box(x - 2, y, 48 + tilt, 3, 1, 2, ochre, material: .metal, emission: 68,
                  normal: SIMD3(0.9, Float(y) * 0.12, 0.3))
            s.box(x, y, 49 + tilt, 1, 1, 1, paleGold, material: .metal, emission: 121,
                  normal: SIMD3(0.8, Float(y) * 0.09, 0.6))
        }
        for (x, y, base, tip) in [(1, -5, 48, 52), (2, -2, 49, 53), (1, 0, 49, 51), (0, 3, 50, 55),
                                  (-3, 2, 50, 53), (-4, -1, 49, 52)] {
            for z in base...tip {
                let n = z - base
                s.box(x - n / 3, y + (y > 0 ? n / 4 : -n / 4), z, 2, n < 2 ? 2 : 1, 1, z == tip ? paleGold : ribbonGold,
                      material: .metal, emission: z == tip ? 141 : 91, normal: SIMD3(0.72, 0.16, 0.7))
            }
        }
        return s
    }

    /// A real standing-relief glyph: three hooked strokes around an off-axis
    /// stem, with umber thickness and hammered gold front edges.
    private static let sign = CityVoxelActorModel(sculptSign(), scale: yellowKingScale)
    static func yellowSign() -> CityVoxelStack { sign.stack }

    private static func sculptSign() -> CityVoxelStack {
        var s = EldritchSculpt()
        let curves: [[SIMD3<Float>]] = [
            [SIMD3(-1, -8, 2), SIMD3(0, -4, 3), SIMD3(1, -2, 7), SIMD3(2, 1, 10),
             SIMD3(1, 0, 15), SIMD3(0, -3, 19), SIMD3(-1, -7, 18), SIMD3(-1, -9, 15), SIMD3(0, -6, 13)],
            [SIMD3(2, 1, 10), SIMD3(1, 5, 8), SIMD3(0, 9, 11), SIMD3(-1, 9, 15), SIMD3(0, 6, 17)],
            [SIMD3(1, -2, 7), SIMD3(0, 2, 4), SIMD3(-1, 5, 5), SIMD3(0, 8, 2)],
        ]
        for stroke in curves {
            for i in 1..<stroke.count {
                s.raisedLine(stroke[i - 1], stroke[i], size: 3, depth: 4, color: umber,
                             material: .metal, emission: 74, normal: SIMD3(0.7, 0, 0.6))
            }
        }
        for stroke in curves {
            for i in 1..<stroke.count {
                let face = SIMD3<Float>(2, 0, 0)
                s.raisedLine(stroke[i - 1] + face, stroke[i] + face, size: 2, depth: 3,
                             color: i.isMultiple(of: 3) ? 0xF4C14C : paleGold,
                             material: .metal, emission: 207, normal: SIMD3(0.9, 0.15, 0.4))
            }
        }
        return s.stack
    }

    /// One pleated row of cloth. The callback can leave lanes unpainted at
    /// a frayed edge or where a front closure opens over the lining.
    private static func clothRow(_ s: inout CityVoxelStack, z: Int, rx: Float, ry: Float, shift: Int,
                                 tone: (_ lane: Int, _ front: Bool) -> UInt32?) {
        let half = Int(ry.rounded(.up))
        for y in -half..<half {
            let u = (Float(y) + 0.5) / ry
            guard abs(u) < 1 else { continue }
            let v = (1 - u * u).squareRoot()
            let extent = max(1, Int((rx * v).rounded()))
            if let back = tone(y, false) {
                s.box(shift - extent, y, z, extent, 1, 1, back, emission: robeGlow, normal: SIMD3(-v, u, 0.05))
            }
            if let front = tone(y, true) {
                let fold = (y + 20) % 4 == 2 ? 1 : 0
                s.box(shift, y, z, extent + fold, 1, 1, front, emission: robeGlow, normal: SIMD3(v, u, 0.12))
            }
        }
    }

    private static func wrap(_ value: Int, _ modulus: Int) -> Int { ((value % modulus) + modulus) % modulus }
}

/// Horizontal oval chords (a core and two rounded flanks per chord, after
/// the kaiju sculpt) clipped at the waterline, plus tapered curling tubes.
private struct EldritchSculpt {
    var stack = CityVoxelStack()

    struct Segment {
        let p: SIMD3<Float>
        let r: Float
        /// Unit vector toward the centre of the curl: the sucker face.
        let inner: SIMD3<Float>
        let t: Float
    }

    mutating func oval(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int, step: Int = 2,
                       material: CityVoxelMaterial = .matte, glow: UInt8 = 0,
                       tone: (Float, Float, Float, Int, Int) -> UInt32) {
        stack.sculptOval(x, y, z, rx, ry, rz, step: step, material: material, glow: glow,
                         clipAtWaterline: true, tone: tone)
    }

    /// A tapered path whose heading (from vertical, in the plane turned by
    /// `yaw` about z) bends ever tighter toward the tip. `sway` displaces the
    /// upper length sideways out of the curl plane.
    static func curl(from start: SIMD3<Float>, length: Float, lean: Float, curl: Float, yaw: Float,
                     sway: Float, root: Float, tip: Float) -> [Segment] {
        var segments: [Segment] = []
        var p = start
        var s: Float = 0
        let plane = SIMD2(cos(yaw), sin(yaw))
        let side = SIMD3(-plane.y, plane.x, 0)
        while s <= length {
            let t = s / length
            let r = root + (tip - root) * t
            let theta = lean + curl * pow(t, 2.4)
            let inner = SIMD3(cos(theta) * plane.x, cos(theta) * plane.y, -sin(theta))
            segments.append(Segment(p: p + side * (sway * t * t), r: r, inner: inner, t: t))
            let ds = max(1.2, r * 0.85)
            p += SIMD3(sin(theta) * plane.x, sin(theta) * plane.y, cos(theta)) * ds
            s += ds
        }
        return segments
    }

    /// A cambered wing sail from the shoulder to the claw and four pointed
    /// fingers. The fingers divide broad membranes into scalloped panels.
    mutating func batWing(side: Int, flex: Int) {
        let f = Float(flex), sy = Float(side)
        let root = SIMD2<Float>(8, 23)
        let elbow = SIMD2<Float>(16, 49 + f)
        let wrist = SIMD2<Float>(32 + f * 0.5, 69 + f)
        let claw = SIMD2<Float>(36 + f * 0.5, 74 + f)
        let fingers: [SIMD2<Float>] = [SIMD2(46, 56 + f), SIMD2(42 - f * 0.5, 34), SIMD2(29, 21), SIMD2(16, 23)]
        let outline = [root, elbow, wrist, fingers[0], SIMD2(36, 48), fingers[1], SIMD2(30, 38),
                       fingers[2], SIMD2(20, 29), fingers[3]]
        func inside(_ q: SIMD2<Float>) -> Bool {
            var hit = false
            var b = outline[outline.count - 1]
            for a in outline {
                if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { hit.toggle() }
                b = a
            }
            return hit
        }
        func point(_ p: SIMD2<Float>, relief: Float = 0) -> SIMD3<Float> {
            let span = (p.x - 8) / 38
            let x = -9 - (p.y - 23) * 0.11 - 6.6 * span * span + 2.6 * span + relief
            return SIMD3(x, sy * p.x, p.y)
        }

        for z in stride(from: 22, to: 70 + flex, by: 2) {
            for y in stride(from: 8, to: 46, by: 2) {
                let q = SIMD2(Float(y) + 1, Float(z) + 1)
                guard inside(q) else { continue }
                let p = point(q)
                let lane = side > 0 ? y : -y - 2
                let mark = (y * 7 + z * 13 + y * z / 4) & 15
                let near = (Float(z) - 29) / 45 + (Float(y) - 12) / 54
                let hue: UInt32 = near > 0.7 ? (mark < 3 ? 0x547E73 : 0x39665F)
                    : (mark < 7 ? 0x315752 : 0x274641)
                stack.box(Int(p.x.rounded()) - 1, lane, z, 2, 2, 2, hue, emission: 23,
                          normal: SIMD3(0.87, sy * Float(y - 15) * 0.038, 0.2))
            }
        }

        let n = SIMD3<Float>(0.82, sy * 0.41, 0.32)
        for (i, finger) in fingers.enumerated() {
            let anchor = wrist + (finger - wrist) * 0.50
            let branch = anchor + SIMD2(i == 0 ? -1 : -4, -6 - Float(i % 2) * 2)
            let stem = point(wrist, relief: 1)
            let middle = point(anchor, relief: 1.4)
            raisedLine(stem, middle, size: 2, depth: 2, color: 0x729988, material: .slate, emission: 35, normal: n)
            raisedLine(middle, point(finger, relief: 0.8), size: 2, depth: 2, color: 0x507569, material: .slate,
                       emission: 26, normal: n)
            if inside(branch) {
                raisedLine(middle, point(branch, relief: 1), size: 1, depth: 1, color: 0x659085, material: .matte,
                           emission: 24, normal: n)
            }
        }
        raisedLine(point(root, relief: 2), point(elbow, relief: 2), size: 4, depth: 4, color: 0x356259, material: .slate,
                   emission: 29, normal: n)
        raisedLine(point(elbow, relief: 2), point(wrist, relief: 1), size: 3, depth: 3, color: 0x649484, material: .slate,
                   emission: 34, normal: n)
        raisedLine(point(wrist, relief: 1), point(claw, relief: 2), size: 2, depth: 2, color: 0xADC1A0, material: .slate,
                   emission: 38, normal: n)
    }

    /// Local +X is the visible face of the relief.
    mutating func raisedLine(_ a: SIMD3<Float>, _ b: SIMD3<Float>, size: Int, depth: Int, color: UInt32,
                             material: CityVoxelMaterial, emission: UInt8, normal: SIMD3<Float>) {
        let n = max(1, Int(simd_length(b - a).rounded(.up)))
        for i in 0...n {
            let p = a + (b - a) * (Float(i) / Float(n))
            stack.box(Int(p.x.rounded()) - depth / 2, Int(p.y.rounded()) - size / 2, Int(p.z.rounded()) - size / 2,
                      depth, size, size, color,
                      material: material, emission: emission, normal: normal)
        }
    }

    /// Shingled scutes on the camera-side shoulder and pectoral ellipses.
    mutating func scutes(center: SIMD3<Int>, radii: SIMD3<Float>, ink: UInt32, edge: UInt32) {
        for j in -1...2 {
            let z = j * 4
            let v = Float(z) / radii.z
            for i in -1...1 {
                let y = 4 * i + (j.isMultiple(of: 2) ? 0 : 1)
                let w = Float(y) / radii.y
                let t = 1 - v * v - w * w
                guard t > 0.16 else { continue }
                let u = t.squareRoot()
                let x = center.x + Int((radii.x * u).rounded())
                let n = SIMD3(u, w, v + 0.34)
                stack.box(x - 2, center.y + y - 2, center.z + z - 1, 3, 4, 2, ink, material: .slate,
                          emission: 24, normal: n)
                stack.box(x - 1, center.y + y - 1, center.z + z + 1, 2, 2, 1, edge, material: .slate,
                          emission: 26, normal: n)
            }
        }
    }

    mutating func eye(side: Int, x: Int, y: Int, z: Int, width: Int, height: Int) {
        let lane = (side > 0 ? y : -y) - width / 2
        let row = z - height / 2
        let normal = SIMD3<Float>(0.9, Float(side) * 0.28, 0.2)
        stack.box(x - 5, lane - 1, row - 1, 6, width + 2, height + 2, 0x122C29, material: .slate,
                  emission: 16, normal: normal)
        let iris = CityVoxelEldritch.seafoam
        stack.box(x, lane, row, 2, width, height, iris, material: .glass, emission: height == 1 ? 169 : 223, normal: normal)
        if height > 1 {
            stack.box(x + 1, lane + (side > 0 ? 1 : width - 2), row, 1, 1, height - 1, CityVoxelEldritch.pupil,
                      material: .slate, emission: 27, normal: normal)
            stack.box(x + 1, lane + (side > 0 ? 0 : width - 2), row + height - 1, 1, 2, 1, 0xE4FFF0,
                      material: .glass, emission: 249, normal: normal)
        }
        for k in 0..<width + 1 {
            let lift = k >= width / 2 ? 1 : 0
            let j = side > 0 ? k - 1 : width - k
            stack.box(x - 4 - lift, lane + j, row + height + lift, 5, 1, 2, k.isMultiple(of: 3) ? 0x6F9D81 : 0x4A7B65,
                      material: .slate, emission: 30, normal: SIMD3(0.74, Float(side) * 0.3, 0.6))
        }
    }

    /// Hide on the outer face, pale jade along the inner face with sucker
    /// dots, and an optionally luminous seafoam tip.
    mutating func tentacle(_ path: [Segment], glowTip: Bool, jadeFrom: Float, tint: Int) {
        let root: UInt32 = tint == 0 ? 0x366962 : 0x254B47
        let shaft: UInt32 = tint == 0 ? 0x467D69 : 0x32675A
        let tip: UInt32 = tint == 0 ? 0x599784 : 0x528D78
        for (index, seg) in path.enumerated() {
            let r = max(1, Int(seg.r.rounded()))
            let lit = glowTip && seg.t > 0.89
            let base = seg.t < 0.25 ? root : seg.t < 0.7 ? shaft : tip
            let inner = seg.inner
            let pale = seg.t >= jadeFrom
            let cx = Int(seg.p.x.rounded()), cy = Int(seg.p.y.rounded()), cz = Int(seg.p.z.rounded())
            oval(cx, cy, cz, r, r, r, step: r >= 2 ? 2 : 1, material: .slate, glow: lit ? 105 : 27) { u, v, w, x, z in
                if lit { return CityVoxelEldritch.tipGlow }
                let facing = u * inner.x + w * inner.y + v * inner.z
                if pale && facing > 0.42 { return CityVoxelEldritch.jade }
                if facing < -0.35 && (x + z) & 3 == 0 { return CityVoxelEldritch.deep }
                return base
            }
            if pale && !lit && index % 3 == 1 {
                let dot = seg.p + inner * (seg.r + 0.3)
                let across = abs(inner.y) > abs(inner.x)
                stack.box(Int(dot.x.rounded(.down)), Int(dot.y.rounded(.down)), max(0, Int(dot.z.rounded(.down))),
                          across ? 2 : 1, across ? 1 : 2, 1, CityVoxelEldritch.sucker, material: .slate, emission: 40)
            }
        }
    }
}

// MARK: - Abyssal basalt


/// The full horizontal envelope of a basalt spire, including overhangs,
/// is the same footprint used for clearance and for world depth ordering.
struct CityAbyssMonolith: Sendable, Equatable {
    let variant: Int
    let center: CGPoint

    var footprint: CGRect {
        CityAbyssBasalt.shapes[variant].footprint.offsetBy(dx: center.x, dy: center.y)
    }

    var height: CGFloat { CityAbyssBasalt.shapes[variant].height }
    var stackKey: String { CityAbyssBasalt.shapes[variant].key }
}

enum CityAbyssBasalt {
    static let scale: CGFloat = 4
    struct Shape: Sendable {
        let key: String
        let model: CityVoxelActorModel

        var footprint: CGRect { model.worldBox(at: .zero).footprint }
        var height: CGFloat { model.worldBox(at: .zero).maxZ }
        func stack() -> CityVoxelStack { model.stack }
    }

    static let shapes: [Shape] = [
        make(0, height: 42, radiusX: 8, radiusY: 7, leanX: 9, leanY: -4),
        make(1, height: 30, radiusX: 9, radiusY: 6, leanX: -4, leanY: 6),
        make(2, height: 52, radiusX: 8, radiusY: 7, leanX: -9, leanY: 4),
        make(3, height: 36, radiusX: 7, radiusY: 8, leanX: 5, leanY: 7),
    ]

    private static func make(_ variant: Int, height: Int, radiusX: Int, radiusY: Int,
                             leanX: Int, leanY: Int) -> Shape {
        let shelves: [CGFloat] = [1, 0.89, 0.93, 0.72, 0.77, 0.58, 0.46]
        let colors: [UInt32] = [0x39464A, 0x465254, 0x586365, 0x4B565A, 0x343F45]
        var stack = CityVoxelStack()
        for (level, extent) in shelves.enumerated() {
            let t = CGFloat(level) / CGFloat(shelves.count - 1)
            let cx = Int((CGFloat(leanX) * t).rounded()), cy = Int((CGFloat(leanY) * t).rounded())
            let rx = Int((CGFloat(radiusX) * extent).rounded())
            let ry = Int((CGFloat(radiusY) * extent).rounded())
            let z = level * height / shelves.count
            let thickness = (level + 1) * height / shelves.count - z
            for column in -rx..<rx {
                let x = cx + column
                let chamfer = max(0, abs(column) - rx / 2)
                let seam = (column + 18 + 2 * variant) % 5
                let chip = (column + 23 + level * 3 + variant) % 4 == 0 ? 1 : 0
                let lip = max(1, ry - chamfer - chip)
                let y = cy - lip + (seam == 1 && level > 0 ? 1 : 0)
                let depth = cy + lip - y - (seam == 3 ? 1 : 0)
                guard depth > 0 else { continue }
                let cap = level == shelves.count - 1
                let rise = cap ? max(1, thickness - (leanX > 0 ? rx - column - 1 : rx + column) - chip) : thickness
                let color: UInt32 = level == 0 ? (seam == 1 ? 0x263236 : 0x303C3F)
                    : (cap && seam != 0 ? 0x677273 : colors[seam])
                stack.box(x, y, z, 1, depth, rise, color, material: .slate, ao: seam == 0 || level == 0 ? 76 : 26)
            }
        }
        return Shape(key: "fantasy.rlyeh.basalt.\(variant)", model: .init(stack, scale: scale))
    }
}

// MARK: - Fantasy vignettes

/// Procedural voxel models for the Wave 8 fantasy vignettes. Every model
/// faces local +X at stamp angle 0 and stands on z = 0, like the human rig,
/// so `CityVoxelStack` gives them the same normalized rim ink and lighting.
enum CityVoxelFantasy {
    static let ink: UInt32 = 0x211E30

    // MARK: Alien scout (22 texels)

    static let scoutSkin: UInt32 = 0xA2EE7C
    static let scoutShade: UInt32 = 0x6CC25E
    static let scoutSuit: UInt32 = 0x3F8E9C
    static let scanner: UInt32 = 0x59E8F6

    static func scoutKey(beat: Int, walking: Bool, scanning: Bool) -> String {
        "fantasy.scout.\(walking ? beat & 3 : 0).\(scanning)"
    }

    /// 6 leg + 5 torso + 7 head + 2 stalk + 2 glowing tip = 22 texels.
    static func scout(beat: Int, walking: Bool, scanning: Bool) -> CityVoxelStack {
        var s = CityVoxelStack()
        for y in [-2, 1] {
            let side = y < 0 ? -1 : 1
            let swing = walking ? (beat & 1 == 0 ? side : -side) : 0
            let lift = walking && beat == (side == 1 ? 3 : 1) ? 1 : 0
            s.box(swing - 1, y, lift + 1, 2, 2, 5 - lift, scoutShade)
            s.box(swing - 1, y, lift, 3, 2, 1, 0x2D5562)
        }
        s.box(-2, -2, 6, 4, 5, 5, scoutSuit)
        s.box(-2, -2, 6, 4, 5, 1, 0x2C5D69)
        s.box(1, -1, 7, 1, 3, 1, 0x7FF6FF, emission: 200)
        // Arms: the far one hangs, the near one holds the scanner forward.
        s.box(-1, -4, 7, 2, 2, 4, scoutSkin)
        if scanning {
            s.box(0, 3, 9, 3, 2, 2, scoutSkin)
            s.box(3, 3, 9, 2, 2, 2, 0x2F4F63)
            s.box(5, 3, 10, 1, 2, 1, scanner, emission: 255)
        } else {
            s.box(-1, 3, 7, 2, 2, 4, scoutSkin)
            s.box(1, 3, 7, 2, 2, 1, 0x2F4F63)
            s.box(2, 3, 8, 1, 1, 1, scanner, emission: 230)
        }
        // A big domed head with two dark almond eyes on the +X face.
        // Faintly luminous mint skin keeps its green under the cyan beam.
        s.box(-3, -3, 11, 6, 7, 5, scoutSkin, emission: 46)
        s.box(-2, -2, 16, 4, 5, 2, scoutSkin, emission: 46)
        s.box(-3, -3, 11, 6, 7, 1, scoutShade)
        for y in [-3, 2] {
            s.box(3, y, 13, 1, 2, 2, 0x1A1630)
            s.box(3, y + (y < 0 ? 0 : 1), 15, 1, 1, 1, 0x1A1630)
            s.box(3, y + (y < 0 ? 1 : 0), 14, 1, 1, 1, 0xC8FBFF, emission: 160)
        }
        // Antennae: dark stalks with glowing tips.
        for y in [-2, 2] {
            s.box(0, y, 18, 1, 1, 2, 0x4A9A74)
            s.box(0, y, 20, 1, 1, 2, 0xB8FF9A, emission: 255)
        }
        return s
    }

    // MARK: Meteor and crystal crater

    static let meteorKey = "fantasy.meteor"

    static func meteor() -> CityVoxelStack {
        var s = CityVoxelStack()
        s.box(-4, -4, 0, 8, 8, 8, 0x3C2C48, material: .stone)
        s.box(-3, -5, 1, 6, 10, 6, 0x4A3858, material: .stone)
        s.box(-5, -3, 1, 10, 6, 6, 0x4A3858, material: .stone)
        s.box(1, -2, 5, 4, 4, 4, 0xFFC566, emission: 255)
        s.box(2, -1, 6, 3, 2, 2, 0xFFF4D2, emission: 255)
        s.box(-2, 3, 2, 3, 2, 3, 0xFF8A4C, emission: 230)
        return s
    }

    static let scorchKey = "fantasy.meteor.scorch"

    /// A thin, ragged apron of dark turf, cleanly cut out around the bowl.
    /// Kept separate so its cache does not track the crater's cooling.
    static func scorch() -> CityVoxelStack {
        var s = CityVoxelStack(baseZ: 1)
        let cell = 4
        for x in stride(from: -80, to: 80, by: cell) {
            for y in stride(from: -80, to: 80, by: cell) {
                let cx = x + cell / 2, cy = y + cell / 2
                let r2 = cx * cx + cy * cy
                let grain = ((x / cell * 27) ^ (y / cell * 19)) & 15
                let edge = 70 + grain / 2 + (cx < -15 ? 2 : 0)
                guard r2 >= 48 * 48, r2 < edge * edge else { continue }
                let color: UInt32
                if r2 < 61 * 61 { color = grain < 5 ? 0x413B30 : 0x353429 }
                else if r2 < 69 * 69 { color = grain < 6 ? 0x494938 : 0x3B3D2E }
                else { color = grain < 5 ? 0x535841 : 0x484D38 }
                s.box(x, y, 0, cell, cell, 1, color, material: .foliage)
                if grain.isMultiple(of: 5) {
                    // Flattened straw and char flecks, not standing tufts.
                    s.box(x + 1, y + 1, 0, 2, 1, 1, 0x504738, material: .foliage)
                }
            }
        }
        return s
    }

    static func craterKey(heat: Int) -> String { "fantasy.crater.\(heat)" }

    /// An amethyst and obsidian bowl, with a rim radius of 1.5 world units.
    /// `heat` (0...3) drives the shards' glow as it cools.
    static func crater(heat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let cell = 4
        let rim = 54, slope = 40, pit = 28
        for gx in stride(from: -rim, to: rim, by: cell) {
            for gy in stride(from: -rim, to: rim, by: cell) {
                let cx = gx + cell / 2, cy = gy + cell / 2
                let r = Int((Double(cx * cx + cy * cy)).squareRoot())
                guard r < rim else { continue }
                let n = abs(cx * 31 + cy * 17) % 7
                if r >= slope {
                    let h = r < rim - 6 ? 3 + n % 2 : 1 + n % 2
                    let soil: UInt32 = n % 3 == 0 ? 0x5B4636 : n % 3 == 1 ? 0x4C3B31 : 0x66503B
                    s.box(gx, gy, 0, cell, cell, h, soil, material: .stone)
                    if n == 0 { s.box(gx + 1, gy + 1, h, 2, 2, 1, 0x524839, material: .foliage) }
                } else if r >= pit {
                    s.box(gx, gy, 0, cell, cell, 2, n % 2 == 0 ? 0x2B2236 : 0x342842, material: .stone)
                } else {
                    s.box(gx, gy, 0, cell, cell, 1, n % 3 == 0 ? 0x1C1626 : 0x241C30, material: .glass)
                }
            }
        }
        // Glowing fissures radiate from the strike point across the glass.
        let crack: UInt32 = heat >= 2 ? 0xFFB15C : 0xB27BFF
        let glow = UInt8(min(255, 60 + heat * 65))
        for (dx, dy, length) in [(1, 0, 22), (-1, 0, 18), (0, 1, 20), (0, -1, 24), (1, 1, 14), (-1, -1, 12), (1, -1, 15), (-1, 1, 13)] {
            for step in stride(from: 6, to: length, by: 1) {
                let jog = (step / 5) % 2
                s.box(dx * step + (dy != 0 && dx == 0 ? jog : 0), dy * step + (dx != 0 && dy == 0 ? jog : 0), 1, 1, 1, 1,
                      crack, emission: glow)
            }
        }
        // Crystal shards: a tall amethyst cluster with cyan accents, the
        // central spire a little taller than a person.
        let shards: [(Int, Int, Int, Int, UInt32)] = [
            (0, 0, 30, 4, 0x9A6BE0), (6, -6, 22, 3, 0xB98CFF), (-7, 5, 19, 3, 0x8458CF),
            (8, 7, 15, 3, 0x6FE9F4), (-9, -8, 14, 3, 0xB98CFF), (2, 13, 11, 2, 0x9A6BE0),
            (14, -1, 10, 2, 0x6FE9F4), (-14, 1, 9, 2, 0x8458CF), (-3, -14, 12, 2, 0x6FE9F4),
        ]
        let shine = UInt8(min(255, 90 + heat * 55))
        for (x, y, h, half, color) in shards {
            s.box(x - half, y - half, 1, half * 2, half * 2, h * 2 / 3, color, material: .glass, emission: shine / 2)
            s.box(x - half / 2 - 1, y - half / 2 - 1, 1 + h * 2 / 3, half + 2 - half % 2, half + 2 - half % 2, h / 3 - 1,
                  color, material: .glass, emission: shine)
            s.box(x - half / 2, y - half / 2, h, max(1, half - 1), max(1, half - 1), 1, 0xF1E6FF, material: .glass,
                  emission: shine)
            s.box(x - half, y - half, 2, 1, 1, h / 2, 0xE9D9FF, material: .glass, emission: shine)
        }
        // Settled ejecta in irregular radial spokes. Bake these into the
        // crater stamp so the far pieces depth-sort against the rim and
        // every boulder contributes to the same normalized cast shadow.
        for i in 0..<16 {
            let angle = Double(i) * (.pi / 8) + Double(i % 3 - 1) * 0.095
            let radius = Double(49 + i * 11 % 26)
            let x = Int((cos(angle) * radius).rounded())
            let y = Int((sin(angle) * radius).rounded())
            let width = 6 + i * 3 % 5, depth = 5 + i * 7 % 4
            let height = 4 + i * 5 % 7
            let base: UInt32 = i.isMultiple(of: 3) ? 0x38313E : 0x443D41
            let cap: UInt32 = i.isMultiple(of: 3) ? 0x655B6B : 0x6A5C56
            s.box(x - width / 2, y - depth / 2, 0, width, depth, height - 2, base, material: .stone)
            s.box(x - width / 2 + 1, y - depth / 2 + 1, height - 2,
                  width - 2, depth - 2, 2, cap, material: .stone)
            if height > 6 {
                s.box(x - 1, y, height, 2, 2, 1, cap, material: .stone)
            }
        }
        return s
    }

    // MARK: Woodland fairy ring

    static func fairyKey(lush: Bool) -> String { "fantasy.fairy.\(lush ? "scarlet" : "dormant")" }

    /// Both states occupy the same clearing; it is the fruiting bodies and
    /// moss tufts that shrink when the cluster has no headroom.
    static func fairyRing(lush: Bool) -> CityVoxelStack {
        var s = CityVoxelStack()
        for (i, tuft) in fairyTufts.enumerated() {
            let (x, y, cap, stem) = tuft
            let moss: UInt32 = lush ? (i.isMultiple(of: 3) ? 0x76A447 : 0x4D793F) : 0x6F7546
            s.box(x - 6, y - 5, 0, 12, 10, 2, moss, material: .foliage)
            s.box(x - 4, y - 7, 0, 8, 14, 1, moss, material: .foliage)
            mushroom(&s, x, y, radius: cap, stem: stem, lush: lush)
            let dx = x < 0 ? 6 : -6, dy = i.isMultiple(of: 2) ? 6 : -6
            mushroom(&s, x + dx, y + dy, radius: max(3, cap - 4), stem: stem / 2, lush: lush)
            if lush {
                let ox = x + dx / 2, oy = y - dy
                s.box(ox, oy, 0, 2, 2, 7, 0x446F3B, material: .foliage)
                s.box(ox - 3, oy, 3, 7, 2, 2, 0x78A64D, material: .foliage)
                s.box(ox, oy - 2, 5, 2, 6, 2, 0x97B955, material: .foliage)
            }
        }
        return s
    }

    private static let fairyTufts: [(Int, Int, Int, Int)] = [
        (31, 6, 8, 13), (20, 23, 7, 10), (3, 31, 9, 14), (-15, 26, 6, 7),
        (-27, 16, 8, 11), (-32, -2, 7, 9), (-24, -20, 8, 15), (-9, -28, 6, 9),
        (10, -30, 9, 12), (27, -19, 7, 8)
    ]

    private static func mushroom(_ s: inout CityVoxelStack, _ x: Int, _ y: Int, radius: Int, stem: Int, lush: Bool) {
        let r = lush ? radius : max(2, radius / 2)
        let z = lush ? stem + 1 : max(3, stem / 3 + 1)
        let foot = lush ? 2 : 1
        s.box(x - foot, y - foot, 1, 2 * foot, 2 * foot, z, lush ? 0xE4C397 : 0xA89371)
        let gill: UInt32 = lush ? 0xFFE1AE : 0x98795A
        let edge: UInt32 = lush ? 0xB52D2D : 0x765031
        let crown: UInt32 = lush ? 0xED5138 : 0xA87748
        capBand(&s, x, y, z, r - 1, 1, gill)
        capBand(&s, x, y, z + 1, r, lush && r >= 5 ? 3 : 2, edge)
        let top = z + (lush && r >= 5 ? 4 : 3)
        capBand(&s, x, y, top, r - 1, lush ? 2 : 1, crown)
        guard lush else { return }
        let cream: UInt32 = 0xFFF2CA
        s.box(x - 1, y - 1, top + 2, r >= 6 ? 3 : 1, 2, 1, cream, emission: 18)
        if r >= 5 {
            s.box(x - r + 2, y + 1, top + 2, 2, 2, 1, cream, emission: 18)
            s.box(x + 2, y - r + 1, top + 1, 2, 2, 1, cream, emission: 18)
            s.box(x + 1, y + r - 1, top - 2, 3, 1, 2, cream, emission: 18)
        }
    }

    private static func capBand(_ s: inout CityVoxelStack, _ x: Int, _ y: Int, _ z: Int,
                                _ r: Int, _ height: Int, _ color: UInt32) {
        let bevel = max(1, r / 3)
        s.box(x - r, y - r + bevel, z, r * 2, (r - bevel) * 2, height, color)
        s.box(x - r + bevel, y - r, z, (r - bevel) * 2, r * 2, height, color)
    }

    // MARK: Sky dragon

    // Author in coarse coordinates without making the distant raster
    // sample each horn, rib and wingtip as a fractional pixel.
    static let skySculptDensity = 2
    static let dragonScale: CGFloat = 10 / CGFloat(skySculptDensity)
    static let dragonSwiftScale: CGFloat = 0.55
    private static let dragonStroke = [1, 11, 16, 10, 0, -8, -12, -6]

    private struct SkySculpt {
        var stack = CityVoxelStack()

        mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                          material: CityVoxelMaterial = .matte, emission: UInt8 = 0) {
            let n = CityVoxelFantasy.skySculptDensity
            stack.box(x * n, y * n, z * n, w * n, d * n, h * n, color, material: material, emission: emission)
        }
    }

    static func dragonWing(phase: Double) -> Int { Int(phase * Double(dragonStroke.count)) & (dragonStroke.count - 1) }

    static func dragonKey(wing: Int) -> String { "fantasy.dragon.\(wing)" }

    private static let dragonTail: [(Int, Int, Int, Int)] = [
        (-10, 0, 11, 6), (-17, -3, 11, 5), (-23, -7, 9, 4), (-29, -8, 7, 4),
        (-35, -6, 7, 3), (-40, -2, 8, 2), (-44, 3, 10, 2), (-47, 9, 13, 1), (-48, 14, 16, 1)
    ]

    // Local span knots: (leading, trailing). The scallops terminate each rib.
    private static let dragonWingEdge = [
        (7, -10), (10, -16), (10, -23), (8, -17), (5, -26),
        (2, -20), (-2, -27), (-7, -21), (-12, -13)
    ]

    static func dragon(wing: Int) -> CityVoxelStack {
        var s = SkySculpt()
        let jade: UInt32 = 0x438D67, deep: UInt32 = 0x245A51, light: UInt32 = 0x6DB889
        let gold: UInt32 = 0xDBA649, bright: UInt32 = 0xF8D486
        let (bones, edge) = (CityVoxelMaterial.metal, CityVoxelMaterial.foliage)

        // The belly describes an S all the way to a forked golden tail fin.
        for i in 1..<dragonTail.count {
            let (ax, ay, az, aw) = dragonTail[i - 1]
            let (bx, by, bz, bw) = dragonTail[i]
            let steps = max(ax - bx, abs(by - ay))
            for j in 0..<steps {
                let x = ax + (bx - ax) * j / steps, y = ay + (by - ay) * j / steps
                let z = az + (bz - az) * j / steps, w = aw + (bw - aw) * j / steps
                s.box(x - 2, y - w, z - w / 2, 3, w * 2, w + 1, jade)
                s.box(x - 2, y - w + 1, z - w / 2 - 1, 3, max(1, w * 2 - 2), 2, gold)
                if j == 1 {
                    s.box(x - 1, y - 1, z + (w + 2) / 2, 2, 2, w > 2 ? 3 : 2, bright, material: bones)
                }
            }
        }
        s.box(-50, 12, 16, 3, 7, 2, light)
        s.box(-51, 14, 17, 3, 5, 3, gold, material: bones)
        s.box(-52, 17, 20, 3, 4, 2, bright)
        s.box(-48, 17, 14, 2, 5, 2, bright)

        s.box(-12, -6, 8, 22, 12, 9, jade)
        s.box(-10, -5, 16, 19, 10, 3, light)
        s.box(-10, -5, 6, 18, 10, 3, gold)
        for x in stride(from: -8, through: 7, by: 5) {
            s.box(x, -5, 6, 1, 10, 2, 0xB6793A)
            s.box(x - 1, -1, 19, 3, 2, 3, bright, material: bones)
        }

        // Rising neck, high cheek ridges, long muzzle and swept-back horns.
        s.box(7, -5, 11, 9, 10, 12, jade)
        s.box(13, -4, 16, 8, 8, 11, light)
        s.box(15, -4, 13, 4, 8, 5, gold)
        s.box(18, -6, 21, 9, 12, 9, jade)
        s.box(21, -5, 28, 7, 10, 3, light)
        s.box(25, -4, 24, 8, 8, 4, jade)
        s.box(29, -3, 24, 5, 6, 3, light)
        s.box(24, -4, 21, 9, 8, 3, deep)
        s.box(25, -3, 20, 8, 6, 2, bright)
        for side in [-1, 1] {
            let cheek = side < 0 ? -7 : 5
            let horn = side < 0 ? -7 : 4
            s.box(19, cheek, 23, 7, 2, 4, deep)
            s.box(23, cheek, 27, 4, 2, 3, ink)
            s.box(24, cheek, 28, 2, 2, 2, 0xFFCE65, emission: 105)
            s.box(21, cheek, 30, 7, 2, 1, light)
            s.box(16, horn, 29, 5, 3, 4, gold, material: bones)
            s.box(13, horn + side, 32, 5, 3, 4, gold, material: bones)
            s.box(11, horn + side * 2, 35, 4, 2, 3, bright, material: bones)
            s.box(10, horn + side * 2, 38, 2, 2, 1, bright)
            s.box(30, side < 0 ? -4 : 3, 26, 2, 1, 2, deep)
            s.box(29, side < 0 ? -4 : 3, 21, 1, 1, 2, 0xFFF1BB)
            let knee = side < 0 ? -9 : 6
            for x in [-8, 8] {
                s.box(x, knee, 5, 5, 3, 7, deep)
                s.box(x - 3, knee, 2, 6, 3, 4, jade)
                s.box(x - 4, knee - 1, 2, 3, 5, 2, bright)
            }
        }

        // Two thin, broad sails with bent spars and scalloped trailing edges.
        let lift = dragonStroke[wing]
        for side in [-1, 1] {
            for span in 3...35 {
                let knot = min((span - 3) / 4, dragonWingEdge.count - 2)
                let t = (span - 3) - knot * 4
                let (l0, r0) = dragonWingEdge[knot], (l1, r1) = dragonWingEdge[knot + 1]
                let lead = l0 + (l1 - l0) * t / 4, trail = r0 + (r1 - r0) * t / 4
                let reach = 3 + (span - 3) * (32 - abs(lift) / 2) / 32
                let y = side < 0 ? -reach - 1 : reach
                let z = 14 + lift * (span - 3) / 32
                let chord = lead - trail + 1, split = trail + chord / 3
                s.box(trail, y, z, chord, 1, 2, 0x438D72, material: edge)
                s.box(split, y, z + 1, lead - split + 1, 1, 1, side < 0 ? 0x72BA8E : 0x85CBA2, material: edge)
                s.box(lead - 1, y, z + 1, 3, 1, 2, gold, material: bones)
                for tip in [13, 21, 29] where span <= tip {
                    let x = lead - (chord - 1) * (span - 3) / (tip - 3)
                    s.box(x, y, z + 2, 2, 1, 1, 0xB2B471)
                }
            }
        }
        return s.stack
    }

    // MARK: White swifts riding the dragon's wake

    static func dragonSwiftKey(beat: Int) -> String { "fantasy.dragon.swift.\(beat)" }

    static func dragonSwift(beat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let white: UInt32 = 0xFFFAE8, feather: UInt32 = 0xD5E3DB
        s.box(-4, -1, 2, 7, 3, 3, white)
        s.box(2, -1, 4, 3, 3, 2, white)
        s.box(5, 0, 4, 2, 1, 1, 0xDBAA63)
        s.box(4, -1, 5, 1, 1, 1, ink)
        let lift = [2, 0, -2, -1][beat]
        for side in [-1, 1] {
            s.box(-7, side < 0 ? -2 : 1, 2, 4, 1, 1, feather)
            for i in 0..<4 {
                let y = side < 0 ? -2 - (i + 1) * 2 : 2 + i * 2
                s.box(-i - 2, y, 3 + lift * i / 3, 5 - i, 2, 2, i == 3 ? 0x81939A : feather)
            }
        }
        return s
    }

    // MARK: Perched songbird

    static func birdKey(beat: Int) -> String { "fantasy.bird.\(beat & 1)" }

    static func bird(beat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let peck = beat & 1
        s.box(-2, -1, 1, 4, 3, 3, 0x5E86C2)
        s.box(-1, -1, 1, 3, 3, 1, 0xF2B66D)
        s.box(-3, 0, 2, 1, 1, 1, 0x3C5B8E)
        s.box(1, -1, 3 - peck, 2, 3, 2, 0x5E86C2)
        s.box(3, 0, 3 - peck, 1, 1, 1, 0xF7C548)
        s.box(2, -1, 4 - peck, 1, 1, 1, ink)
        s.box(-1, 0, 0, 1, 1, 1, 0x8A6A3A)
        return s
    }
}
