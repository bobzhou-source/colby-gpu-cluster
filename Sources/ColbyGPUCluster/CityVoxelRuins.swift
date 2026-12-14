import CoreGraphics
import Foundation

enum RuinTier: Int, Comparable, Sendable {
    case quarantined, abandoned, collapsed

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var dark: Bool { self >= .abandoned }

    static let quarantineSeconds: TimeInterval = 18
    static let cascadeSeconds: TimeInterval = 30

    static func tier(for plot: CityPlot, recent: Self? = nil) -> Self? {
        let node = plot.node
        // State and flags may come from sinfo shorthand or the structured feed.
        // A closed lot alone says nothing: unknown allocation, reservations and
        // a routine restart are not demolition evidence.
        let state = node.state.lowercased()
        let label = node.stateLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let flags = state.split { $0 == "+" || $0 == "," }.map {
            $0.drop(while: \.isWhitespace).prefix { $0.isLetter || $0 == "_" }
        }
        if state.contains("*") || flags.contains(where: { ["down", "not_responding", "no_resp", "fail", "failing"].contains($0) })
            || ["down", "not responding", "not_responding", "failed", "failing"].contains(label) { return .collapsed }

        if recent == .collapsed { return .collapsed }

        if flags.contains("maint") || label == "maintenance" { return .quarantined }
        if flags.contains(where: { ["draining", "drng"].contains($0) }) { return .quarantined }
        if flags.contains(where: { ["drained", "drned", "power_down", "powered_down", "offline"].contains($0) })
            || label == "powered down" || label == "offline" { return .abandoned }
        // Some feeds label both occupied DRAIN and an evicted DRAIN
        // "Draining". Prefer scheduler flags and the actual allocation.
        if flags.contains("drain") || label == "drain" || label == "draining" {
            let active = node.jobs.contains { $0.state == "RUNNING" || $0.state == "COMPLETING" }
                || node.gres.contains { ($0.used ?? 0) > 0 } || (node.cpu?.allocated ?? 0) > 0
            return active ? .quarantined : .abandoned
        }
        return recent
    }

    /// Index local damage once per director frame; each job can affect
    /// several plots, but duplicates cannot turn a single fault into a cascade.
    static func recentTiers(events: [StampedWorldEvent], at date: Date) -> [String: Self] {
        var tiers: [String: Self] = [:]
        var faults: [String: Set<String>] = [:]
        for entry in events {
            let age = date.timeIntervalSince(entry.date)
            guard age >= 0, age < cascadeSeconds,
                  case let .jobFailedOrCancelled(job, ids, reason) = entry.event else { continue }
            let terminal = reason.split(whereSeparator: { $0 == "+" || $0.isWhitespace }).first?.uppercased()
            // Routine cancellations, time limits, and preemption can trigger an
            // inspection, not a structural failure. Count unexpected faults only.
            let unexpected = terminal != "CANCELLED" && terminal != "CANCELED"
                && terminal != "TIMEOUT" && terminal != "PREEMPTED"
            for id in ids where tiers[id] != .collapsed {
                if unexpected {
                    faults[id, default: []].insert(job.id)
                    if faults[id, default: []].count >= 3 {
                        tiers[id] = .collapsed
                        faults.removeValue(forKey: id)
                        continue
                    }
                }
                if age < quarantineSeconds { tiers[id] = .quarantined }
            }
        }
        return tiers
    }
}

/// Static damage shared by a pavilion's lit stamp and its cast-shadow model.
/// All model coordinates remain in the pavilion's local texel grid.
enum CityVoxelRuins {
    static let cavity: UInt32 = 0x282e39
    static let splinter: UInt32 = 0x856447
    static let amberCloth: UInt32 = 0xF4B733
    static let leaf: UInt32 = 0x4b694a

    static func apron(of plot: CityPlot) -> CGRect {
        CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).insetBy(dx: -3.5, dy: -3.5)
    }

    private static let barricadeObstacles: Set<CityOccupancy.Tag> = [
        .road, .avenue, .river, .bridge, .parkingLot, .parkingDriveway, .plot, .building, .shop,
        .tree, .lamp, .intersection, .prop, .parkedCar, .fixture
    ]

    /// Prefer the front curb, sliding along it rather than blocking a car
    /// berth or a permanent prop. Keep the complete model outside the plinth.
    static func barricadeAnchor(for plot: CityPlot, occupancy: CityOccupancy) -> CGPoint? {
        let midX = plot.x + plot.w / 2
        let half = CityScale.world(CityVoxelProps.barricadeLength / 2)
        let back = CityScale.world(CityVoxelProps.barricadeDepth / 2)
        let right = CityScale.world(CityVoxelProps.barricadeConeX + 6)
        let front = max(back, CityScale.world(CityVoxelProps.barricadeConeY + 6))
        let width = half + right
        let y = plot.y + plot.d + back + 0.06
        for index in 0..<7 {
            let offset = CGFloat((index + 1) / 2) * (width + 0.04) * (index.isMultiple(of: 2) ? 1 : -1)
            let x = midX + offset
            guard x - half > plot.x, x + right < plot.x + plot.w else { continue }
            let extent = CGRect(x: x - half, y: y - back, width: width, height: back + front)
            if occupancy.isClear(rect: extent, blockedBy: barricadeObstacles) { return CGPoint(x: x, y: y) }
        }
        return nil
    }

    static let char: UInt32 = 0x342D2F
    static let burntTimber: UInt32 = 0x614034
    static let ironFlange: UInt32 = 0x976049
    static let ember: UInt32 = 0xEA5D2D
    static let emberCore: UInt32 = 0xFFAD55

    /// An open shell: walls have real thickness, holes traverse that thickness,
    /// and the rear wall and low floor are visible *behind* them. No intact
    /// core, roof, glass, or equipment is constructed underneath the ruin.
    struct Collapse {
        let span: CityVoxelBuildings.RoofSpan
        let bottom: Int
        let seed: UInt32

        private var height: Int { max(16, span.z - bottom) }
        private var thickness: Int { min(16, max(4, min(span.w, span.d) / 13)) }
        private var floor: Int { bottom + 3 }
        private var x1: Int { span.x + span.w }
        private var y1: Int { span.y + span.d }

        var ashMouth: SIMD3<Int> {
            SIMD3(span.x + span.w * 36 / 100, y1 - thickness / 3, floor + 11)
        }

        private func top(x: Int, y: Int, tooth: Int) -> Int {
            let u = (x - span.x) * 100 / span.w, v = (y - span.y) * 100 / span.d
            let skew = 36 + Int(seed % 13)
            let diagonal = 95 - (u * skew + v * (76 - skew)) / 100
            let chip = tooth * 419 &+ Int(seed >> 10)
            return bottom + height * max(9, diagonal + (chip % 17 - 8)) / 100
        }

        func dress(_ stack: inout CityVoxelStack, details: Bool = true) {
            stack.box(span.x, span.y, bottom, span.w, span.d, 3, char, material: .stone, ao: 75)
            for face in 0..<4 { wall(&stack, face: face) }
            guard details else { return }

            // One half-floor survived where it is still keyed into two walls.
            let deck = bottom + height * 39 / 100
            let deckW = span.w * 46 / 100
            for tooth in 0..<4 {
                let start = deckW * tooth / 4, end = deckW * (tooth + 1) / 4
                let run = span.d * (48 - 8 * tooth + 4 * (tooth % 2)) / 100
                stack.box(span.x + start, span.y, deck - 4, end - start, run, 5,
                          tooth.isMultiple(of: 2) ? 0x514443 : 0x624D45, material: .stone, ao: 34)
            }

            for index in 0..<3 {
                let x = span.x + span.w * (20 + index * 20) / 100
                let z = top(x: x, y: span.y, tooth: index) - height / 11
                let from = SIMD3(x, span.y + thickness / 2, z)
                let to = SIMD3(x + span.w / (index == 0 ? 11 : 8),
                               span.y + span.d * (68 + index * 8) / 100,
                               max(floor + 9, z - height * (30 + index * 7) / 100))
                member(&stack, from: from, to: to, breadth: max(4, thickness * 2 / 3), steel: index != 1)
            }
            let y = span.y + span.d * 47 / 100
            let z = top(x: span.x, y: y, tooth: 5) - height / 13
            member(&stack, from: SIMD3(span.x + thickness / 2, y, z),
                   to: SIMD3(span.x + span.w * 64 / 100, y + span.d / 8, floor + 12),
                   breadth: max(4, thickness / 2), steel: false)

            let mouth = ashMouth
            pile(&stack, x: mouth.x, y: mouth.y, z: floor,
                 width: min(span.w / 2, 62), depth: min(span.d / 3, 43),
                 rise: min(height / 4, 22), seed: seed)
        }

        private func wall(_ stack: inout CityVoxelStack, face: Int) {
            let alongX = face < 2
            let street = face.isMultiple(of: 2)
            let length = alongX ? span.w : span.d
            let plane = alongX ? (street ? y1 : span.y) : (street ? x1 : span.x)
            let divisions = min(18, max(6, length / max(6, thickness)))
            for index in 0..<divisions {
                let a = length * index / divisions, b = length * (index + 1) / divisions
                let center = (a + b) / 2
                let high = top(x: alongX ? span.x + center : plane,
                               y: alongX ? plane : span.y + center, tooth: index + face * 23)
                let roll = Int(seed >> 11) &+ index &* 119 &+ face &* 19

                // Multiple non-rectangular blowouts. Their ends bite through
                // the whole masonry section, including the inner char lining.
                let holeCenter = face == 0 ? 35 : face == 2 ? 59 : 60
                let holeWidth = street ? (face == 0 ? 21 : 23) : 10
                let distance = abs(center * 100 / length - holeCenter)
                let opening = distance <= holeWidth
                let sill = opening ? bottom + height * (3 + distance / 4 + roll % 6) / 100 : high
                let lintel = bottom + height * ((street ? 53 : 59) - distance * 2 / 3 - roll % 12) / 100
                let foot = min(sill, high)
                let crown = max(foot, min(high, lintel))
                func section(_ low: Int, _ top: Int) {
                    guard low < top else { return }
                    let outside: UInt32 = switch roll % 7 {
                    case 0: 0x776252
                    case 1, 2: 0x65544A
                    case 3: 0x4B403A
                    default: 0x574846
                    }
                    let offset = roll % 3
                    let p = street ? plane - thickness : plane + offset
                    let deep = thickness - offset
                    if alongX {
                        stack.box(span.x + a, p, low, b - a, deep, top - low, outside, material: .stone, ao: 27)
                        stack.box(span.x + a, street ? p : p + deep - 2, low, b - a, 2, top - low,
                                  char, material: .stone, ao: 68)
                    } else {
                        stack.box(p, span.y + a, low, deep, b - a, top - low, outside, material: .stone, ao: 27)
                        stack.box(street ? p : p + deep - 2, span.y + a, low, 2, b - a, top - low,
                                  char, material: .stone, ao: 68)
                    }
                }
                section(bottom + 3, foot)
                if opening { section(crown, high) }
                let z = (opening ? foot : high) - 2
                let chipped = max(2, (b - a) * 2 / 3)
                let outside = street ? plane - roll % 3 : plane
                if z > bottom + 3 {
                    if alongX {
                        stack.box(span.x + a, outside - 3, z, chipped, 5, 3, 0x8D7460, material: .stone, ao: 35)
                    } else {
                        stack.box(outside - 3, span.y + a, z, 5, chipped, 3, 0x8D7460, material: .stone, ao: 35)
                    }
                }
            }
        }

        private func member(_ stack: inout CityVoxelStack, from: SIMD3<Int>, to: SIMD3<Int>,
                            breadth: Int, steel: Bool) {
            let steps = 9
            func bent(_ index: Int) -> SIMD3<Int> {
                let kink = index < 4 ? index : max(0, 8 - index)
                return SIMD3(from.x + (to.x - from.x) * index / steps,
                             from.y + (to.y - from.y) * index / steps,
                             from.z + (to.z - from.z) * index / steps - kink * max(1, height / 60))
            }
            for index in 0..<steps {
                let a = bent(index), b = bent(index + 1)
                let x = min(a.x, b.x), y = min(a.y, b.y)
                let w = abs(b.x - a.x) + breadth, d = abs(b.y - a.y) + breadth
                let z = min(a.z, b.z)
                let h = abs(a.z - b.z) + breadth
                let material: CityVoxelMaterial = steel ? .metal : .wood
                stack.box(x, y, z, w, d, h, steel ? 0x493D3D : burntTimber, material: material, ao: 40)
                stack.box(x - 1, y - 1, z + h - 1, w + 2, d + 2, 2,
                          steel ? ironFlange : 0x835845, material: material)
                if steel {
                    stack.box(x - 1, y - 1, z, w + 2, d + 2, 2, 0x72534A, material: .metal)
                }
            }
            if !steel {
                stack.box(to.x + 1, to.y + 1, to.z - 2, 2, 3, 7, splinter, material: .wood)
                stack.box(to.x + 4, to.y + 3, to.z + 1, 2, 2, 4, splinter, material: .wood)
            }
        }
    }

    /// Interlocking masonry cores, broken slab chunks, and hot fractures.
    /// Units and datum are native texels, the same on the sidewalk as indoors.
    private static func pile(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int,
                             width: Int, depth: Int, rise: Int, seed: UInt32) {
        let w = max(8, width), d = max(8, depth), h = max(5, rise)
        stack.box(x - w / 2, y - d / 2, z, w, d, max(2, h / 4), 0x50443F, material: .stone, ao: 45)
        stack.box(x - w / 3, y - d / 3, z + h / 4, w * 2 / 3, d * 2 / 3, h / 2,
                  0x69554A, material: .stone, ao: 29)
        for index in 0..<12 {
            let roll = seed &+ UInt32(index) &* 0x9E37_79B9
            let px = x + (Int(roll % 25) - 12) * w / 30
            let py = y + (Int((roll >> 9) % 23) - 11) * d / 27
            let inside = abs(px - x) < w / 3 && abs(py - y) < d / 3
            let pz = z + (inside ? h * 3 / 4 : h / 4)
            let bw = max(4, w * (17 + Int((roll >> 18) % 25)) / 100)
            let bd = max(4, d * (17 + Int((roll >> 27) % 20)) / 100)
            let bh = 3 + Int((roll >> 25) % 7)
            let stone: UInt32 = switch index % 4 {
            case 0: 0x887363
            case 1: 0xB19A7F
            case 2: 0x67514B
            default: 0x4E4340
            }
            stack.box(px - bw / 2, py - bd / 2, pz, bw, bd, bh, stone, material: .stone, ao: 40)
            stack.box(px - bw / 3, py - bd / 4, pz + bh, max(2, bw / 2), max(2, bd / 2), 2,
                      index.isMultiple(of: 3) ? 0xA58A72 : 0x795F53, material: .stone)
            if index % 3 != 2 {
                stack.box(px, py, pz + bh + 2, 3 + index % 4, 3, 2, ember, material: .stone, emission: 166)
                stack.box(px + 1, py, pz + bh + 4, 2, 2, 1, emberCore, material: .stone, emission: 220)
            }
        }
    }

    /// At a plot lip the two linked heaps rest on different planes: a tall
    /// podium core and a lower debris fan that has fallen onto the curb.
    static func fallout(seed: UInt32, side: Bool, drop: Int, scale: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let inner = max(8, scale / 2)
        pile(&stack, x: side ? -inner : 0, y: side ? 0 : -inner, z: 0,
             width: side ? scale : scale * 2, depth: side ? scale * 2 : scale,
             rise: scale * 55 / 100, seed: seed)
        if drop > 0 {
            let lip = max(4, scale / 5)
            pile(&stack, x: side ? lip : scale / 3, y: side ? scale / 3 : lip, z: -drop,
                 width: side ? scale / 2 : scale, depth: side ? scale : scale / 2,
                 rise: scale / 3, seed: seed ^ 0xBB67_AE85)
        }
        return stack
    }

    /// Silo staves and band fragments still follow the round plinth.
    static func siloRing(_ stack: inout CityVoxelStack, radius: Int, eave: Int, seed: UInt32) {
        let pitch = max(4, radius * 22 / 100)
        let rings = 32
        for index in 0..<rings {
            let angle = Double(index) * 2 * .pi / Double(rings)
            let x = Int((cos(angle) * Double(radius - pitch / 2)).rounded())
            let y = Int((sin(angle) * Double(radius - pitch / 2)).rounded())
            let hash = (Int(seed % 53) + index * 39) % 23
            let near = x > 0 && y > 0
            let h = eave * max(5, 54 - (x + y) * 27 / max(1, radius) + hash - 11) / 100
            let color: UInt32 = index.isMultiple(of: 3) ? 0x755344 : burntTimber
            let dropped = near && index > 2 && index < 7
            stack.box(x - pitch / 2, y - pitch / 2, 4, pitch, pitch, dropped ? 6 : h, color, material: .wood, ao: 49)
            if !dropped && h > 22 {
                for z in stride(from: 19, to: h, by: max(18, eave / 5)) {
                    stack.box(x - pitch / 2 - 1, y - pitch / 2 - 1, z, pitch + 2, pitch + 2, 3,
                              ironFlange, material: .metal)
                }
            }
        }
        pile(&stack, x: 2, y: radius / 4, z: 4, width: radius, depth: radius / 2,
             rise: 12, seed: seed)
    }

    /// Charcoal apertures have a few irregular surviving glass teeth; just two
    /// rough salvaged planks leave a visible black opening instead of a shutter.
    static func window(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, side: Bool,
                       x: Int, z: Int, width: Int, height: Int, sequence: Int, relief: Int = 10) {
        guard width >= 3, height >= 4 else { return }
        func face(_ u: Int, _ v: Int, _ w: Int, _ h: Int, offset: Int, depth: Int,
                  color: UInt32, material: CityVoxelMaterial, ao: UInt8 = 0) {
            let offset = offset * relief / 10
            let depth = min(relief - offset, max(1, depth * relief / 10))
            let px = span.x + (side ? span.w + offset : x + u)
            let py = span.y + (side ? x + u : span.d + offset)
            stack.box(px, py, z + v, side ? depth : w, side ? w : depth, h, color, material: material, ao: ao)
        }
        face(-2, -2, width + 4, height + 5, offset: 0, depth: 3, color: 0x66574e, material: .wood)
        face(0, 0, width, height, offset: 3, depth: 2, color: cavity, material: .matte, ao: 70)
        let from = sequence.isMultiple(of: 2) ? 1 : width - 2
        for tooth in 0..<min(4, height / 3) {
            let piece = max(1, min(width / 3, 5) - tooth)
            let u = from == 1 ? from : from - piece + 1
            face(u, height - 2 - tooth * 2, piece, 2, offset: 5, depth: 1, color: 0x637d7c, material: .glass)
        }
        let plank = height >= 25 ? 5 : 3
        for step in 0..<4 {
            let along = (width + 3) * step / 4
            let end = (width + 3) * (step + 1) / 4
            let rise = (height - plank) * (sequence.isMultiple(of: 2) ? step + 1 : 4 - step) / 6
            face(along - 2, rise, end - along + 1, plank, offset: 6, depth: 3,
                 color: step.isMultiple(of: 2) ? splinter : 0x936e50, material: .wood)
        }
        if height >= 18 && !sequence.isMultiple(of: 3) {
            face(1, height * 3 / 4, width + 1, 4, offset: 8, depth: 2, color: 0x6c503c, material: .wood)
        }
    }

    static func wall(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, bottom: Int,
                     side: Bool, seed: UInt32, tier: RuinTier, relief: Int = 14) {
        let length = side ? span.d : span.w
        let height = span.z - bottom
        guard height >= 12, length >= 15 else { return }
        func face(_ along: Int, _ z: Int, _ w: Int, _ h: Int, offset: Int, depth: Int,
                  _ color: UInt32, _ material: CityVoxelMaterial) {
            let offset = offset * relief / 14
            let depth = min(relief - offset, max(1, depth * relief / 14))
            let x = span.x + (side ? span.w + offset : along)
            let y = span.y + (side ? along : span.d + offset)
            stack.box(x, y, z, side ? depth : w, side ? w : depth, h, color, material: material)
        }
        let width = tier == .abandoned ? 3 : 1
        let steps = min(10, max(3, height / (tier == .quarantined ? 20 : 7)))
        let jump = min(7, max(2, length / (steps + 4)))
        let root = length * (side ? 58 : 73) / 100
        let originZ = span.z - min(9, height / 3)
        let extent = height * (tier == .abandoned ? 3 : 1) / 5
        let pigment: UInt32 = tier == .quarantined ? 0x6C625C : cavity
        var previous = root + jump
        for step in 0..<steps {
            let z = originZ - extent * step / steps
            let foot = originZ - extent * (step + 1) / steps
            let x = max(0, root - step * jump / 2 + (step.isMultiple(of: 3) ? jump : -jump / 2))
            face(min(x, previous), z - width + 1, abs(x - previous) + width, width, offset: 6, depth: 2, pigment, .stone)
            face(x, foot, width, z - foot + 1, offset: 6, depth: 2, pigment, .stone)
            if tier.dark && step % 3 == 1 {
                let tip = max(0, x - jump)
                face(tip, foot, x - tip + 2, width, offset: 6, depth: 2, 0x51474b, .stone)
            }
            previous = x
        }
        guard tier.dark else { return }
        let vine = min(length - 9, max(4, length * (side ? 24 : 13) / 100))
        let clusters = min(14, max(2, height / 7))
        for step in 0..<clusters {
            let sway = Int((seed >> (step % 5 * 5)) % 7) - 3
            let z = bottom + step * 5
            let x = max(0, min(length - 9, vine + sway + step / 3))
            face(x + 2, z, 3, 7, offset: 7, depth: 3, 0x3d523b, .foliage)
            if step % 3 != 1 {
                face(x, z + 2, 9 - step % 4, 5, offset: 8, depth: 5,
                     step.isMultiple(of: 3) ? leaf : 0x648052, .foliage)
            }
        }
    }

    /// A four-frame hanging cloth, with its peg fixed to the host wall.
    static func ribbon(phase: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-6, -3, -2, 12, 6, 3, splinter, material: .wood)
        for fold in 0..<6 {
            let sway = [0, 1, 0, -1][(phase + fold / 2) & 3] * fold / 2
            stack.box(-5 + sway, 2 + abs(sway), -5 * (fold + 1), 10 - fold,
                      3, 5, fold % 3 == 1 ? 0xB17B39 : amberCloth)
        }
        stack.box(0, 3, -33, 2, 2, 3, amberCloth)
        return stack
    }

    static func rubbleChip(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, seed: UInt32) {
        let w = 6 + Int(seed % 6)
        stack.box(x, y, z, w, 5, 3, 0x70635C, material: .stone, ao: 35)
        stack.box(x + 1, y + 1, z + 3, w - 3, 3, 2, 0xA29A85, material: .stone)
    }

}
