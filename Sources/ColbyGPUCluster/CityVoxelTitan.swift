import SwiftUI

/// The guardian faces local +Y, a sixteenth-turn off the viewer. Dimensions are
/// in carving units: the relaxed, boulder-to-boulder span is 34 world units.
struct CityVoxelTitan {
    static let angle = 15
    static let scale = CityScale.titanScale
    static func depthBox(footprint: CGRect) -> CityWorldBox {
        CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height,
                     z0: CityVoxelGolemTerrace.deckZ, z1: 27.1)
    }

    private let rise: Int
    private let wave: Int
    private let wink: Bool
    private let lidStage: Int
    private let load: Float
    private var awake: Bool { lidStage > 0 }
    private var shoulder: Int { 56 + rise * 7 }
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

    private static func turned(_ x: Float, _ y: Float, _ z: Int) -> SIMD3<Float> {
        SIMD3<Float>(0.92388 * x + 0.38268 * y, -0.38268 * x + 0.92388 * y, Float(z))
    }

    private static func point(_ position: SIMD3<Float>, at anchor: CGPoint) -> CGPoint {
        let pitch = scale / CitySpriteAtlas.groundTexelsPerWorldUnit
        let offset = IsoProjection.project(CGFloat(position.x) * pitch, CGFloat(position.y) * pitch, CGFloat(position.z) * pitch)
        return CGPoint(x: anchor.x + offset.x, y: anchor.y + offset.y)
    }

    static func shoulderCanopy(at anchor: CGPoint, wake: Double, winking: Bool) -> CGPoint {
        let shoulder = 56 + Self.pose(wake, winking) * 7
        return point(turned(51, -21, shoulder + 63), at: anchor)
    }

    /// Two perches on the mossy shoulder caps for tiny songbirds.
    static func shoulderPerches(at anchor: CGPoint, wake: Double, winking: Bool) -> [CGPoint] {
        let shoulder = 56 + Self.pose(wake, winking) * 7
        return [point(turned(-42, -14, shoulder + 19), at: anchor), point(turned(36, -9, shoulder + 17), at: anchor)]
    }

    func drawPupils(context: inout GraphicsContext, at anchor: CGPoint, target: CGPoint?,
                    wake: Double, reduceMotion: Bool) {
        guard awake else { return }
        for side: Float in [-1, 1] where side > 0 || !wink {
            let center = Self.point(Self.turned(-8 + side * 9, Float(chinY + 4), head + 1), at: anchor)
            let shift = CityTitanGaze.pupilOffset(from: center, toward: target, wake: wake, reduceMotion: reduceMotion)
            let iris = CGRect(x: center.x + shift.x - 0.85, y: center.y + shift.y - 0.65,
                              width: 1.7, height: 0.65 + 0.23 * CGFloat(lidStage))
            context.fill(Path(iris), with: .color(Color(red: 0.25, green: 0.16, blue: 0.17)))
            context.fill(Path(CGRect(x: iris.minX, y: iris.minY, width: 0.6, height: 0.6)),
                         with: .color(Color(red: 1, green: 0.95, blue: 0.73)))
        }
    }

    static func bounds(at anchor: CGPoint, wake: Double, winking: Bool) -> CGRect {
        let pitch = scale * IsoProjection.s / CitySpriteAtlas.groundTexelsPerWorldUnit
        let lift = pose(wake, winking)
        let top = CGFloat(144 + 7 * lift)
        let left: CGFloat = lift >= 3 ? 132 : 110
        return CGRect(x: anchor.x - left * pitch, y: anchor.y - top * pitch,
                      width: (left + 111) * pitch, height: (top + 50) * pitch)
    }

    var lights: [CityPixelLight] {
        // Extra lights are in raster axes, not the pre-turn carving axes.
        func light(_ x: Float, _ y: Float, _ z: Int, _ color: UInt32, _ radius: Float, _ power: Float) -> CityPixelLight {
            CityPixelLight(position: Self.turned(x, y, z), color: color, radius: radius, intensity: power)
        }
        let heart = light(12, 23, core + 2, rune, 20 + 7 * load, 0.18 + 0.80 * load)
        guard awake else { return [heart] }
        let y = Float(chinY + 7)
        let eyePower = wink ? 1 : (0.20 + 0.72 * load) * Float(lidStage) / 4
        let near = light(1, y, head + 2, 0xFFAC42, 15, eyePower)
        if wink { return [heart, near] }
        return [heart, near, light(-17, y, head + 2, 0xFFAC42, 14, 0.85 * eyePower)]
    }

    func stack() -> CityVoxelStack {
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
        for (row, width) in [2, 4, 6, 8, 8, 6].enumerated() {
            let z = core - 7 + row * 2
            c.stack.box(12 - width - 1, 14, z - 1, 2 * width + 2, 3, 4, 0x383748, material: .slate)
            let notch = max(0, row - 3)
            for x in [12 - width, 12 + notch] {
                c.stack.box(x, 17, z, width - notch, 1, 2, rune, material: .glass, emission: glow)
            }
        }
        c.stack.box(14, 18, core, 3, 1, 3, awake ? 0xDAFFF1 : 0xFFD184, emission: glow)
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
            if side > 0 { c.spruce(48, -21, shoulder + 18) }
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
            let eye = x + side * 9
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
                c.stack.box(eye - 4, y + 3, z, 8, 1, lidStage, 0xF5A036, emission: glow)
                c.stack.box(eye - 3, y + 4, z, 6, 1, lidStage, 0xFFCA55, emission: glow)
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

    static func deckFootprint(center: CGPoint) -> CGRect {
        let x = CityScale.world(deckHalfWidth) * deckScale
        let y = CityScale.world(deckCuts.count * courseDepth / 2) * deckScale
        return CGRect(x: center.x - x, y: center.y - y, width: x * 2, height: y * 2)
    }

    @MainActor
    static func deckSurface(center: CGPoint) -> Path {
        var surface = Path()
        let pitch = deckScale / CityScale.groundTexelsPerWorldUnit
        let startY = deckFootprint(center: center).minY
        for (row, cut) in deckCuts.enumerated() {
            let x = CGFloat(deckHalfWidth - cut) * pitch
            surface.addPath(CityRenderer.surfacePath(x: center.x - x, y: startY + CGFloat(row * courseDepth) * pitch,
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

    static func deck() -> CityVoxelStack {
        var s = CityVoxelStack()
        for (row, cut) in deckCuts.enumerated() {
            let edge = deckHalfWidth - cut, y = (row - deckCuts.count / 2) * courseDepth
            s.box(-edge, y, 0, edge * 2, courseDepth, 2, 0x555865, material: .stone)
            let first = -edge + 1
            var x = first
            while x < edge - 2 {
                let w = min(edge - x - 1, 16 + abs(x * 7 + row * 19) % 19)
                let hash = abs(x * 31 + row * 17)
                let tone = UInt32(0x797E80 + 0x030303 * (hash % 7))
                let exposed = row == 0 || row == deckCuts.count - 1 || x == first || x + w + 2 >= edge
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
