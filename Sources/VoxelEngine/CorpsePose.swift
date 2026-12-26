import simd

/// How the dead lie. A corpse is one stretched-out figure taken apart at neck, waist, shoulders, elbows, hips and knees, and laid down again piece by piece:
/// `CrowdBody.health` picks one of 256 generated skeletons, `yaw` any of 256 directions. Nothing here is drawn beforehand, so a thousand bodies cost no memory.
///
/// Bits of the number: 6-7 how it lies (0 back, 1 front, 2 left side, 3 right side), 5 thrown rather than crumpled, 0-4 the variant.
public enum CorpsePose {
    public static let count = 256
    public static func lies(_ n: Int) -> Int { n >> 6 & 3 }
    /// Pieces, in the order of the shader's table. The last two are what lies loose on either side of the body and never leaves the ground.
    static let chest = 0, pelvis = 1, head = 2, arm = 3, fore = 5, thigh = 7, shin = 9, litter = 11, pieces = 13
    /// Where each piece is on the stretched-out figure, in texels. The figure is built with a gap between them.
    static let room: [(low: SIMD3<Float>, high: SIMD3<Float>)] = [
        ([-1.5, -4.4, 0], [7.4, 4.4, 7.5]), ([-5.4, -4.4, 0], [-1.5, 4.4, 7.5]), ([7.6, -4.4, 0], [15, 4.4, 9]),
        ([4.5, -7.5, 7.6], [9.5, -4.5, 12]), ([4.5, 4.5, 7.6], [9.5, 7.5, 12]), ([-2.5, -7.5, 7.6], [4.5, -4.5, 12]), ([-2.5, 4.5, 7.6], [4.5, 7.5, 12]),
        ([-10.5, -4.4, 0], [-5.4, 0.5, 7.5]), ([-10.5, 0.5, 0], [-5.4, 4.4, 7.5]), ([-18, -4.4, 0], [-10.5, 0.5, 7.5]), ([-18, 0.5, 0], [-10.5, 4.4, 7.5]),
        ([-14, -14, 0], [20, -4.4, 7.5]), ([-14, 4.4, 0], [20, 14, 7.5])]
    /// The flesh itself, without the air around it.
    static let solid: [(low: SIMD3<Float>, high: SIMD3<Float>)] = [
        ([-1, -3, 1], [7, 4, 6]), ([-5, -3, 1], [-2, 3, 4]), ([8, -3, 1], [14, 3, 7]),
        ([5, -7, 8], [9, -5, 11]), ([5, 5, 8], [9, 7, 11]), ([-2, -7, 8], [4, -5, 10]), ([-2, 5, 8], [4, 7, 10]),
        ([-10, -3, 1], [-6, 0, 4]), ([-10, 1, 1], [-6, 4, 4]), ([-17, -3, 1], [-11, 0, 5]), ([-17, 1, 1], [-11, 4, 5])]

    /// Where a piece has gone: from the stretched-out figure to the body, whose waist is the origin and whose head is towards +x.
    struct Placed { var turn: simd_float3x3, move: SIMD3<Float>
        func callAsFunction(_ p: SIMD3<Float>) -> SIMD3<Float> { turn * p + move } }

    static let table: [[Placed]] = (0..<count).map(make)

    /// What of a room is looked for on screen: the flesh with a little air, and all of the room for what lies loose, which the shader cuts to the figure's own size.
    static var drawn: [(low: SIMD3<Float>, high: SIMD3<Float>)] { room.indices.map { k in guard k < litter else { return room[k] }; var high = simd_min(solid[k].high + 1.2, room[k].high); if k < head { high.z = room[k].high.z }
        return (simd_max(solid[k].low - 1.2, room[k].low), high) } }

    /// For the shader: the rooms, then for every skeleton and piece the way back to the stretched-out figure, then what is drawn of the rooms.
    static func packed() -> [SIMD4<Float>] { room.flatMap { [SIMD4($0.low, 0), SIMD4($0.high, 0)] } + table.joined().flatMap { p in
        [p.turn.columns.0, p.turn.columns.1, p.turn.columns.2].map { SIMD4($0, -simd_dot($0, p.move)) } } + drawn.flatMap { [SIMD4($0.low, 0), SIMD4($0.high, 0)] } }

    static func corners(_ k: Int, _ p: Placed) -> [SIMD3<Float>] { let b = solid[k]; return (0..<8).map { p([$0 & 1 == 0 ? b.low.x : b.high.x, $0 & 2 == 0 ? b.low.y : b.high.y, $0 & 4 == 0 ? b.low.z : b.high.z]) } }
    static func lowest(_ k: Int, _ p: Placed) -> Float { corners(k, p).reduce(Float.infinity) { min($0, $1.z) } }

    private static func about(x a: Float) -> simd_float3x3 { .init([1, 0, 0], [0, cos(a), sin(a)], [0, -sin(a), cos(a)]) }
    private static func about(z a: Float) -> simd_float3x3 { .init([cos(a), sin(a), 0], [-sin(a), cos(a), 0], [0, 0, 1]) }

    /// How high the top of a piece is over a spot, 0 where it is not.
    private static func top(_ k: Int, _ p: Placed, _ q: SIMD2<Float>) -> Float { let o = p.turn.transpose * (SIMD3(q.x, q.y, 40) - p.move), d = p.turn.transpose * SIMD3(0, 0, -1); var near = -Float.infinity, far = Float.infinity
        for a in 0..<3 { if abs(d[a]) < 1e-5 { if o[a] < solid[k].low[a] || o[a] > solid[k].high[a] { return 0 }; continue }
            let u = (solid[k].low[a] - o[a]) / d[a], v = (solid[k].high[a] - o[a]) / d[a]; near = max(near, min(u, v)); far = min(far, max(u, v)) }
        return near < far ? 40 - near : 0 }

    /// What each piece is gone with, bit for bit as in `CrowdBody.flags`; the shader has the same list.
    private static let goneWith: [UInt16] = [32, 0, 33, 34, 36, 34, 36, 8, 16, 8, 16]
    /// How high body number `id` is over a spot in its own frame, in texels; 0 beside it. `lost`: what has come off.
    public static func top(_ id: Int, _ q: SIMD2<Float>, lost: UInt16) -> Float { let pieces = table[id]; var high: Float = 0
        for k in 0..<litter where goneWith[k] & lost == 0 { high = max(high, top(k, pieces[k], q)) }; return high }

    private static func make(_ id: Int) -> [Placed] {
        var state = UInt64(id + 1) &* 0x9E3779B97F4A7C15
        /// Evenly between two numbers.
        func u(_ a: Float, _ b: Float) -> Float { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ z >> 30) &* 0xBF58476D1CE4E5B9; z = (z ^ z >> 27) &* 0x94D049BB133111EB; z ^= z >> 31; return a + (b - a) * Float(z >> 40) / 16777216 }
        let deg = Float.pi / 180, how = lies(id), thrown = id & 32 != 0, onSide = how > 1, front: Float = how == 2 ? 1 : -1
        var out = [Placed](repeating: .init(turn: matrix_identity_float3x3, move: .zero), count: pieces)
        /// Puts a point of the piece at a place, then lets the piece down onto the ground.
        func lay(_ k: Int, _ turn: simd_float3x3, _ point: SIMD3<Float>, at: SIMD2<Float>) { var p = Placed(turn: turn, move: .zero); let q = p(point); p.move = [at.x - q.x, at.y - q.y, 0]; p.move.z = -lowest(k, p); out[k] = p }
        let roll = (onSide ? front * -90 : 0) + (onSide ? u(-18, 18) : u(-13, 13)), bend = u(-1, 1) * (thrown ? 14 : 30), hips = -bend * 0.6 + u(-10, 10)
        lay(chest, about(z: bend * deg) * about(x: roll * deg), [-0.5, 0.5, 3], at: .zero)
        lay(pelvis, about(z: hips * deg) * about(x: (roll + u(-1, 1) * (thrown ? 30 : 18)) * deg), [-2.5, 0, 2.5], at: .zero)
        let neck = out[chest]([6.4, 0.5, 3]); lay(head, about(z: (bend + u(-48, 48)) * deg) * about(x: (roll + (onSide ? u(-24, 24) : u(-62, 62))) * deg), [8, 0, 3.5], at: [neck.x, neck.y])

        /// Swings a limb about its upper end until it rests on the ground or on the pieces named. Returns where its other end came to lie.
        func limb(_ k: Int, from joint: SIMD3<Float>, towards heading: Float, roll: Float, on under: [Int]) -> SIMD3<Float> { let b = solid[k], y = (b.low.y + b.high.y) / 2, z = (b.low.z + b.high.z) / 2, long = b.high.x - b.low.x, flat = heading * deg
            func placed(_ tilt: Float, _ joint: SIMD3<Float>) -> Placed { let x = -SIMD3(cos(flat) * cos(tilt), sin(flat) * cos(tilt), sin(tilt)), across = SIMD3(sin(flat), -cos(flat), 0), turn = simd_float3x3(x, across, simd_cross(x, across)) * about(x: roll * deg)
                return .init(turn: turn, move: joint - turn * SIMD3(b.high.x - 0.4, y, z)) }
            var joint = joint; joint.z = max(joint.z, joint.z - lowest(k, placed(0, joint)))
            func rests(_ tilt: Float) -> Bool { let p = placed(tilt, joint); guard lowest(k, p) >= -0.01 else { return false }
                let half = abs(p.turn.columns.1.z) * (b.high.y - b.low.y) / 2 + abs(p.turn.columns.2.z) * (b.high.z - b.low.z) / 2
                for t in [0.6, 0.8, 1] as [Float] { let q = p([b.high.x - long * t, y, z]); for n in under where q.z - half < top(n, out[n], [q.x, q.y]) - 0.7 { return false } }
                return true }
            var low = -72 * deg, high = 60 * deg; if rests(low) { high = low } else { for _ in 0..<9 { let mid = (low + high) / 2; if rests(mid) { high = mid } else { low = mid } } }
            var p = placed(high, joint); p.move.z -= min(0, lowest(k, p)); out[k] = p; return p([b.low.x + 0.4, y, z]) }

        let folded = u(0, 1) < 0.5 ? 0 : 1
        for i in 0...1 { let k: Float = i == 0 ? -1 : 1, way = onSide ? front : k
            // 0 lies along the body towards the feet, 90 straight out, 180 past the head. The forearm adds to it, less than 0 brings the hand back to the belly.
            var out1: Float, turn: Float
            if onSide { out1 = u(35, 140); turn = u(-25, 100) } else if thrown { out1 = u(50, 168); turn = u(-40, 60) } else if u(0, 1) < 0.45 { out1 = u(25, 62); turn = -u(70, 125) } else { out1 = u(12, 85); turn = u(15, 130) }
            let base = bend + 180, upper = onSide && k == -front, shoulder = out[chest]([6, k > 0 ? 4.6 : -3.6, 3.5])
            let elbow = limb(arm + i, from: shoulder, towards: base - way * out1, roll: u(-20, 20), on: upper ? [chest] : [])
            _ = limb(fore + i, from: elbow, towards: base - way * (out1 + turn), roll: u(-25, 25), on: [chest, pelvis, head] + (i == 1 ? [fore] : [])) }
        // The lower leg of the two first, so that the upper can rest on it.
        for i in onSide && front > 0 ? [1, 0] : [0, 1] { let k: Float = i == 0 ? -1 : 1, way = onSide ? front : k, first = i == (onSide && front > 0 ? 1 : 0)
            var out1: Float, knee: Float
            if onSide { out1 = u(0, 85); knee = -u(8, 120) } else if thrown { out1 = u(6, 46); knee = u(-55, 6) } else if i == folded { out1 = u(32, 86); knee = -u(55, 135) } else { out1 = u(-3, 20); knee = u(-28, 8) }
            let base = hips + 180, other = i == 0 ? 1 : 0, hip = out[pelvis]([-4.6, k > 0 ? 2.4 : -1.6, 2.5])
            let end = limb(thigh + i, from: hip, towards: base - way * out1, roll: u(-15, 15), on: first ? [] : [thigh + other, shin + other])
            _ = limb(shin + i, from: end, towards: base - way * (out1 + knee), roll: u(-30, 30), on: first ? [] : [thigh + other, shin + other]) }
        for i in 0...1 { out[litter + i].turn = about(z: (bend + u(-16, 16)) * deg) }
        return out }
}
