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
        // A fleck is only a texel or two. It starts on the body, never overhead.
        func fall(_ u: Float, _ z: Float, _ c: UInt32, _ delay: Float = 0, _ drift: Float = 0) {
            let v = min(1, max(0, (t - delay) / (1 - delay)))
            dot(u + drift * v, 1 + (z - 1) * (1 - v * v), c, 1, v == 1 ? 1 : 2, 4, 95)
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
                let pose = [ChangeBody.struggle, .blank, .kneel, .fallen][frame]
                s.boxes = pose.boxes
                s.shift(frame == 3 ? -5 : 0, 14, y: -2)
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
            for side in sides { fall(side * 3, 16, 0x941F36, 0.1, side); fall(side * 4, 13, 0x39233B, 0.3, side) }
        case .wolf:
            sweep(t)
            for side in sides {
                fall(side * 3, 19, 0x405173, 0, side * 3)
                fall(side * 4, 17, 0xC9EAFF, 0.3, side)
            }
        case .undead:
            sweep(t * t)
            for side in sides { dot(side * (3 + 3 * t), 2 + 4 * hump, 0x969280, 1, 1, 1, 20) }
        case .monster:
            sweep(t)
            for j in 0..<4 { let k = Float(j); fall(k * 2 - 3, 13 + k, j % 2 == 0 ? 0x9E53D9 : 0xF59CFF, k * 0.14, k - 1) }
        case .stone, .crumble:
            sweep(sign == .stone ? t : 1 - t)
            for side in sides {
                fall(side * 4, 12, 0x717482, 0, side * 2)
                fall(side * 3, 16, 0xCED1CF, 0.35, side)
            }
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
        case .possession:
            for side in sides {
                let z = 4 + t * 15
                dot(side * (4 - t * 2), z, 0x75264E, 2, 2, 4, 35)
                dot(side * (4 - t * 2), z + 1, 0xFF64A8, 1, 1, 5, 220)
            }
        case .release:
            for side in sides { fall(side * 2, 20, 0x7BE4EA, 0, side * 4); fall(side, 18, cream, 0.25, side * 4) }
        case .spell:
            // A cold splinter of light at the point of impact, then blue sparks.
            for side in sides {
                fall(side, 14, 0x47C5FF, 0, side * 5)
                fall(side * 2, 12, 0xD7FDFF, 0.2, side)
            }
        case .curse:
            for side in sides {
                let h = 18 - 15 * t, u = side * (3 + sin(t * 6) * 1.5)
                dot(u, h, 0x421B63, 2, 2, 4, 35); dot(u - side, h + 2, 0xBC54E7, 1, 2)
            }
        case .blessing:
            for j in 0..<5 { let k = Float(j); fall(k * 2 - 4, 21 - abs(k - 2), j % 2 == 0 ? gold : cream, k * 0.12) }
        case .soul:
            // Last breath, the only thing that rises: a thin translucent-looking
            // thread drawn out of the chest, breaking apart as it disappears.
            let u = sin(t * 6) * 2, h = 4 + t * 15
            dot(u, h, 0xEDFFF7, frame < 5 ? 2 : 1, 2, 1, 210)
            if frame < 7 { dot(u - 1, h - 2, 0x85DDDE, 1, 2, 1); dot(u - 2, h - 3, 0xC2FDF2, 1, 1, 1) }
        case .oath:
            // A sash is pinned across the chest during the bow.
            let h = 12 + 4 * t
            for j in -2...2 { let k = Float(j); dot(k, h - k, j == 0 ? gold : 0x4163D1, 1, 2, 4) }
        case .revolt:
            for j in -2...2 { let k = Float(j); fall(k, 15 - k, j == 0 ? dark : 0xE93427, abs(k) * 0.1, k) }
        case .wedding:
            for side in sides { fall(side * 2, 15, 0xFF97A5, 0.1, side * 3); fall(side * 3, 14, cream, 0.25, side) }
            dot(1, 12 + 2 * hump, gold, 2, 1, 4, 230)
        case .betrayal:
            for side in sides { fall(side, 15, 0xC61D38, 0, side * 4); fall(side * 2, 14, 0xFFB998, 0.2, side) }
        case .secret:
            // A hand drawn up to the ear, then held over the mouth.
            let u = 5 - 4 * t, z = 15 + 4 * hump
            dot(u, z, 0xFAD69A, 2, 2, 4, 45); dot(u, z - 2, 0x845342, 2, 2, 4, 25)
            fall(3, 17, 0xFFF4A0, 0.2, 1)
        case .friend:
            for side in sides { dot(side * (4 - 3 * hump), 13 + hump * 2, 0xE9975C, 2, 2, 4, 50) }
            fall(2, 14, 0x489CAA, 0.1, 2)
        case .gift:
            dot(0, 11 + 2 * hump, 0xE95945, 2, 2); dot(1, 12 + 2 * hump, gold, 1, 2, 6)
        case .theft:
            dot(-1, 12 - 3 * t, 0xAD691D, 2, 2, 4, 65); dot(0, 13 - 3 * t, gold, 1, 1)
        case .belief:
            for side in sides { fall(side * 2, 16, 0x5895DD, 0, -side); fall(side * 3, 12, 0xEFDCC3, 0.2, -side) }
        case .rite:
            for side in sides { fall(side * 4, 11, 0xED6725, 0, side); fall(side * 3, 10, gold, 0.25, side * 2) }
        case .level:
            for side in sides { dot(side * 3, 10 + t * 6, gold, 2, 1); dot(side * 2, 11 + t * 6, 0xFFF5B6, 1, 1) }
        case .heal:
            for side in sides { let h = 4 + 13 * t; dot(side * (3 - hump), h, 0x47C789, 2, 2); dot(side, h + 1, 0xBBFFA2, 1, 1) }
        case .claim:
            // A stake pressed into the soil, short enough to sit below a knee.
            dot(5, 1, 0x875032, 1, 6 - t * 3, 1, 25); dot(5, 7 - t * 3, 0xE2B485, 2, 1, 1)
        case .forge:
            for j in 0..<4 { let k = Float(j); fall(3, 10 - k, j == 1 ? 0xFFEBAB : gold, k * 0.12, k - 1) }
        case .hunger:
            for side in sides { dot(side * (4 - 2 * hump), 9 + t, 0xE87632, 2, 1); dot(side * (3 - hump), 11, 0xBB602B, 1, 1) }
        case .meal:
            let z = 12 + t * 6
            dot(2, z, 0xA5522D, 2, 2); dot(2, z + 1, 0xFDD476, 2, 1, 6); fall(2, 14, cream, 0.2, 2)
        case .chat:
            fall(2, 18, 0xFDF0D9, 0, 3); fall(3, 17, 0xEAC099, 0.3, 1)
        case .touch:
            for side in sides { dot(side * 4, 16 - 9 * t, 0xFFE4BB, 2, 2); dot(side * 3, 17 - 9 * t, cream, 1, 1) }
        case .brood:
            for side in sides { fall(side * 2, 8, 0xF5DAA3, 0, side * 3); fall(side * 3, 7, cream, 0.15, side) }
        }
        return s.boxes
    }
}
