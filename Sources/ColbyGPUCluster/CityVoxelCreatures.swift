import SwiftUI

enum CityVoxelKaiju {
    /// Swept body bounds include the raised crest, wagging tip and lifted toes.
    /// The transient breath effect is culled separately from the hit target.
    static func bounds(at point: CGPoint) -> CGRect {
        CGRect(x: point.x - 76, y: point.y - 115, width: 152, height: 145)
    }
}

/// The two patrol directions are mirror images in projection: swapping world
/// X and Y preserves depth. Local +X is the muzzle, +Y the camera-side flank.
private struct KaijuRig {
    static let density = CityScale.groundTexelsPerWorldUnit / CityScale.kaijuScale
    let pose: CityWhimsy.KaijuPose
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

    @MainActor init(_ pose: CityWhimsy.KaijuPose, _ frame: CityVoxelFrame, still: Bool) {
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
        let night = Float(frame.sample.night)
        power = (0.18 + 0.86 * Float(charge) + 0.46 * Float(rear)) * (1 + 0.42 * night)
    }

    func world(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SIMD3<Float> {
        let dx = (side > 0 ? x : y) / Self.density
        let dy = (side > 0 ? y : x) / Self.density
        return SIMD3(Float(pose.x + dx), Float(pose.y + dy), Float(z / Self.density))
    }

    func point(_ x: CGFloat = 0, _ y: CGFloat = 0, _ z: CGFloat = 0) -> CGPoint {
        let p = world(x, y, z)
        return IsoProjection.project(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z))
    }

    var headLift: CGFloat { heave * 1.32 + rear * 6 }
    var headShift: CGFloat { -rear * 2 + sin(clock) * pose.liveliness }
    var mouth: SIMD3<Float> { world(36 + headShift, 1, 65 + headLift) }
    /// A skyward beam leaves the jaws forward and up, then rises clear of
    /// the brow, so the column never paints across the face.
    var beamElbow: SIMD3<Float> {
        sky > 0 ? world(36 + headShift + 22 * sky, 1, 65 + headLift + 24 * sky) : mouth
    }
    var beamTip: SIMD3<Float> {
        if sky > 0 { return world(36 + headShift + 22 * sky, 1, 65 + headLift + 220 * sky) }
        return world(36 + headShift + 73 * beam, 1 - 14 * beam, 65 + headLift + 58 * beam)
    }
}

/// Each articulated piece is sliced once, independently of the animation
/// clocks. Coordinates are six sculpting texels per world unit.
private struct KaijuSculpt {
    private var stack = CityVoxelStack()
    private static let teal: UInt32 = 0x467874
    private static let deep: UInt32 = 0x32585A
    private static let jade: UInt32 = 0x5C9186
    private static let ink: UInt32 = 0x202737
    private static let ivory: UInt32 = 0xFFF1C7

    /// Horizontal chords: a core, then two short flanks with their own
    /// rounded normals. Break up the hide in staggered groups of scales.
    private mutating func oval(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int,
                               _ color: UInt32, step: Int = 2, scales: Bool = false,
                               breast: Bool = false, glow: UInt8 = 0) {
        for k in stride(from: -rz, to: rz, by: step) {
            let height = min(step, rz - k)
            let v = (Float(k) + Float(height) * 0.5) / Float(rz)
            let ring = 1 - v * v
            let extent = max(1, Int((Float(rx) * sqrt(ring)).rounded()))
            for i in stride(from: -extent, to: extent, by: step) {
                let width = min(step, extent - i)
                let u = (Float(i) + Float(width) * 0.5) / Float(rx)
                let t = sqrt(max(0, ring - u * u))
                var depth = max(1, Int((Float(ry) * t).rounded()))
                var tone = color
                let row = z + k
                if breast {
                    let band = (row + 3) % 8
                    if band < 2 { tone = 0xB4AD83; depth = max(1, depth - 1) }
                    else if band < 4 { tone = 0xF6EBC0 }
                    else { tone = row > 37 ? 0xE9DBAC : 0xD4C89E }
                } else if scales {
                    let tile = (x + i + 120 + (row / 4 & 1) * 2) / 4
                    let mark = (tile * 37 + row / 4 * 71 + tile * row / 4) & 31
                    if mark < 4 { tone = Self.deep }
                    if mark >= 28 { tone = Self.jade; depth += 1 }
                }
                let nx = u * Float(ry) / Float(rx), nz = v * Float(ry) / Float(rz)
                let inner = depth * 2 / 3
                if inner > 0 {
                    stack.box(x + i, y - inner, row, width, inner * 2, height, tone,
                              emission: glow, normal: SIMD3(nx, 0, nz))
                }
                for sign in [-1, 1] {
                    stack.box(x + i, y + (sign > 0 ? inner : -depth), row, width, depth - inner, height, tone,
                              emission: glow, normal: SIMD3(nx, Float(sign) * t, nz))
                }
            }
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
    func gatherKaijuLights(into field: CityVoxelFrame, pose: CityWhimsy.KaijuPose) {
        let rig = KaijuRig(pose, field, still: reduceMotion)
        let cyan: UInt32 = 0x39E6FF
        field.emit(rig.world(-11 + rig.headShift, 5, 98 + rig.headLift), cyan, 8, rig.power)
        field.emit(rig.world(-27, 6, 51 + rig.heave), cyan, 11, rig.power)
        field.emit(rig.world(-39, 10 + rig.wag, 21), cyan, 7, rig.power * 0.84)
        if rig.beam > 0 {
            field.emit(rig.mouth, 0x8AFAFF, 8, 1.65 * rig.power)
            field.emit(rig.beamTip, cyan, 12, 1.5 * rig.power * Float(rig.beam))
        }
    }

    func drawVoxelKaiju(context: inout GraphicsContext, pose: CityWhimsy.KaijuPose) {
        guard let frame = voxelFrame else { return }
        let rig = KaijuRig(pose, frame, still: reduceMotion)
        let scale = CityScale.kaijuScale
        let base = rig.point()
        func step(_ near: Bool) -> (phase: CGFloat, x: CGFloat, lift: CGFloat, lane: CGFloat, swing: CGFloat) {
            let phase = (pose.step + (near ? 0.5 : 0)).truncatingRemainder(dividingBy: 1)
            let travel = phase < 0.5 ? -cos(phase * 2 * .pi) : 3 - 4 * phase
            let lift = max(0, sin(phase * 2 * .pi)) * pose.liveliness
            let swing = sin(rig.clock) * pose.liveliness * (near ? 1 : -1)
            return (phase, travel * pose.stride * KaijuRig.density, lift * 6, near ? 15 : -15, swing)
        }
        if let lighting = shadowLighting {
            // Opaque limb silhouettes union inside the transparency group;
            // apply the celestial opacity exactly once to the whole animal.
            var cast = context
            cast.opacity *= lighting.shadowOpacity
            cast.drawLayer { group in
                @MainActor func silhouette(_ key: String, _ anchor: CGPoint, _ build: () -> CityVoxelStack) {
                    drawVoxelShadow(context: &group, key: "kaiju.\(key)", at: anchor, angle: rig.angle,
                                    scale: scale, layer: .opaqueCast, build: build)
                }
                silhouette("trunk", base, KaijuSculpt.trunk)
                drawVoxelShadow(context: &group, key: "kaiju.head.\(rig.open)", at: rig.point(rig.headShift),
                                angle: rig.headAngle, scale: scale, layer: .opaqueCast) { KaijuSculpt.skull(open: rig.open) }
                silhouette("tip.\(rig.side)", rig.point(0, rig.curl)) { KaijuSculpt.tail(tip: true, side: rig.side) }
                silhouette("tail.\(rig.side)", rig.point(0, rig.wag)) { KaijuSculpt.tail(tip: false, side: rig.side) }
                for near in [false, true] {
                    let limb = step(near)
                    let side = near ? rig.side : -rig.side
                    silhouette("leg", rig.point(limb.x, limb.lane), KaijuSculpt.leg)
                    silhouette("arm.\(side).\(rig.open)", rig.point(2 * limb.swing)) {
                        KaijuSculpt.arm(side: side, raised: rig.open)
                    }
                }
            }
            for near in [false, true] {
                let limb = step(near)
                drawVoxelShadow(context: &context, key: "kaiju.leg", at: rig.point(limb.x, limb.lane), angle: rig.angle,
                                scale: scale, elevation: Int(limb.lift.rounded()), layer: .contact, build: KaijuSculpt.leg)
            }
            return
        }
        func piece(_ key: String, _ anchor: CGPoint, angle: Int? = nil, _ build: () -> CityVoxelStack) {
            drawVoxel(context: &context, key: "kaiju.\(key)", at: anchor, angle: angle ?? rig.angle,
                      lightCenter: base, scale: scale, build: build)
        }
        let tip = rig.point(0, rig.curl, rig.curl * 0.38)
        let root = rig.point(0, rig.wag, rig.heave * 0.28)
        piece("tip.\(rig.side)", tip) { KaijuSculpt.tail(tip: true, side: rig.side) }
        piece("tail.\(rig.side)", root) { KaijuSculpt.tail(tip: false, side: rig.side) }
        func limbs(_ near: Bool) {
            let (phase, x, lift, lane, swing) = step(near)
            let foot = rig.point(x, lane, lift)
            piece("leg", foot, KaijuSculpt.leg)
            if !reduceMotion, pose.stride > 0, pose.state != .stormFlinch, phase >= 0.5, phase < 0.72 {
                CityWeatherFX.drawArrivalDust(context: &context, at: rig.point(x + 15, lane),
                                              progress: Double((phase - 0.5) / 0.22))
                CityFantasyFX.drawStompRing(context: &context, at: rig.point(x + 15, lane),
                                            progress: Double((phase - 0.5) / 0.22))
            }
            let side = near ? rig.side : -rig.side
            piece("arm.\(side).\(rig.open)", rig.point(2 * swing, 0, rig.heave + swing * 3)) {
                KaijuSculpt.arm(side: side, raised: rig.open)
            }
        }
        limbs(false)
        piece("trunk", rig.point(0, 0, rig.heave), KaijuSculpt.trunk)
        limbs(true)
        piece("head.\(rig.open)", rig.point(rig.headShift, 0, rig.headLift), angle: rig.headAngle) {
            KaijuSculpt.skull(open: rig.open)
        }
        if rig.beam > 0 {
            func screen(_ p: SIMD3<Float>) -> CGPoint { IsoProjection.project(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z)) }
            let mouthPoint = screen(rig.mouth), elbow = screen(rig.beamElbow), tip = screen(rig.beamTip)
            var glow = context
            glow.blendMode = .screen
            let phase = CGFloat(frame.time.truncatingRemainder(dividingBy: 1)) * 2 * .pi
            var core = Path(), sparks = Path()
            var segments: [(CGPoint, CGPoint)] = [(elbow, tip)]
            if hypot(elbow.x - mouthPoint.x, elbow.y - mouthPoint.y) > 0.5 { segments.insert((mouthPoint, elbow), at: 0) }
            for (index, (from, to)) in segments.enumerated() {
                let dx = to.x - from.x, dy = to.y - from.y
                CityWeatherFX.drawAtomicBeam(context: &context, mouth: from, direction: CGVector(dx: dx, dy: dy),
                                             length: hypot(dx, dy), time: frame.time, intensity: Double(rig.beam))
                // Step along the beam's major axis so a skyward beam stays a
                // continuous column of texels instead of a broken dotted line.
                let vertical = abs(dy) > abs(dx)
                let steps = max(1, Int(max(abs(dx), abs(dy)) / 1.25))
                for i in 0...steps {
                    let t = CGFloat(i) / CGFloat(steps)
                    let x = (from.x + t * dx).rounded(), y = (from.y + t * dy).rounded()
                    let wave = sin(phase * 2 - t * 23)
                    let width = 2 + wave.rounded()
                    core.addRect(vertical ? CGRect(x: x - width, y: y - 1, width: width * 2 + 1, height: 3)
                                          : CGRect(x: x - 1, y: y - width, width: 3, height: width * 2 + 1))
                    if index == segments.count - 1, i.isMultiple(of: 3) {
                        let offset = sin(phase + t * 47) * (5 + t * 5)
                        sparks.addRect(CGRect(x: x, y: y + offset.rounded(), width: 2, height: 2))
                    }
                }
            }
            glow.fill(core, with: .color(Color(red: 0.54, green: 0.99, blue: 1)))
            glow.fill(sparks, with: .color(.cyan))
            if !reduceMotion, let progress = pose.roarProgress {
                CityWeatherFX.drawRoarShockwave(context: &context, center: base, progress: progress)
            }
        }
    }
}
