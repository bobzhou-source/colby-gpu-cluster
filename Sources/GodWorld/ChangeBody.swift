import simd
import VoxelEngine
import WorldSim

/// Full poses for contact the ordinary walk and strike cycles cannot make. A pose
/// uses the real row (and remains pickable); only the discarded suit is an extra.
enum ChangeBody: UInt8, CaseIterable {
    case grasp, struggle, blank, kneel, fallen, thief, straighten, lean, drink, limp, wipe, cough, coughAgain, twitch, halfUp, wrap, bundle, closed
    static let posture: UInt8 = 31
    static let costume: CrowdCostume = {
        var c = CrowdCostume(kind: BodyKind.shapeshifter.rawValue, posture: posture,
          frames: allCases.map { ["realm.contact.\($0)"] }, cloth: [[0xB85338, 0x37465A]])
        c.ownLegs = true; return c
    }()
    static let models: [SceneChange] = allCases.map { .define("realm.contact.\($0)", $0.boxes) }
    var boxes: [Box] {
        typealias P = SIMD3<Float>
        var s = FiguresMonsters.Clay()
        let coat = CrowdCostume.coat, trousers = CrowdCostume.trousers
        let wax: UInt32 = 0xF7EBD7, ink: UInt32 = 0x281F2D, hair: UInt32 = 0x673B29, wine: UInt32 = 0xAB263D, cape: UInt32 = 0x302739
        if self == .wrap || self == .bundle || self == .closed {
            let height: Float = self == .wrap ? 21 : self == .closed ? 14 : 8
            let width: Float = self == .wrap ? 5 : self == .closed ? 4 : 3
            let z: Float = self == .wrap ? 1 : 2
            s.robe(0, top: height + z, low: z, from: [2, 3], to: [width - 1, width], cape, hem: wine)
            s.path([[1, -2, height + z - 2], [2, 1, height / 2 + z], [width - 2, 1, z]], [1, 2, 2], wine)
            s.pair(0, 1, height + z - 1, 2, 1, 3, ink)
            if self == .wrap { s.mid(-2, 19, 5, 6, 4, ink); s.pair(2, 1, 19, 1, 1, 1, wax) }
            return s.boxes
        }
        let vampire = self == .lean || self == .drink || self == .wipe
        let stolen = self == .blank || self == .kneel || self == .fallen
        let thief = self == .grasp || self == .thief || self == .straighten
        let ill = self == .cough || self == .coughAgain
        let skin: UInt32 = vampire || thief || stolen ? wax : self == .limp ? 0xDBC9C3 : ill ? 0xBAC48B : 0xE1A576
        let sleeve = vampire ? cape : coat
        let hip: Float = switch self { case .kneel, .halfUp: 4; case .limp, .coughAgain: 6; case .thief, .cough, .drink: 7; default: 9 }
        let bend: Float = switch self { case .lean, .cough: 4; case .drink, .coughAgain, .halfUp: 6; case .struggle, .blank, .limp: -2; case .thief, .kneel: 3; default: 0 }
        let neck = hip + (abs(bend) >= 4 ? 6 : 8), half: Float = thief ? 2 : 3
        if hip == 4 { s.pair(-5, 1, 0, 8, 2, 2, trousers); s.pair(0, 1, 1, 3, 2, 3, trousers) }
        else {
            for side in [Float(-3), 1] {
                let foot: Float = side < 0 ? -1 : 1
                s.path([[-1, side, hip - 1], [8 - hip, side, hip / 2], [foot - 1, side, 0]], [2, 2, 2], trousers)
                s.put(foot - 1, side, 0, 3, 2, 1, ink)
            }
        }
        for j in 0..<4 {
            let x = (Float(j) + 1) * bend / 4, z = hip + Float(j) * (neck - hip) / 4
            s.mid(x - 2, z, 4, half * 2, 3, j == 0 ? ink : sleeve)
        }
        if vampire {
            s.robe(-1, top: neck, low: 2, from: [2, 4], to: [3, 6], cape, hem: wine, sway: [-2, 0])
            s.pair(bend - 3, 3, neck - 2, 3, 2, 5, wine)
        }
        let hx = bend + (ill ? 2 : self == .drink ? 1 : 0)
        let hz = neck + (self == .thief ? 2 : ill || self == .drink || self == .limp ? -1 : 0)
        s.mid(bend - 1, neck - 1, 3, 3, 4, skin)
        s.mid(hx - 3, hz, 6, 6, 6, skin)
        let cap = vampire ? ink : hair
        s.mid(hx - 3, hz + 5, 6, 6, 2, cap); s.mid(hx - 3, hz + 1, 2, 6, 5, cap)
        s.pair(hx - 2, 3, hz + 3, 2, 1, 3, cap)
        if thief { s.mid(hx + 3, hz, 1, 1, 6, 0xA0404B) }
        if !stolen { s.eyes(hx + 3, hz + 3, 1, vampire ? 0xCF2941 : ink, size: [1, ill ? 1 : 2]); s.mid(hx + 3, hz + 1, 1, ill ? 2 : 1, 1, ink) }
        for side in [Float(-1), 1] {
            let y = side < 0 ? -half - 2 : half, a = P(bend, y, neck - 2)
            let hand: P = switch self {
            case .grasp: [10, y, 19]
            case .struggle: side < 0 ? [-4, -9, 20] : [3, 8, 23]
            case .blank: [1, y * 2, 15]
            case .lean, .drink: [9, y, neck - 3]
            case .wipe: side < 0 ? [2, y, 8] : [4, -2, neck + 1]
            case .cough, .coughAgain: side < 0 ? [hx + 3, -1, hz] : [4, 2, hip + 1]
            case .twitch: side < 0 ? [5, y - 2, 14] : [0, y + 1, 9]
            case .halfUp: [10, y, 2]
            case .fallen: [-1, y * 2, 10]
            default: [bend + 1, y, max(0, neck - 9)]
            }
            let elbow = (a + hand) / 2 + P(self == .wipe ? 4 : 1, side, self == .grasp ? -2 : -1)
            s.path([a, elbow, hand], [2, 2, 2], sleeve)
            s.put(hand.x, hand.y, hand.z, 2, 2, 2, skin)
            if self == .grasp { s.put(11, hand.y, hand.z - 1, 2, 2, 4, wax) }
            if self == .drink || self == .lean {
                for i in 0..<6 {
                    let q = Float(i), top = neck - (i > 3 ? 2 : 0), low = 2 + q
                    s.put(q * 2 - 1, side < 0 ? -6 : 4, low, 2, 2, top - low, i == 5 ? wine : cape)
                }
            }
        }
        if self == .fallen || self == .twitch { s.lieBack() }
        return s.boxes
    }
}
