import CoreGraphics
import Foundation

enum RuinTier: Int, Comparable, Sendable {
    case quarantined, abandoned, collapsed

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var dark: Bool { self >= .abandoned }

    static let quarantineSeconds: TimeInterval = 18
    static let cascadeSeconds: TimeInterval = 30

    static func tier(for plot: CityPlot, events: [StampedWorldEvent] = [],
                     at date: Date = .distantPast) -> Self? {
        let node = plot.node
        // State and flags may come from sinfo shorthand or the structured feed.
        // A closed lot alone says nothing: unknown allocation, reservations and
        // a routine restart are not demolition evidence.
        let state = node.state.lowercased()
        let label = node.stateLabel.lowercased()
        let flags = state.split(separator: "+").map { $0.prefix { $0.isLetter || $0 == "_" } }
        if state.contains("*") || flags.contains(where: { ["down", "not_responding", "fail", "failing"].contains($0) })
            || label == "down" || label == "not responding" || label == "failing" { return .collapsed }

        var faultJobs: Set<String> = []
        var freshFailure = false
        for entry in events {
            let age = date.timeIntervalSince(entry.date)
            guard age >= 0, age < cascadeSeconds,
                  case let .jobFailedOrCancelled(job, ids, reason) = entry.event, ids.contains(plot.id) else { continue }
            if age < quarantineSeconds { freshFailure = true }
            // Cancel/timeout events warrant an inspection, not a structural
            // collapse. Count distinct unexpected faults within one short burst.
            if !reason.hasPrefix("CANCELLED"), reason != "TIMEOUT", faultJobs.insert(job.id).inserted,
               faultJobs.count >= 3 { return .collapsed }
        }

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
        return freshFailure ? .quarantined : nil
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

    /// A lost near corner, not a dark decal on an intact roof. Three uneven
    /// crack steps meet at different depths along the two street elevations.
    struct Breach {
        let corner: SIMD2<Int>
        let width: Int
        let depth: Int
        let floor: Int

        init(design: CityVoxelBuildings.Design, roof: CityVoxelBuildings.RoofSpan, wallHeight: Int) {
            let availableW = design.crossWing ? roof.frontWidth : roof.w
            let availableD = design.crossWing ? roof.d - roof.rearDepth : roof.d
            self.init(corner: SIMD2(roof.x + availableW, roof.y + roof.d),
                      availableW: availableW, availableD: availableD, eave: roof.z, wallHeight: wallHeight,
                      seed: design.seed)
        }

        init(corner: SIMD2<Int>, availableW: Int, availableD: Int, eave: Int, wallHeight: Int, seed: UInt32,
             scale: Int = 1) {
            self.corner = corner
            width = min(138 * scale, max(10, availableW * (48 + Int(seed % 13)) / 100))
            depth = min(115 * scale, max(8, availableD * (56 + Int((seed >> 8) % 12)) / 100))
            floor = eave - min(58 * scale, max(1, wallHeight / 2))
        }

        var ashMouth: SIMD3<Int> {
            SIMD3(corner.x - width / 3, corner.y - depth / 4, floor + 6)
        }

        /// Emits only the solid portions of an intersecting box. Untouched
        /// boxes take a single callback; no per-course arrays or per-texel work.
        func retain(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
                    emit: (Int, Int, Int, Int, Int, Int) -> Void) {
            let endX = x + w, endY = y + d, endZ = z + h
            let startY = corner.y - depth, minX = corner.x - width
            guard endZ > floor, endY > startY, endX > minX else {
                emit(x, y, z, w, d, h)
                return
            }
            if z < floor { emit(x, y, z, w, d, floor - z) }
            let topZ = max(z, floor), topH = endZ - topZ
            func slice(_ start: Int, _ stop: Int, to limitX: Int) {
                let a = max(y, start), b = min(endY, stop), c = min(endX, limitX)
                if a < b && x < c { emit(x, a, topZ, c - x, b - a, topH) }
            }
            slice(y, startY, to: endX)
            slice(startY, startY + depth / 3, to: corner.x - width / 3)
            slice(startY + depth / 3, startY + depth * 2 / 3, to: corner.x - width * 2 / 3)
            slice(startY + depth * 2 / 3, endY, to: minX)
        }

        func dress(_ stack: inout CityVoxelStack, roof: CityVoxelBuildings.RoofSpan, seed: UInt32, flush: Bool = false) {
            let throatX = corner.x - width, throatY = corner.y - depth
            let wood: UInt32 = 0x634836
            stack.box(throatX + width * 2 / 3, throatY, floor, max(2, width / 3), depth, 2,
                      cavity, material: .stone, ao: 70)
            stack.box(throatX, corner.y - max(2, depth / 3), floor, max(2, width * 2 / 3), max(2, depth / 3), 2,
                      cavity, material: .stone, ao: 70)
            // Expose the ends of brick courses on the three sheared wall
            // faces. Stagger the charred courses rather than leaving a clean
            // grey stair-step through the middle of the storey.
            for tier in 0..<3 {
                let x = corner.x - width * (tier + 1) / 3
                let y = throatY + depth * tier / 3
                let run = max(1, depth * (tier + 1) / 3 - depth * tier / 3)
                for course in stride(from: floor + 3, to: roof.z, by: 7) {
                    let hash = (course &* 13 &+ tier &* 7 &+ Int(seed)) & 15
                    stack.box(x, y, course, 2 + hash % 5, run, 5, hash < 7 ? 0x473B37 : 0x645045,
                              material: .stone, ao: 50)
                    stack.box(x, y, course, max(2, width / 3 - hash), 3 + hash % 4, 4,
                              hash < 6 ? 0x443D39 : 0x795C47, material: .stone, ao: 35)
                }
            }
            // Parallel survivors point out of the breach and stop at uneven
            // splintered ends; one settles across the cavity on the other axis.
            for beam in 0..<(width >= 24 ? 3 : 2) {
                let x = throatX + width * (2 + 4 * beam) / 13
                let y = throatY - 5 + beam
                let reach = corner.y + (flush ? -5 : 2) - beam * 2 - y
                let rise = 3 + beam * 2
                for step in 0..<4 {
                    let from = y + reach * step / 4, to = y + reach * (step + 1) / 4
                    let height = roof.z + rise - step * (beam == 1 ? 4 : 3)
                    stack.box(x, from - 2, height, beam == 1 ? 8 : 6, to - from + 2, 6, wood, material: .wood)
                    stack.box(x + 1, from, height + 6, 3, to - from, 1, splinter, material: .wood)
                }
                stack.box(x + 1, y + reach - 1, roof.z + rise - (beam == 1 ? 12 : 9), 2, 3 + beam, 3,
                          splinter, material: .wood)
            }
            stack.box(corner.x - width + 4, corner.y - max(3, depth / 3), floor + 2,
                      max(5, width - 6), 4, 4, wood, material: .wood)

            // Torn cloth is pegged to surviving fabric/rafter ends, not a
            // floating pennant. Coarse serrations survive overview raster strides.
            for strip in 0..<2 {
                let width = strip == 0 ? 13 : 8
                let x = flush ? throatX + 2 + strip * 15 : throatX - 10 - strip * 15
                let top = roof.z + 3 - strip * 6
                let length = min(top - 6, 44 + Int((seed >> (strip * 4)) % 21))
                let y = corner.y + (flush ? -7 : 13) + strip * 2
                stack.box(x, corner.y - (flush ? 8 : 2), top, width, flush ? 8 : 18, 3, wood, material: .wood)
                for fold in 0..<3 {
                    let z = top - length * (fold + 1) / 3
                    stack.box(x + (fold == 2 ? 2 : 0), y + fold, z, width - fold,
                              3, length / 3 + 1, fold == 1 ? 0xb17b39 : amberCloth)
                }
                stack.box(x + 2, y + 2, top - length - 4, 2, 2, 5, amberCloth)
            }
        }
    }

    /// Charcoal apertures have a few irregular surviving glass teeth; just two
    /// rough salvaged planks leave a visible black opening instead of a shutter.
    static func window(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, side: Bool,
                       x: Int, z: Int, width: Int, height: Int, sequence: Int, breach: Breach?, relief: Int = 10) {
        guard width >= 3, height >= 4 else { return }
        func face(_ u: Int, _ v: Int, _ w: Int, _ h: Int, offset: Int, depth: Int,
                  color: UInt32, material: CityVoxelMaterial, ao: UInt8 = 0) {
            let offset = offset * relief / 10
            let depth = min(relief - offset, max(1, depth * relief / 10))
            let px = span.x + (side ? span.w + offset : x + u)
            let py = span.y + (side ? x + u : span.d + offset)
            place(&stack, breach: breach, px, py, z + v, side ? depth : w, side ? w : depth, h,
                  color, material, ao: ao)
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
                     side: Bool, seed: UInt32, tier: RuinTier, breach: Breach?, relief: Int = 14) {
        let length = side ? span.d : span.w
        let height = span.z - bottom
        guard height >= 12, length >= 15 else { return }
        func face(_ along: Int, _ z: Int, _ w: Int, _ h: Int, offset: Int, depth: Int,
                  _ color: UInt32, _ material: CityVoxelMaterial) {
            let offset = offset * relief / 14
            let depth = min(relief - offset, max(1, depth * relief / 14))
            let x = span.x + (side ? span.w + offset : along)
            let y = span.y + (side ? along : span.d + offset)
            place(&stack, breach: breach, x, y, z, side ? depth : w, side ? w : depth, h, color, material)
        }
        let width = tier == .collapsed ? 4 : tier == .abandoned ? 3 : 1
        let steps = min(10, max(3, height / (tier == .quarantined ? 20 : 7)))
        let jump = min(7, max(2, length / (steps + 4)))
        let root = length * (side ? 58 : 73) / 100
        let originZ = span.z - min(9, height / 3)
        let extent = height * (tier == .collapsed ? 4 : tier == .abandoned ? 3 : 1) / 5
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

    private static func place(_ stack: inout CityVoxelStack, breach: Breach?,
                              _ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
                              _ color: UInt32, _ material: CityVoxelMaterial, ao: UInt8 = 0) {
        if let breach {
            breach.retain(x, y, z, w, d, h) { x, y, z, w, d, h in
                stack.box(x, y, z, w, d, h, color, material: material, ao: ao)
            }
        } else {
            stack.box(x, y, z, w, d, h, color, material: material, ao: ao)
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

    static func masonry(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, seed: UInt32) {
        let w = 15 + Int(seed % 8), d = 10 + Int((seed >> 4) % 5)
        stack.box(x, y, z, w, d, 7, 0x77716b, material: .stone, ao: 40)
        stack.box(x + 2, y + 1, z + 7, w - 6, d - 2, 6, 0x97907e, material: .stone)
        stack.box(x + 5, y + 2, z + 13, w - 10, 6, 4, 0x685b54, material: .stone)
        stack.box(x + w - 3, y + d - 2, z, 6, 4, 3, 0x5b5555, material: .stone)
    }
}
