import simd
import VoxelEngine

/// A strip of small, lit voxel models for each gesture. Screen-right goes down
/// the x, -y diagonal. The near edge sits over the clothes, not inside them.
enum ChangeArt {
    static let kind: UInt8 = 254
    static let count = 8
    static let costume: CrowdCostume = {
        let strips = Change.allCases.map { sign in (0..<count).map { "realm.change.\(sign).\($0)" } }
        var c = CrowdCostume(kind: kind, posture: 0, frames: strips, cloth: [[0xBF344C, 0x472D4B]])
        c.shines = true; c.ownLegs = true; return c
    }()
    static let models: [SceneChange] = Change.allCases.flatMap { sign in
        costume.frames[Int(sign.rawValue)].enumerated().map { SceneChange.define($0.element, draw(sign, $0.offset)) }
    }
    static func colour(_ s: Change) -> UInt32 {
        switch s {
        case .face, .unmask: 0x70F1D9
        case .vampire: 0xF14662
        case .wolf: 0xA5CBFF
        case .undead: 0xB1F281
        case .stone, .crumble: 0xDADBD4
        default: 0xD190FF
        }
    }
    static func draw(_ sign: Change, _ frame: Int) -> [Box] {
        let t = Float(frame) / Float(count - 1), hump = 4 * t * (1 - t), sides: [Float] = [-1, 1]
        let cream: UInt32 = 0xFFF1C6, gold: UInt32 = 0xFFB22E, dark: UInt32 = 0x2C2039
        var s = FiguresMonsters.Clay()
        func dot(_ u: Float, _ z: Float, _ c: UInt32, _ width: Float = 2, _ height: Float = 2, _ front: Float = 5, _ light: UInt8 = 160) {
            let x = (u * 0.7 + front).rounded(), y = (-u * 0.7 + front).rounded()
            s.put(x - floor(width / 2), y - floor(width / 2), z + 13.5 + front * 1.23, width, width, height, c, glow: light)
        }
        func line(_ u: Float, _ z: Float, _ radius: Int, _ c: UInt32) {
            for j in -radius...radius { dot(u + Float(j) * 1.4, z, c) }
        }
        func sweep(_ v: Float) {
            let h = 1 + v * 21
            for j in -3...3 { dot(Float(j) * 1.4, h, j == 0 ? cream : colour(sign), 1, 1, 4, 115) }
        }
        switch sign {
        case .face, .unmask:
            sweep(sign == .face ? t : 1 - t)
            for side in sides { dot(side * (2 + t * 3), 1 + (1 - t) * 6, 0x73A9A6, 1, 1, 1, 40) }
        case .struggle:
            for side in sides { dot(side * (2 + 4 * t), 1 + 2 * hump, 0xD9B27E, 1, 1, 1, 10) }
        case .smile:
            let w: Float = frame == 0 || frame == 7 ? 2 : 4
            s.put(3, -w / 2, 32, 2, w, 2, dark)
            s.put(5, -w / 2, 33, 1, w, 1, 0xE2FFDC, glow: 160)
            if frame > 2 && frame < 6 { for side in sides { s.put(4, side * 2, 34, 2, 1, 1, 0x7EFFD3, glow: 235) } }
        case .scrap:
            if frame <= 3 {
                s.boxes = (frame == 0 ? ChangeBody.blank : frame == 1 ? .kneel : .fallen).boxes
                s.shift(frame < 2 ? 0 : 5, 14, y: -2)
            }
            let z = max(0, 11 - 5 * Float(frame)), w: Float = frame < 6 ? 6 : frame == 6 ? 4 : 2
            s.put(-3, -2, z + 14, w, 4, 1, CrowdCostume.coat)
            s.put(-2, -1, z + 15, w - 1, 2, 1, CrowdCostume.coat)
            if frame < 7 { s.put(-3, 0, z + 15, 1, 1, 1, cream); s.put(0, 1, z + 15, 2, 2, 1, CrowdCostume.coat) }
        case .fold, .unfold:
            let f = sign == .fold ? t : 1 - t
            for side in sides { dot(side * (3 + f * 4), 1 + hump * 2, sign == .fold ? 0xAB815A : 0xB89365, 1, 1, 0, 0) }
        case .vampire:
            sweep(t)
            for side in sides {
                let u = side * (4 + 5 * hump)
                dot(u, 3 + t * 12, 0x371E3D, 3, 7 + 6 * hump, 3, 20)
                dot(u - side * 2, 6 + t * 12, 0xCB2844, 2, 5 + 5 * hump)
                dot(side * 2, 16 + 4 * t, cream, 1, 3)
            }
        case .wolf:
            sweep(t)
            for side in sides { for j in 0..<3 {
                let k = Float(j), z = 4 + t * 18 - k * 2, u = side * (5 + k * 2)
                dot(u, z, 0x405173, 3, 4, 2, 25); dot(u, z + 3, 0xC9EAFF, 2, 2 + k, 3)
            } }
        case .undead:
            sweep(t * t)
            for side in sides { dot(side * (3 + 3 * t), 2 + 4 * hump, 0x969280, 1, 1, 1, 20) }
        case .monster:
            sweep(t)
            for side in sides { for j in 0..<3 {
                let a = t * 4 + Float(j) * 1.4
                dot(side * 8 * sin(a), 2 + t * 16 + Float(j) * 4, j == 0 ? 0xF59CFF : 0x9E53D9, 3, 3, 4 * cos(a))
            } }
        case .stone, .crumble:
            let v = sign == .stone ? t : 1 - t
            sweep(v)
            for side in sides { for j in 0..<3 {
                let u = side * (5 + (1 - v) * Float(3 + j)), z = max(1, 18 * v + Float(j * 4 - 7))
                dot(u, z, 0x717482, 3, 3, 2, 5); dot(u, z + 3, 0xCED1CF, 3, 1, 2, 35)
            } }
        case .drink, .breath:
            let dye: UInt32 = sign == .drink ? 0xAA1834 : 0xC5C0CE
            for j in 0..<3 {
                let y = Float(j), v = min(1, max(0, (t - y * 0.12) * 1.7))
                if v > 0 || j == 0 { s.put(2 + y, 3, 14 + 13 * (1 - v * v), v == 1 ? 2 : 1, 1, v == 1 ? 1 : 2, dye, glow: 35) }
            }
        case .illness:
            let v = Float(frame % 4) / 3
            for j in 0..<3 {
                let k = Float(j)
                s.put(8 + k + v * 4, k - 1, 14 + 13 * (1 - v * v) - k, 1, 1, 1, 0x8FA943, glow: 50)
            }
        case .possession, .release:
            let v = sign == .possession ? t : 1 - t
            for side in sides {
                let u = side * (5 + (1 - v) * 3), z = 24 + (1 - v) * 9
                dot(u, z - 10 * v, sign == .possession ? 0xD43E99 : 0x7BE4EA, 1, 10 * v + 1)
                if sign == .release { dot(u, 12 + 4 * v, 0xFFF6DF, 1, 4 * v) }
                dot(u, z, dark, 3, 5, 5, 20); dot(u - side, z + 1, 0xFF7EBD, 2, 2, 6)
            }
            if sign == .possession { line(0, 28 + 6 * (1 - v), 4, 0x762953) }
        case .spell:
            for j in 0..<8 {
                let a = Float(j) * 0.785 + t * 0.6, u = cos(a) * (3 + t * 9), z = 15 + sin(a) * (4 + t * 9)
                dot(u, z, 0x47C5FF, 3, 3); dot(u, z + 1, 0xD7FDFF, 2, 2, 6)
            }
        case .curse:
            for side in sides { for j in 0..<6 {
                let v = Float(j), h = 23 - t * 18 + v, u = side * (5 + sin(v + t * 5) * 2)
                dot(u, h, 0x421B63, 2, 3, 4, 40)
                if j % 2 == 1 { dot(u + side * 2, h + 1, 0xBC54E7, 2, 3) }
            } }
        case .blessing:
            for j in 0..<12 {
                let a = Float(j) * 0.524, z = 31 - 6 * t + sin(a) * 2
                dot(cos(a) * 7, z, j % 3 == 0 ? cream : gold, 2, 2, 4, 245)
            }
            for side in sides { dot(side * 7, 18 - 12 * t, cream, 1, 6) }
        case .soul:
            let u = sin(t * 6) * 4, z = 4 + t * 27
            dot(u, z, 0x85DDDE, 5, 6, 2); dot(u, z + 2, 0xEDFFF7, 4, 5, 3, 225)
            for side in sides { dot(u + side, z + 4, 0x396B86, 1, 2, 4, 60); dot(u + side * 4, z + 1 + 2 * hump, 0xBAFFF8) }
            dot(u - 1, z - 2, 0x8AD2DE); dot(u - 3, z - 4, 0xC2FDF2, 1, 1)
        case .oath, .revolt:
            let z = sign == .oath ? 11 + t * 16 : 28 - t * 12
            dot(6, 2, 0x926740, 1, z, 2, 35); dot(6, z + 2, gold)
            for j in 0..<4 {
                let v = Float(j), h = sign == .oath ? z + sin(t * 6 + v) : z - v * t
                dot(7 + v * 1.5, h - 4, sign == .oath ? 0x4163D1 : 0xE93427, 2, 5)
                dot(7 + v * 1.5, h, sign == .oath ? cream : dark, 2, 1)
            }
        case .wedding:
            for side in sides { for j in 0..<10 {
                let a = Float(j) * 0.628
                dot(side * (7 - 5 * t) + cos(a) * 3, 20 + hump * 8 + sin(a) * 3, side < 0 ? 0xFF97A5 : gold, 2, 2)
            } }
        case .betrayal:
            for side in sides { for j in 0..<4 {
                let v = Float(j), gap = v == 3 ? t * 5 : 0
                dot(side * (6 + gap - v), 16 + v * 2 - 9 * t, v == 3 ? 0xFFB998 : 0xD94559, 3, 2)
            }; dot(side * 8 * t, 23 + 6 * hump, 0xFFE5A6, 2, 3) }
        case .secret:
            for side in sides { for j in 0..<4 {
                let v = Float(j), h = 21 + hump * 5 + v * (1 - t)
                dot(side * (5 + v), h, 0xFAD69A, 2, 5, 4, 80); dot(side * (5 + v), h + 2, 0x845342, 2, 1)
            } }
            dot(0, 24 + 6 * hump, 0xFFF4A0, 2, 5)
        case .friend:
            for side in sides { let u = side * (7 - 5 * hump); dot(u, 18 + hump * 8, 0xE9975C, 3, 4); dot(u, 21 + 8 * hump, 0xFFE4BA, 3, 2); dot(u + side * 3, 17 + 8 * hump, 0x489CAA, 3, 3) }
        case .gift:
            let z = 12 + 11 * hump
            dot(0, z, 0xE95945, 5, 6); line(0, z + 5, 2, 0xFF8971); dot(0, z, gold, 2, 7, 7)
            for side in sides { dot(side * 2, z + 7, cream) }
        case .theft:
            let z = 12 + 9 * hump
            dot(0, z, 0xAD691D, 4, 5, 4, 65); dot(1, z + 1, gold, 3, 4); dot(1, z + 3, cream, 1, 2, 6)
            for j in 0..<3 { dot(Float(-4 - j * 2), z - Float(j), gold, 1, 1) }
        case .belief, .rite:
            for j in 0..<7 {
                let a = Float(j) * 0.9 + t * 3, r: Float = sign == .rite ? 11 : 7
                let z = (sign == .rite ? 1 + 8 * hump : 24 - 13 * t) + 3 * sin(a)
                dot(cos(a) * r, z, sign == .rite ? 0xED6725 : 0xEFDCC3, 2, 4, sin(a) * 6)
                dot(cos(a) * r, z + 4, sign == .rite ? gold : 0x5895DD, 2, 2, sin(a) * 6)
            }
        case .level:
            for side in sides { for j in 0..<4 {
                let v = Float(j), h = 6 + t * 15 + v * 2
                dot(side * (5 + v - 2 * hump), h, gold, 3, 3)
                dot(side * (6 + v - 2 * hump), h + 2, 0xFFF5B6, 2, 1)
            } }
        case .heal:
            for j in 0..<5 {
                let k = Float(j), a = t * 5 + k * 1.3, u = cos(a) * 8, h = 5 + t * 10 + k * 3
                dot(u, h, 0x47C789, 3, 3, sin(a) * 6)
                dot(u + 1, h + 2, 0xBBFFA2, 2, 2, sin(a) * 6)
            }
        case .claim:
            let z = 12 * (1 - t)
            dot(8, z, 0x875032, 2, 10, 1, 25)
            line(8, z + 8, 2, 0xE2B485); line(8, z + 6, 2, 0xBC7D4D)
            dot(8, z + 8, 0xFFE788, 2, 2, 6)
        case .forge:
            dot(7, 10, 0x5C7181, 4, 2); dot(7, 12 + 7 * hump, 0xCBDCE0, 3, 3)
            for j in 0..<4 { dot(5 + Float(j) * 2, 10 + Float(j) * hump * 3, gold, 1, 2) }
        case .hunger:
            for side in sides { for j in 0..<3 { dot(side * (5 + 4 * t), 9 + Float(j) * 2 + Float(j % 2) * hump, 0xE87632, 2, 1) } }
        case .meal:
            let z = 11 + t * 7
            dot(5, z, 0xA5522D, 3, 3); dot(5, z + 2, 0xFDD476, 3, 2); dot(7, z - 4 * t, cream, 1, 1)
        case .chat:
            for j in 0..<3 { dot(5 + Float(j) * 2 + t * 3, 18 + Float(j) * 2 + hump, 0xFDF0D9, 1, 2) }
        case .touch:
            for side in sides { dot(side * 6, 26 - 18 * t, 0xFFE4BB, 2, 5); dot(side * 5, 24 - 18 * t, cream, 2, 2) }
        case .brood:
            for side in sides { dot(side * (4 + t * 5), 2 + 8 * hump, 0xF5DAA3, 3, 5); dot(side * (4 + t * 5), 6 + 8 * hump, cream, 2, 2) }
        }
        return s.boxes
    }
}
