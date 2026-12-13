import CoreGraphics
import Foundation

/// Aerial landmark stacks are authored at half scale, then stamped at scale 2
/// so the shared lighting pass normalizes their rim ink to city texels.
enum CityVoxelAerial {
    static let scale: CGFloat = 2
    static let ufoRadius = 108
    static let ufoKeel = -80
    static let ufoCrown = 86
    static let ufoBeaconZ = 9
    static let balloonBurnerZ = 35
    private static let balloonMouthZ = 54
    private static let cyan: UInt32 = 0x58E8F2
    private static let amber: UInt32 = 0xFFA94C
    private static let beaconPulses: [UInt8] = [255, 211, 155, 105, 140, 193]
    static let ufoSockets = (0..<16).map { index in
        let heading = Double(index) * .pi / 8
        return SIMD2(Int((103 * cos(heading)).rounded()), Int((103 * sin(heading)).rounded()))
    }

    static func world(_ texels: Int) -> CGFloat { CityScale.world(texels) * scale }

    static func ufoFrame(at date: Date, reduceMotion: Bool) -> Int {
        guard !reduceMotion else { return 0 }
        let phase = CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate * 6, Double(beaconPulses.count))
        return Int(phase)
    }

    /// The chase gives neighboring cyan and amber sockets different peaks.
    static func beaconPulse(_ index: Int, frame: Int) -> UInt8 {
        beaconPulses[(index + frame) % beaconPulses.count]
    }

    static func beaconColor(_ index: Int) -> UInt32 { index.isMultiple(of: 2) ? cyan : amber }

    static func ufoBeaconLight(for event: CityWorldDirector.UFOEvent, frame: Int) -> CityPixelLight? {
        // During a sortie the rim drops into range of roofs and the ground.
        // Fade the pooled spill back out as the saucer climbs to patrol height.
        let hover = 1 - CityWorldPolicy.smoothstep(16, 20, Double(event.altitude))
        guard hover > 0 else { return nil }
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        let pulse = Float(beaconPulse(0, frame: frame)) / 255
        return CityPixelLight(position: SIMD3(Float(event.x), Float(event.y), Float(event.altitude)) * density,
                              color: beaconColor(frame), radius: 23 * density,
                              intensity: Float(hover) * (1.12 + 0.46 * pulse))
    }

    /// A shallow silver crown and a deeper, dark ellipsoidal belly meet
    /// at the narrow equator. Column normals follow the lens rather than
    /// each texel stair, so the shading reads as one curved piece of alloy.
    static func ufoHull() -> CityVoxelStack {
        var stack = CityVoxelStack(baseZ: ufoKeel - 2)
        disc(radius: ufoRadius, pitch: 4) { x, y, px, py, radiusSquared in
            let curve = (1 - radiusSquared).squareRoot()
            let top = 2 + Int((31 * (1 - radiusSquared)).rounded())
            let underside = -2 - Int((66 * curve).rounded())
            let brush: UInt32 = y.isMultiple(of: 12) ? 0xAEC2CF : 0xA3B7C6
            stack.box(x, y, 0, 4, 4, top, brush, material: .metal,
                      normal: SIMD3(px * 0.57, py * 0.57, 1))
            // Set the band on the bowl's visible lower shoulder; the lens
            // hides smaller radii when viewed from above.
            let intake = (0.82...0.91).contains(radiusSquared)
            let belly: UInt32 = intake ? 0x57CCDF : radiusSquared > 0.76 ? 0x434E65 : 0x38455C
            stack.box(x, y, underside, 4, 4, -underside, belly, material: .metal,
                      emission: intake ? 168 : 0, normal: SIMD3(px * 0.61, py * 0.61, -curve))
        }

        // The recessed vent ring leads to a smaller, glowing emitter lip.
        metalRing(&stack, radius: 23, z: ufoKeel, height: 5, 0x54BDD6, 0x78D7EA, emission: 217)
        metalRing(&stack, radius: 29, z: ufoKeel + 5, height: 9, 0x283145, 0x344054)
        metalRing(&stack, radius: 46, z: 29, height: 6, 0x466778, 0x55778B)
        // An instrument bar and two seats peek through the translucent tint.
        stack.box(8, 10, 35, 20, 4, 9, 0x344958, material: .metal)
        stack.box(9, 11, 44, 15, 2, 2, 0x94E5D9, material: .glass, emission: 155)
        for x in [-17, 1] {
            stack.box(x, -9, 35, 10, 9, 7, 0x405663)
            stack.box(x, -9, 42, 10, 3, 10, 0x4B7578)
        }
        return stack
    }

    /// The ring occupies its own cached stamp: a new lamp phase does not
    /// rasterize the curved body again.
    static func ufoBeacons(frame: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        for (i, socket) in ufoSockets.enumerated() {
            stack.box(socket.x - 4, socket.y - 4, 2, 8, 8, 5, 0x344158, material: .metal)
            stack.box(socket.x - 3, socket.y - 3, 5, 6, 6, 4, beaconColor(i),
                      material: .glass, emission: beaconPulse(i, frame: frame))
        }
        return stack
    }

    /// An almost hemispherical screen over the equipment, drawn separately
    /// so transmission and the retained specular streak can coexist.
    static func ufoCanopy() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let sole = 35
        disc(radius: 43, pitch: 3) { x, y, px, py, radiusSquared in
            let curve = (1 - radiusSquared).squareRoot()
            let top = 3 + Int((Float(ufoCrown - sole - 3) * curve).rounded())
            let highlight = px < -0.32 && py > 0.06 && py < 0.24
            let glass: UInt32 = highlight ? 0xBDF4F4 : px + py > 0.38 ? 0x3FB3CA : 0x73DCE5
            stack.box(x, y, sole, 3, 3, top, glass, material: .glass,
                      emission: highlight ? 231 : 174, normal: SIMD3(px * 1.14, py * 1.14, curve))
        }
        return stack
    }

    private static func disc(radius: Int, pitch: Int,
                             _ visit: (Int, Int, Float, Float, Float) -> Void) {
        for y in stride(from: -radius, to: radius, by: pitch) {
            let py = (Float(y) + Float(pitch) * 0.5) / Float(radius)
            for x in stride(from: -radius, to: radius, by: pitch) {
                let px = (Float(x) + Float(pitch) * 0.5) / Float(radius)
                let squared = px * px + py * py
                if squared <= 1 { visit(x, y, px, py, squared) }
            }
        }
    }

    static func balloonFrame(at date: Date, burner: Double, reduceMotion: Bool) -> Int {
        let flicker = reduceMotion ? 0 : Int(CityWorldDirector.positiveRemainder(date.timeIntervalSinceReferenceDate * 7, 2))
        return (burner > 0.3 ? 2 : 0) + flicker
    }

    /// A tall dewdrop built as octagonal cross sections of eight differently
    /// dyed fabric gores. Interpolate the authored profile so that basket,
    /// ropes and canvas all keep the same texel pitch.
    static func balloon(frame: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let palette: [UInt32] = [0xE36A54, 0xF0BB54, 0x499A9A, 0xF1C567,
                                 0xDE6960, 0xF0BD5F, 0x6B85AA, 0xEBA35B]
        let profile = [(balloonMouthZ, 13), (66, 25), (84, 39), (110, 53), (138, 61), (162, 63),
                       (181, 60), (197, 54), (213, 43), (225, 29), (232, 15), (234, 4)]
        for index in 1..<profile.count {
            let (base, lowRadius) = profile[index - 1]
            let (top, highRadius) = profile[index]
            let slope = Float(lowRadius - highRadius) / Float(top - base)
            for z in stride(from: base, to: top, by: 4) {
                let height = min(4, top - z)
                let radius = lowRadius - Int((Float(z - base) * slope).rounded())
                facetRing(&stack, radius: radius, z: z, height: height, slope: slope, palette: palette)
            }
        }
        metalRing(&stack, radius: 13, z: balloonMouthZ - 3, height: 3, 0x674554, 0x805550)

        // Corner ropes pin the real open basket to the mouth, with a short
        // crossbar carrying the burner immediately below the neck.
        for x in [-1, 1] {
            for y in [-1, 1] {
                stack.box(x * 12 - 2, y * 12 - 2, 15, 4, 4, 15, 0x54413F)
                stack.box(x * 11 - 2, y * 11 - 2, 30, 4, 4, 12, 0x74584A)
                stack.box(x * 10 - 2, y * 10 - 2, 42, 4, 4, 12, 0xA18765)
            }
        }
        // Leave the flame below the front lip in the isometric view; only
        // the tip of a full burner burst should disappear into the mouth.
        stack.box(-11, -2, balloonBurnerZ - 5, 22, 4, 3, 0x555569, material: .metal)
        stack.box(-5, -5, balloonBurnerZ - 4, 10, 10, 4, 0x945148, material: .metal)
        let flicker = frame & 1
        let burst = frame >= 2
        stack.box(-4, -4, balloonBurnerZ, 8, 8, 4 + flicker, 0xF39B47, emission: 205)
        stack.box(-2 + flicker, -2, balloonBurnerZ + 3, 4, 4, burst ? 13 : 3, 0xFFE19C, emission: 255)

        stack.box(-14, -14, 0, 28, 28, 4, 0x735039, material: .wood)
        for z in stride(from: 4, to: 16, by: 3) {
            let offset = (z / 3 & 1) * 4
            basketRail(&stack, z: z, h: 3, color: offset == 0 ? 0xA76D42 : 0xB88150)
            for i in stride(from: -12 + offset, through: 10, by: 8) {
                for side in [-14, 12] {
                    stack.box(i, side, z, 3, 2, 2, 0xD7A66C, material: .wood)
                    stack.box(side, i, z, 2, 3, 2, 0xD7A66C, material: .wood)
                }
            }
        }
        basketRail(&stack, z: 16, h: 3, color: 0xD0A06D)
        return stack
    }

    private static func basketRail(_ stack: inout CityVoxelStack, z: Int, h: Int, color: UInt32) {
        for side in [-14, 12] {
            stack.box(-14, side, z, 28, 2, h, color, material: .wood)
            stack.box(side, -12, z, 2, 24, h, color, material: .wood)
        }
    }

    /// Intersect an octagon's x bounds with the outer edge of a strip.
    private static func reach(_ radius: Int, y: Int, depth: Int) -> Int {
        min(radius, (radius * 3 + 1) / 2 - max(abs(y), abs(y + depth)))
    }

    private static func metalRing(_ stack: inout CityVoxelStack, radius: Int, z: Int, height: Int,
                                  _ base: UInt32, _ brush: UInt32, emission: UInt8 = 0) {
        for y in stride(from: -radius, to: radius, by: 4) {
            let depth = min(4, radius - y)
            let x = reach(radius, y: y, depth: depth)
            stack.box(-x, y, z, 2 * x, depth, height, (y + radius).isMultiple(of: 12) ? brush : base,
                      material: .metal, emission: emission)
        }
    }

    private static let facetNormals: [SIMD2<Float>] = [
        SIMD2(0.924, 0.383), SIMD2(0.383, 0.924), SIMD2(-0.383, 0.924), SIMD2(-0.924, 0.383),
        SIMD2(-0.924, -0.383), SIMD2(-0.383, -0.924), SIMD2(0.383, -0.924), SIMD2(0.924, -0.383),
    ]

    private static func facetRing(_ stack: inout CityVoxelStack, radius: Int, z: Int, height: Int, slope: Float,
                                  palette: [UInt32], material: CityVoxelMaterial = .matte, emission: UInt8 = 0) {
        for y in stride(from: -radius, to: radius, by: 3) {
            let depth = min(3, radius - y)
            let edge = reach(radius, y: y, depth: depth)
            let diagonal = min(edge, abs(y + depth / 2))
            let lower = y < 0
            func gore(_ x: Int, _ width: Int, _ panel: Int) {
                stack.box(x, y, z, width, depth, height, palette[panel], material: material,
                          emission: emission, normal: SIMD3(facetNormals[panel], slope))
            }
            gore(-edge, edge - diagonal, lower ? 4 : 3)
            gore(-diagonal, diagonal, lower ? 5 : 2)
            gore(0, diagonal, lower ? 6 : 1)
            gore(diagonal, edge - diagonal, lower ? 7 : 0)
        }
    }
}
