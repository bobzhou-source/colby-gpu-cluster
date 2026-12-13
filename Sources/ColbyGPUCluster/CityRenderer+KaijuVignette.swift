import SwiftUI

extension CityRenderer {
    func drawKaijuStride(context: inout GraphicsContext, history: CityCreaturePresentation,
                         now: TimeInterval, visible: CGRect) {
        guard !reduceMotion else { return }
        let bounds = visible.insetBy(dx: -32, dy: -24)
        for print in history.prints {
            let age = now - print.at
            let center = IsoProjection.project(print.point.x, print.point.y, 0.015)
            guard bounds.contains(center) else { continue }
            var stamp = context
            stamp.translateBy(x: center.x, y: center.y)
            let darkness = max(0, 1 - age / CityCreaturePresentation.trailDuration)
            stamp.fill(print.heading < 0 ? CityKaijuVignetteFX.leftPrint : CityKaijuVignetteFX.rightPrint,
                       with: .color(CityFantasyFX.color(0x413E35).opacity(0.22 * darkness)))
            if age < 0.82 {
                CityKaijuVignetteFX.drawDust(context: &context, foot: print, age: age / 0.82)
            }
        }
    }

    func enqueueKaijuFlock(queue: inout CityLiveQueue, pose: CityWhimsy.KaijuPose,
                           history: CityCreaturePresentation, now: TimeInterval, visible: CGRect) {
        guard !reduceMotion, let progress = pose.roarProgress, voxelFrame != nil else { return }
        let seconds = progress * CityWhimsy.KaijuSalute.duration
        let trees = history.roarTrees(pose: pose, start: now - seconds, woods: staticPaths.forest)
        let bounds = visible.insetBy(dx: -8, dy: -8)
        for (treeIndex, tree) in trees.enumerated() {
            let dx = tree.x - pose.x, dy = tree.y - pose.y
            let heading = atan2(dy, dx)
            let canopy = CityScale.world(tree.standardHeightTexels) * 0.89
            for bird in 0..<2 {
                let elapsed = seconds - Double(treeIndex) * 0.15 - Double(bird) * 0.18
                guard elapsed >= 0, elapsed < 2.05 else { continue }
                let u = CGFloat(elapsed / 2.05)
                let spread = CGFloat(treeIndex) * 0.18 + (bird == 0 ? -0.44 : 0.50)
                let angle = heading + spread
                let distance = 0.7 + u * (12 + CGFloat(bird * 3))
                let x = tree.x + cos(angle) * distance, y = tree.y + sin(angle) * distance
                let z = canopy + (1 - (1 - u) * (1 - u)) * (8 + CGFloat(bird) * 2)
                let point = IsoProjection.project(x, y, z)
                guard bounds.contains(point) else { continue }
                let beat = (Int(elapsed * 12) + bird + treeIndex) & 3
                let facing = CityVoxelStack.angleStep(heading: angle)
                let alpha = min(1, elapsed * 10, (2.05 - elapsed) * 3)
                queue.enqueue(CitySceneEntity(id: "kaiju.flushed-bird.\(treeIndex).\(bird)", layer: .aerial,
                                               anchor: CityWorldAnchor(x: x, y: y, z: z), sortKey: x + y)) { [self] ctx in
                    var draw = ctx
                    draw.opacity *= alpha
                    drawVoxel(context: &draw, key: "kaiju.wood-bird.\(beat)", at: point, angle: facing,
                              surfaceZ: z, scale: 2.4, nearbyLights: false) { CityKaijuVignetteFX.bird(beat: beat) }
                }
            }
        }
    }
}

enum CityKaijuVignetteFX {
    static let leftPrint = footprint(swapped: true)
    static let rightPrint = footprint(swapped: false)

    private static func footprint(swapped: Bool) -> Path {
        let scale = CityScale.kaijuScale / CityScale.groundTexelsPerWorldUnit
        func projected(_ x: Int, _ y: Int) -> CGPoint {
            let a = CGFloat(swapped ? y : x) * scale, b = CGFloat(swapped ? x : y) * scale
            return CGPoint(x: (a - b) * IsoProjection.s, y: (a + b) * IsoProjection.fy)
        }
        var path = Path()
        path.move(to: projected(-5, -4))
        path.addLine(to: projected(0, -8))
        path.addLine(to: projected(12, -8))
        path.addLine(to: projected(17, -4))
        path.addLine(to: projected(17, 4))
        path.addLine(to: projected(12, 8))
        path.addLine(to: projected(0, 7))
        path.addLine(to: projected(-5, 4))
        path.closeSubpath()
        for lane in [-6, 0, 6] {
            let tip = lane == 0 ? 25 : 22
            path.move(to: projected(14, lane - 2))
            path.addLine(to: projected(tip - 4, lane - 2))
            path.addLine(to: projected(tip, lane))
            path.addLine(to: projected(tip - 4, lane + 2))
            path.addLine(to: projected(14, lane + 2))
            path.closeSubpath()
        }
        return path
    }

    static func drawDust(context: inout GraphicsContext, foot: CityCreaturePresentation.Print, age: Double) {
        let u = CGFloat(age)
        let travel = 0.7 + 1.7 * u
        let sign: CGFloat = foot.heading < 0 ? 1 : -1
        let toe = IsoProjection.project(foot.point.x + (sign > 0 ? 0.45 : 3.1),
                                        foot.point.y + (sign > 0 ? 3.1 : 0.45))
        var body = Path(), fringe = Path()
        for i in 0..<10 {
            let a = CGFloat(i) * 2.39996
            let size = 8 + CGFloat(i * 7 % 5) + 9 * u
            let x = toe.x + sign * (2 + 4 * u) + cos(a) * (2 + 2.7 * travel)
            let y = toe.y + sin(a) * (1.1 + travel) - u * CGFloat(4 + i % 4 * 2)
            let point = CGPoint(x: x, y: y)
            CityFantasyFX.addTexel(&body, point, size)
            CityFantasyFX.addTexel(&fringe, CGPoint(x: x - 0.8, y: y - 0.9), size * 0.65)
        }
        let fade = min(1, age * 10) * pow(1 - age, 1.25)
        CityFantasyFX.fill(&context, body, 0xA39477, fade * 0.56)
        CityFantasyFX.fill(&context, fringe, 0xD4C1A0, fade * 0.42)
    }

    static func bird(beat: Int) -> CityVoxelStack {
        let rise = beat == 0 ? 3 : beat == 2 ? -2 : 0
        var stack = CityVoxelStack()
        stack.box(-3, -1, 1, 7, 2, 2, 0x535D6C)
        stack.box(1, -1, 2, 3, 2, 2, 0x9D9F96)
        stack.box(-6, -1, 2, 3, 2, 1, 0x555A65)
        for side in [-1, 1] {
            stack.box(-2, side < 0 ? -4 : 1, 2, 4, 3, 2, 0x787D80)
            stack.box(-3, side < 0 ? -8 : 4, 2 + rise, 4, 4, 2, 0x4C5969)
        }
        return stack
    }

    /// Embers peel up and out of the ray into the sky instead of following
    /// the straight beam's width. The static reduced-motion silhouette keeps
    /// only the beam itself.
    static func drawSkySparks(context: inout GraphicsContext, from: CGPoint, to: CGPoint,
                              time: TimeInterval, strength: Double) {
        guard strength > 0.10 else { return }
        let dx = to.x - from.x, dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 12 else { return }
        let nx = -dy / length, ny = dx / length
        let t = CGFloat((time * 0.92).truncatingRemainder(dividingBy: 1))
        var core = Path(), trail = Path()
        for i in 0..<15 {
            let seed = CGFloat(i)
            let u = (t + seed * 0.618).truncatingRemainder(dividingBy: 1)
            guard u > 0.08, u < 0.93 else { continue }
            let along = 0.34 + CGFloat(i * 19 % 17) * 0.038 + 0.24 * u
            let side = (i.isMultiple(of: 2) ? 1 : -1) * (5 + 36 * u * u)
            let x = from.x + dx * along + nx * side
            let y = from.y + dy * along + ny * side - u * (16 + CGFloat(i % 5) * 9)
            let size: CGFloat = i % 4 == 0 ? 10 : 6
            CityFantasyFX.addTexel(&core, CGPoint(x: x, y: y), size)
            CityFantasyFX.addTexel(&trail, CGPoint(x: x - nx * side * 0.10, y: y + 2.5), size * 0.62)
            if i % 3 == 0 {
                CityFantasyFX.addTexel(&trail, CGPoint(x: x - nx * side * 0.17, y: y + 4.5), size * 0.45)
            }
        }
        CityFantasyFX.fill(&context, trail, 0x3AC9E8, strength * 0.60)
        CityFantasyFX.fill(&context, core, 0xB9FCFF, strength * 0.90)
    }
}
