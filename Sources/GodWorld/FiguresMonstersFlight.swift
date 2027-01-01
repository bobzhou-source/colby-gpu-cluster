import simd
import VoxelEngine
import WorldSim

/// What is thrown, shot and spat. All point along +x around the middle, four turns to a cycle.
extension FiguresMonsters {
    /// End over end: a stick through the middle at the given quarter, `long` each way.
    private static func tumbling(_ s: inout Clay, _ turn: Int, _ long: Float, _ thick: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte) -> P { let d: P = [[1, 0, 0], [0.7, 0, -0.7], [0, 0, -1], [-0.7, 0, -0.7]][turn] * long; s.rope(-d - thick / 2, d - thick / 2, [thick, thick, thick], c, m); return d }
    static func flight(_ s: inout Clay, _ shot: Shot, _ turn: Int) { let b = Float(turn & 1), a = Float(turn) * 0.39
        switch shot {
        case .arrow, .spear:
            let angle = Float(turn - 4) * .pi / 9, u = P(cos(angle), 0, sin(angle)), length: Float = shot == .spear ? 15 : 8
            let tail = -length * u, tip = length * u
            s.rope(tail, tip, [1, 1, 1], 0x995D32, .wood)
            s.rope(tip - u * 3 - 1, tip + u, [3, 3, 3], steel, .metal, to: [1, 1, 1])
            s.rope(tip, tip + u * 2, [1, 1, 1], 0xFFFFFF, .metal)
            if shot == .arrow { s.rope(tail - 1, tail + u * 3 - 1, [3, 3, 3], second, to: [1, 1, 1]); s.rope(tail, tail + u * 3, [1, 1, 1], 0xF7F2E4) }
        case .bullet: s.put(-6, 0, 0, 9, 1, 1, 0xFFE484, .metal); s.put(3, -1, 0, 2, 2, 1, 0xFFFFFF, .metal)
        case .shell: s.put(-5, -1, -1, 9, 3, 3, 0xAE7932, .metal); s.put(4, 0, 0, 2, 1, 1, 0xFFE484, .metal)
        case .bomb: s.ball(.zero, [4, 4, 4], 0x323242, .metal); s.put(-1, 0, 3, 2, 1, 3, 0xFF982C, glow: 220)
        case .stone: s.ball([0, 0, 0], [3, 3, 3], 0x9A9EA8, .stone); s.put(turn < 2 ? 1 : -2, -1, turn & 1 == 0 ? 2 : -3, 2, 3, 1, 0x6E727E, .stone)
        case .bolt: s.path([[-10, 0, 0], [-5, 2 - b * 4, 1], [-1, -1 + b * 2, -1], [4, 2 - b * 3, 1], [8, 0, 0]], [2, 1, 2], 0x8AE8FF, glow: 255); s.path([[-6, 0, 0], [3, 0, 0]], [2, 1, 1], 0xFFFFFF, glow: 255)
        case .fireball: s.ball([1, 0, 0], [4, 4, 4], 0xF2622A, glow: 230); s.ball([2, 0, 0], [3, 3, 4], 0xFFC23A, glow: 255); s.ball([3, 0, 0], [2, 2, 2], 0xFFF6C0, glow: 255); s.path([[-3, -1, 0], [-8, b * 2 - 2, 1 + b]], [3, 3, 3], 0xF2622A, to: [1, 1, 1], glow: 200); s.path([[-3, 0, 1], [-6, 1 - b * 2, 3 - b]], [2, 2, 2], 0xFFC23A, to: [1, 1, 1], glow: 220)
        case .ice: s.path([[-6, -1, -1], [0, -2, -2], [6, 0, 0]], [2, 3, 3], 0x8AD8F7, .glass, to: [2, 1, 1], glow: 80); s.path([[-4, 0, 1], [3, 0, 1]], [2, 1, 1], 0xFFFFFF, glow: 160); s.put(-8, b * 3 - 2, 1 - b * 2, 1, 1, 1, 0xDCF6FF, glow: 120)
        case .orb: s.ball([0, 0, 0], [4, 4, 4], 0x9A4AF0, glow: 220); s.ball([1, 1, 1], [3, 3, 3], 0xE8A0FF, glow: 255); for k in 0..<3 { let g = a + Float(k) * 2.09; s.put(cos(g) * 6, sin(g) * 6, sin(g * 2) * 2, 1, 1, 1, 0xF7D0FF, glow: 255) }
        case .spark: s.put(-1, -1, -1, 3, 3, 3, 0xFFF6C0, glow: 255); for k in 0..<4 { let g = a + Float(k) * 1.57; s.rope([cos(g) * 2, 0, sin(g) * 2], [cos(g) * 5, 0, sin(g) * 5], [1, 1, 1], 0xFFE24A, glow: 255) }; s.put(0, turn & 1 == 0 ? 3 : -3, 0, 1, 1, 1, 0x6AE8FF, glow: 255)
        case .acid: s.ball([1, 0, 0], [3, 3, 3 + b * 0.6], 0x7AE04A, glow: 160); s.put(2, 1, 1, 2, 2, 1, 0xE8FFB0, glow: 200); s.put(-5, -1, b, 3, 2, 2, 0x7AE04A, glow: 140); s.put(-8, b, -1 - b, 2, 1, 1, 0xA8F06A, glow: 140)
        case .web: for k in 0..<4 { let g = a + Float(k) * 0.785, d = P(0, cos(g), sin(g)) * 6; s.rope(-d, d, [1, 1, 1], 0xF7F7FF) }; for r in [Float(2.5), 5] { for k in 0..<8 { let g = a + Float(k) * 0.785, h = g + 0.785; s.rope([0, cos(g) * r, sin(g) * r], [0, cos(h) * r, sin(h) * r], [1, 1, 1], 0xD8DCEC) } }
        case .nut: for k in 0..<3 { let g = a + Float(k) * 1.047, d = P(cos(g), 0, sin(g)) * 2.4; s.rope(-d - [1, 1, 1], d - [1, 1, 1], [3, 3, 3], 0xB8C0CC, .metal) }; s.put(-1, -2, -1, 2, 5, 2, 0x2E3240)
        case .bubble: for k in 0..<10 { let g = Float(k) * 0.628; s.put(cos(g) * 4, sin(g) * 4, -0.5, 1, 1, 1, 0xA8ECFF, .glass, glow: 80); s.put(cos(g) * 4, 0, sin(g) * 4, 1, 1, 1, 0xF0C8FF, .glass, glow: 80); s.put(0, cos(g) * 4, sin(g) * 4, 1, 1, 1, 0xC8FFE8, .glass, glow: 80) }; s.put(1, 1, 2 + b, 2, 2, 1, 0xFFFFFF, glow: 200)
        case .cog: for k in 0..<4 { let g = a * 0.5 + Float(k) * 0.785, d = P(cos(g), 0, sin(g)) * 4.4; s.rope(-d - [1, 1, 1], d - [1, 1, 1], [2, 2, 2], 0xE0A83A, .metal) }; s.put(-2, -1, -2, 4, 2, 4, 0xF7D06A, .metal); s.put(-1, -2, -1, 2, 4, 2, 0x4A3A2A)
        case .beam: s.put(-14, -1, -1, 28, 3, 3, 0xFF4A6A, glow: 255); s.put(-13, 0, -1 + b, 27, 2, 2, 0xFFE8F0, glow: 255); s.put(14, 0, 0, 2, 1, 1, 0xFFFFFF, glow: 255)
        case .snowball: s.ball([0, 0, 0], [3, 3, 3], 0xF7FBFF); s.put(turn < 2 ? 0 : -2, 1, turn & 1 == 0 ? 1 : -2, 2, 2, 1, 0xC8E0F7); s.put(-5, b * 2 - 1, b, 1, 1, 1, 0xF7FBFF); s.put(-7, 1 - b * 2, 1 - b, 1, 1, 1, 0xF7FBFF)
        case .bone: let d = tumbling(&s, turn, 5, 2, bone); for e in [d, -d] { s.put(e.x - 1, -2, e.z - 1, 3, 5, 3, bone) }
        case .bottle: let d = tumbling(&s, turn, 3, 4, 0x6AB07A, .glass); s.put(d.x * 1.7 - 1, -1, d.z * 1.7 - 1, 2, 2, 2, cream); s.put(d.x * 2.4 - 1, -1, d.z * 2.4 - 1, 3, 3, 3, 0xFFB03A, glow: 255); s.put(-d.x * 0.4 - 1, 1, -d.z * 0.4 - 1, 3, 2, 3, 0xF7ECD2) } }
}
