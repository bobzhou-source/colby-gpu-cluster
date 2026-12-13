import CoreGraphics
import Foundation
import SwiftUI

/// Small painted metal vehicles, built nose-first along +X. Keep the geometry
/// and emitter sockets in the same texel space so lights follow the actual turn.
enum CityVoxelVehicles {
    private static let texelsPerWorldUnit = CityScale.groundTexelsPerWorldUnit
    /// Lantern height over the flat sprite-style ferry.
    static let ferryLanternZ: CGFloat = 0.8

    /// The voxel ferry's bow lantern as a world light.
    static func ferryLantern(for ferry: CityVehicle, night: Double) -> CityPixelLight? {
        guard night > 0.25 else { return nil }
        let unit = Float(texelsPerWorldUnit)
        let p = CityVoxelWatercraft.ferryLanternPoint(ferry)
        return CityPixelLight(position: SIMD3(Float(p.x), Float(p.y), Float(p.z)) * unit,
                              color: CityVoxelWatercraft.ferryLanternColor, radius: 4.2 * unit, intensity: 1.25)
    }
    private static let undercarriage: UInt32 = 0x303139
    private static let rubber: UInt32 = 0x25272d
    private static let chrome: UInt32 = 0x97a0a3
    private static let glass: UInt32 = 0x41616d
    private static let brass: UInt32 = 0xcbb477
    private static let headlight: UInt32 = 0xffe6af
    private static let taillight: UInt32 = 0xff3028
    private static let amberLight: UInt32 = 0xffad47

    private static let townCoats: [UInt32] = [
        0x508b8c, 0xb85e51, 0xc49b4f, 0xd4ccba, 0x65799e, 0x6a8262,
    ]

    private struct Profile {
        let style: CityScale.Vehicle

        // The published envelopes include the two-texel overhang of the
        // bumper plates and the outermost wheel hubs/mirrors on each side.
        var halfLength: Int { style.lengthTexels / 2 - 2 }
        var halfWidth: Int { style.widthTexels / 2 - 2 }
        var tireRadius: Int { style.wheelDiameterTexels / 2 }
        var axle: Int { CityActorFootprints.axleOffsetTexels(for: style) }
        var lampY: Int { halfWidth - 4 }
        var lampZ: Int { tireRadius + 6 }
    }

    fileprivate struct LampState: OptionSet {
        let rawValue: UInt8
        static let running = Self(rawValue: 1)
        static let hazard = Self(rawValue: 2)
        static let brake = Self(rawValue: 4)
    }

    struct Appearance {
        fileprivate let style: CityScale.Vehicle
        fileprivate let paint: UInt32
        fileprivate let lamps: LampState

        var cacheKey: String { "road-vehicle.\(style.rawValue).\(paint).\(lamps.rawValue)" }

        func build() -> CityVoxelStack {
            let profile = Profile(style: style)
            var stack = CityVoxelStack()
            CityVoxelVehicles.wheelsAndChassis(&stack, profile: profile, paint: paint)
            switch style {
            case .sedan, .taxi:
                CityVoxelVehicles.sedan(&stack, paint: paint, profile: profile, lamps: lamps)
            case .van:
                CityVoxelVehicles.van(&stack, paint: paint, profile: profile)
            case .serviceTruck:
                CityVoxelVehicles.serviceTruck(&stack, paint: paint, profile: profile, lamps: lamps)
            }
            CityVoxelVehicles.lampsAndBumpers(&stack, profile: profile, lamps: lamps)
            return stack
        }
    }

    private static let brakeLight: UInt32 = 0xff1a14

    static func appearance(for car: CityVehicle, headlightsOn: Bool = false, hazardOn: Bool = false,
                           braking: Bool = false) -> Appearance {
        let hash = car.roadStyleHash
        let style = CityVehicle.roadStyle(forHash: hash)
        let paint: UInt32
        switch car.kind {
        case .curb: paint = mix(townCoats[(hash / 10) % townCoats.count], 0xc0b6a1, 0.27)
        case let .commute(color), let .queued(color):
            paint = coat(CityParkingGeometry.commuterPaint(color, seed: hash))
        case .ambient: paint = townCoats[(hash / 10) % townCoats.count]
        case .ferry: preconditionFailure("The ferry is not a road vehicle")
        }
        var lamps: LampState = []
        if car.canRunLights {
            if headlightsOn { lamps.insert(.running) }
            if hazardOn { lamps.insert(.hazard) }
            if braking { lamps.insert(.brake) }
        }
        let body = style == .taxi ? mix(0xdca746, paint, 0.16) : paint
        return Appearance(style: style, paint: body, lamps: lamps)
    }

    static func hazardIsOn(at date: Date, reduceMotion: Bool, index: Int) -> Bool {
        if reduceMotion { return true }
        let seconds = date.timeIntervalSinceReferenceDate + Double(index) * 0.17
        return CityWorldDirector.positiveRemainder(seconds, 0.7) < 0.32
    }

    /// Visitors receive world-space positions and world-unit radii. The frame
    /// light grid does the conversion to anchor-relative texels for shading.
    static func forEachLight(
        for car: CityVehicle, headlightsOn: Bool, hazardOn: Bool = false,
        _ visit: (SIMD3<Float>, UInt32, Float, Float, Int?) -> Void
    ) {
        guard car.canRunLights, headlightsOn || hazardOn else { return }
        let style = car.roadStyle
        let profile = Profile(style: style)
        let center = car.voxelCenter
        let heading = car.voxelHeading
        let direction = heading.direction
        let dx = Float(direction.dx), dy = Float(direction.dy)
        let x = Float(center.x), y = Float(center.y)
        let scale = Float(texelsPerWorldUnit)
        let ambientStrength: Float
        if case let .ambient(_, _, brightness) = car.kind {
            ambientStrength = 0.55 + 0.45 * Float(brightness)
        } else {
            ambientStrength = 1
        }
        func socket(_ f: Float, _ z: Float, _ color: UInt32, _ radius: Float, _ strength: Float, beam: Int? = nil) {
            visit(SIMD3(x + f * dx / scale, y + f * dy / scale, z / scale + Float(car.surfaceZ)),
                  color, radius, strength * ambientStrength, beam)
        }
        // One paired-beam stamp at the bumper and one shared red reflection
        // keep a single car from occupying all four wall-light slots.
        let front = Float(profile.halfLength) + 0.5
        let height = Float(profile.lampZ) + 1.5
        if headlightsOn {
            socket(front, height, 0xffce83, 4.2, 1.42, beam: heading.angle)
            // Brakes flare the rear socket wider and hotter than the tails.
            if car.braking {
                socket(-front - 3, height, brakeLight, 2.1, 1.45)
            } else {
                socket(-front, height, taillight, 1.48, 1.04)
            }
            if style == .serviceTruck {
                socket(12, Float(style.heightTexels - 1), amberLight, 0.52, 0.38)
            } else if style == .taxi {
                socket(-2, Float(style.heightTexels - 2), headlight, 0.42, 0.28)
            }
        }
        if hazardOn {
            socket(front, height, amberLight, 0.90, 0.75)
            socket(-front, height, amberLight, 0.90, 0.75)
        }
    }

    static func depthBox(for car: CityVehicle) -> CityWorldBox {
        let style = car.roadStyle
        let footprint = CityActorFootprints.roadVehicleBounds(center: car.voxelCenter, heading: car.voxelHeading.direction, style: style)
        return CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height,
                            z0: car.surfaceZ, z1: car.surfaceZ + style.height)
    }

    static func projectedBounds(for car: CityVehicle) -> CGRect {
        let style = car.roadStyle
        let direction = car.voxelHeading.direction
        let center = car.voxelCenter
        let anchor = IsoProjection.project(center.x, center.y, car.surfaceZ)
        let slope = abs(direction.dx + direction.dy), rise = abs(direction.dx - direction.dy)
        let x = (rise * style.length + slope * style.width) * IsoProjection.s / 2
        let y = (slope * style.length + rise * style.width) * IsoProjection.fy / 2
        let h = style.height * IsoProjection.fz
        let pixel = IsoProjection.s / texelsPerWorldUnit
        return CGRect(x: anchor.x - x, y: anchor.y - y - h, width: x * 2, height: y * 2 + h)
            .insetBy(dx: -pixel, dy: -pixel)
    }

    private static func coat(_ token: RGB) -> UInt32 {
        let color = UInt32(token.r.rounded()) << 16 | UInt32(token.g.rounded()) << 8 | UInt32(token.b.rounded())
        return mix(color, 0x827d73, 0.37)
    }

    private static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: Int) -> UInt32 {
            let start = Double((a >> shift) & 0xff), end = Double((b >> shift) & 0xff)
            return UInt32((start + (end - start) * t).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    /// Horizontal beveled panel. The inset noses and successive tiers give the
    /// hood and roof distinct silhouettes without leaving a grid of brick seams.
    private static func shell(
        _ stack: inout CityVoxelStack, x0: Int, x1: Int, halfWidth: Int, z: Int, h: Int, bevel: Int, paint: UInt32
    ) {
        stack.box(x0 + bevel, -halfWidth, z, x1 - x0 - bevel * 2, halfWidth * 2, h, paint, material: .metal)
        stack.box(x0, -halfWidth + bevel, z, bevel, (halfWidth - bevel) * 2, h, paint, material: .metal)
        stack.box(x1 - bevel, -halfWidth + bevel, z, bevel, (halfWidth - bevel) * 2, h, paint, material: .metal)
    }

    private static func wheelsAndChassis(_ stack: inout CityVoxelStack, profile: Profile, paint: UInt32) {
        let end = profile.halfLength, width = profile.halfWidth, axle = profile.axle, radius = profile.tireRadius
        let tread = mix(rubber, 0x686571, 0.23)
        // A shallow center pan instead of a full-width skirt leaves all four
        // wheel wells open under the fender line.
        stack.box(-end + 3, -width + 4, radius - 2, (end - 3) * 2, (width - 4) * 2, 6, undercarriage, material: .metal)
        for side in 0..<2 {
            let sign = side == 0 ? -1 : 1
            let runnerY = side == 0 ? -width : width - 2
            let between = axle - radius
            stack.box(-between, runnerY, radius + 1, between * 2, 2, 3, mix(paint, undercarriage, 0.43), material: .metal)
            let outerY = (width + 1) * sign
            for ax in 0..<2 {
                let centerX = ax == 0 ? -axle : axle
                let wheelY = side == 0 ? outerY : outerY - 4
                let hubY = side == 0 ? outerY - 1 : outerY
                disk(&stack, x: centerX, y: wheelY, z: radius, radius: radius, width: 4, coat: rubber)
                disk(&stack, x: centerX, y: hubY, z: radius, radius: radius - 1, width: 1, coat: tread)
                // The small cross-shaped alloy plate picks out the hub.
                stack.box(centerX - 2, hubY, radius - 1, 4, 1, 2, chrome, material: .metal)
                stack.box(centerX - 1, hubY, radius - 2, 2, 1, 4, chrome, material: .metal)
            }
        }
        shell(&stack, x0: -end, x1: end, halfWidth: width, z: radius * 2 - 1, h: 4, bevel: 2, paint: paint)
        shell(&stack, x0: -end + 1, x1: end - 1, halfWidth: width, z: radius * 2 + 3, h: 2, bevel: 2,
              paint: mix(paint, 0xf2dfbc, 0.18))
    }

    private static func disk(
        _ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, radius: Int, width: Int, coat: UInt32
    ) {
        func span(_ row: Int) -> Int {
            let dy = Double(row) + 0.5
            return Int((sqrt(Double(radius * radius) - dy * dy) + 0.5).rounded(.down))
        }
        var first = -radius
        var half = span(first)
        for row in (-radius + 1)...radius {
            let next = row == radius ? 0 : span(row)
            guard next != half else { continue }
            stack.box(x - half, y, z + first, half * 2, width, row - first, coat, ao: 21)
            first = row
            half = next
        }
    }

    /// Narrow stepped panes with dark edges, a side divider and a raked
    /// windscreen; only the glass front/rear panels use tilted normals.
    private static func cab(
        _ stack: inout CityVoxelStack, rear: Int, front: Int, base: Int, steps: Int,
        halfWidth: Int, paint: UInt32, rearRake: Bool, pillars: Bool
    ) {
        let shadowGlass = mix(glass, 0x202e3c, 0.30)
        let windshield = mix(glass, 0xa1bab9, 0.18)
        let roofPaint = mix(paint, 0xf6e2b7, 0.21)
        let frame = mix(paint, undercarriage, 0.46)
        for step in 0..<steps {
            let x0 = rear + (rearRake ? step : 0)
            let x1 = front - step * 2
            let z = base + step * 2
            let w = halfWidth - (step == steps - 1 ? 1 : 0)
            let mullion = (x0 + x1) / 2
            stack.box(x0 + 1, -w + 1, z, x1 - x0 - 2, (w - 1) * 2, 2, shadowGlass, material: .glass)
            stack.box(x0, -w + 1, z, 1, (w - 1) * 2, 2, rearRake ? shadowGlass : frame, material: rearRake ? .glass : .metal,
                      normal: rearRake ? SIMD3<Float>(-0.86, 0, 0.51) : nil)
            stack.box(x1 - 1, -w + 1, z, 1, (w - 1) * 2, 2, windshield, material: .glass, normal: SIMD3<Float>(0.71, 0, 0.71))
            for side in 0..<2 {
                let y = side == 0 ? -w : w - 1
                let shade = side == 0 ? shadowGlass : glass
                stack.box(x0, y, z, 1, 1, 2, frame, material: .metal)
                stack.box(x1 - 1, y, z, 1, 1, 2, frame, material: .metal)
                if pillars {
                    stack.box(x0 + 1, y, z, mullion - x0 - 1, 1, 2, shade, material: .glass)
                    stack.box(mullion, y, z, 1, 1, 2, frame, material: .metal)
                    stack.box(mullion + 1, y, z, x1 - mullion - 2, 1, 2, shade, material: .glass)
                } else {
                    stack.box(x0 + 1, y, z, x1 - x0 - 2, 1, 2, shade, material: .glass)
                }
            }
            if step == steps - 1 {
                // A short off-center reflection, with the lower edge left dark.
                stack.box(x1, -w + 2, z + 1, 1, 3, 1, 0x94b2b3, material: .glass, normal: SIMD3<Float>(0.71, 0, 0.71))
                shell(&stack, x0: x0, x1: x1, halfWidth: w, z: z + 2, h: 1, bevel: 1, paint: roofPaint)
                stack.box(x0 + 2, -w + 1, z + 3, x1 - x0 - 4, (w - 1) * 2, 1,
                          mix(roofPaint, 0xf3e3bf, 0.13), material: .metal)
            }
        }
        for side in 0..<2 {
            let y = side == 0 ? -halfWidth - 3 : halfWidth + 1
            stack.box(front - 4, y, base + 1, 3, 2, 2, frame, material: .metal)
            stack.box(front - 4, y, base + 2, 2, 2, 1, chrome, material: .metal)
            stack.box(front - 4, side == 0 ? -halfWidth - 1 : halfWidth, base + 1,
                      1, 1, 1, frame, material: .metal)
        }
    }

    private static func sedan(_ stack: inout CityVoxelStack, paint: UInt32, profile: Profile, lamps: LampState) {
        let taxi = profile.style == .taxi
        let roofZ = profile.style.heightTexels - (taxi ? 4 : 0)
        let highlight = mix(paint, 0xe9d5b9, 0.26)
        shell(&stack, x0: -24, x1: -10, halfWidth: 10, z: 14, h: 2, bevel: 2, paint: highlight)
        shell(&stack, x0: 9, x1: 23, halfWidth: 10, z: 14, h: 2, bevel: 2, paint: highlight)
        stack.box(12, -4, 16, 8, 8, 1, mix(highlight, paint, 0.38), material: .metal)
        cab(&stack, rear: -15, front: 15, base: roofZ - 8, steps: 3, halfWidth: 8, paint: paint, rearRake: true, pillars: true)
        for side in 0..<2 {
            let y = side == 0 ? -12 : 11
            let seam = mix(paint, undercarriage, 0.40)
            stack.box(-2, y, 11, 1, 1, 3, seam, material: .metal)
            stack.box(-10, y, 13, 3, 1, 1, brass, material: .metal)
            stack.box(2, y, 13, 3, 1, 1, brass, material: .metal)
            if taxi {
                for x in stride(from: -19, to: 18, by: 4) {
                    stack.box(x, y, 11, 2, 1, 1, undercarriage, material: .metal)
                    stack.box(x + 2, y, 12, 2, 1, 1, undercarriage, material: .metal)
                }
            }
        }
        if taxi {
            stack.box(-7, -3, roofZ, 10, 6, 1, undercarriage, material: .metal)
            stack.box(-6, -2, roofZ + 1, 8, 4, 2, 0xf1d692, material: .glass, emission: lamps.contains(.running) ? 160 : 0)
            stack.box(-5, -1, roofZ + 3, 6, 2, 1, 0xffeac2, material: .metal)
        }
    }

    private static func van(_ stack: inout CityVoxelStack, paint: UInt32, profile: Profile) {
        let roofZ = profile.style.heightTexels
        let rear = -profile.halfLength
        let warmPanel = mix(paint, 0xece2c8, 0.72)
        let darker = mix(paint, 0x34343c, 0.40)
        shell(&stack, x0: rear, x1: 6, halfWidth: profile.halfWidth, z: 14, h: 5, bevel: 2, paint: paint)
        shell(&stack, x0: rear, x1: 6, halfWidth: profile.halfWidth, z: 19, h: roofZ - 22, bevel: 2, paint: warmPanel)
        shell(&stack, x0: rear + 1, x1: 7, halfWidth: profile.halfWidth - 1, z: roofZ - 3, h: 2, bevel: 2,
              paint: mix(warmPanel, 0xf5efd9, 0.45))
        stack.box(rear + 3, -7, roofZ - 1, 1 - rear, 14, 1, warmPanel, material: .metal)
        shell(&stack, x0: 5, x1: 26, halfWidth: 11, z: 14, h: 3, bevel: 2, paint: paint)
        cab(&stack, rear: 5, front: 24, base: 17, steps: 4, halfWidth: 10, paint: paint, rearRake: false, pillars: false)
        for side in 0..<2 {
            let y = side == 0 ? -13 : 12
            // Sliding-door track and the courier's painted stripe.
            stack.box(-24, y, 17, 28, 1, 1, darker, material: .metal)
            stack.box(-21, y, 19, 22, 1, 2, paint, material: .metal)
            stack.box(-6, y, 21, 1, 1, 6, mix(warmPanel, darker, 0.40), material: .metal)
            stack.box(-3, y, 22, 4, 1, 1, brass, material: .metal)
            stack.box(-19, y, 23, 6, 1, 2, mix(warmPanel, paint, 0.68), material: .metal)
        }
        stack.box(rear - 1, -9, 20, 1, 18, 7, mix(warmPanel, paint, 0.20), material: .metal)
        stack.box(rear - 2, -1, 20, 1, 1, 7, darker, material: .metal)
        stack.box(rear - 2, -5, 22, 1, 3, 1, brass, material: .metal)
    }

    static func dispatchPickup(lit: Bool) -> CityVoxelStack {
        let profile = Profile(style: .serviceTruck)
        let paint: UInt32 = 0xC8AA63
        let lamps: LampState = lit ? .running : []
        var stack = CityVoxelStack()
        wheelsAndChassis(&stack, profile: profile, paint: paint)
        serviceTruck(&stack, paint: paint, profile: profile, lamps: lamps, packing: true)
        lampsAndBumpers(&stack, profile: profile, lamps: lamps)
        return stack
    }

    private static func serviceTruck(_ stack: inout CityVoxelStack, paint: UInt32, profile: Profile,
                                     lamps: LampState, packing: Bool = false) {
        let roofZ = profile.style.heightTexels - 2
        let sage = mix(paint, 0x62715b, 0.45)
        let wood: UInt32 = 0x9f7652
        let cap: UInt32 = 0xceba8c
        shell(&stack, x0: 1, x1: profile.halfLength - 2, halfWidth: profile.halfWidth, z: 16, h: 3, bevel: 2, paint: sage)
        cab(&stack, rear: 2, front: 23, base: roofZ - 10, steps: 4, halfWidth: 10, paint: sage, rearRake: false, pillars: false)
        stack.box(7, -4, roofZ, 10, 8, 1, undercarriage, material: .metal)
        stack.box(8, -3, roofZ + 1, 8, 6, 1, amberLight, material: .glass, emission: lamps.contains(.running) ? 202 : 0)
        stack.box(-29, -11, 15, 30, 22, 2, undercarriage, material: .metal)
        // A real open utility bed: boards, corner stakes, a strapped toolbox
        // and an offset coil housing remain legible from either side.
        for plank in 0..<4 {
            stack.box(-28, -9 + 5 * plank, 17, 28, 4, 1, wood, material: .wood)
        }
        stack.box(-28, -9, 18, 26, 2, 3, wood, material: .wood)
        stack.box(-28, 7, 18, 26, 2, 3, wood, material: .wood)
        stack.box(-29, -9, 18, 2, 18, 4, sage, material: .metal)
        stack.box(-2, -9, 18, 2, 18, 5, sage, material: .metal)
        if packing {
            CityVoxelProps.packedCrate(&stack, x: -26, y: -6, z: 18, size: 12)
            CityVoxelProps.packedCrate(&stack, x: -12, y: 0, z: 18, size: 8)
        } else {
            stack.box(-13, -6, 18, 10, 12, 4, mix(sage, undercarriage, 0.22), material: .metal)
            stack.box(-14, -6, 22, 11, 12, 1, cap, material: .metal)
            stack.box(-12, -7, 19, 2, 1, 3, brass, material: .metal)
            stack.box(-22, 0, 18, 7, 5, 4, undercarriage, material: .metal)
            stack.box(-21, 1, 22, 5, 3, 1, wood, material: .wood)
        }
        for side in 0..<2 {
            let y = side == 0 ? -10 : 8
            stack.box(-29, y, 17, 2, 2, 5, undercarriage, material: .metal)
            stack.box(-12, y, 17, 2, 2, 5, undercarriage, material: .metal)
            stack.box(-2, y, 17, 2, 2, 5, undercarriage, material: .metal)
            let doorY = side == 0 ? -13 : 12
            stack.box(7, doorY, 17, 12, 1, 2, cap, material: .metal)
            stack.box(8, doorY, 19, 3, 1, 1, brass, material: .metal)
        }
        for y in stride(from: -8, to: 9, by: 4) {
            stack.box(-30, y, 18, 1, 2, 2, cap, material: .metal)
        }
    }

    private static func lampsAndBumpers(_ stack: inout CityVoxelStack, profile: Profile, lamps: LampState) {
        let end = profile.halfLength, width = profile.halfWidth, y = profile.lampY
        let running = lamps.contains(.running), hazard = lamps.contains(.hazard), brake = lamps.contains(.brake)
        for face in 0..<2 {
            let front = face == 0
            let x = front ? end : -end - 1
            let z = profile.lampZ
            let lens = front ? headlight : (brake ? brakeLight : taillight)
            // Brake lenses burn by day too; tails glow only with the headlights.
            let lit = front ? running : running || brake
            let trim: UInt32 = front ? 0xb8b4a2 : 0x9e685f
            stack.box(x, -width + 2, z - 4, 1, (width - 2) * 2, 2, chrome, material: .metal)
            stack.box(x, -4, z, 1, 8, 2, undercarriage, material: .metal)
            stack.box(x + (front ? 1 : -1), -2, z - 3, 1, 4, 1, 0xc9c4ad, material: .metal)
            for side in 0..<2 {
                let lampY = side == 0 ? -y - 2 : y - 2
                let markerY = side == 0 ? -width : width - 2
                stack.box(x, lampY, z, 1, 4, 3, lit ? lens : trim, material: .glass,
                          emission: lit ? (front || brake ? 255 : 220) : 0)
                stack.box(x, markerY, z, 1, 2, 1, hazard ? amberLight : 0xb98347, material: .glass,
                          emission: hazard ? 235 : 0)
            }
        }
    }
}

extension CityRenderer {
    func enqueueCommuteCars(queue: inout CityLiveQueue, plan: CityRenderPlan, chasm: CGRect?,
                            frame: CityFrameState, sample: CityPalette.Sample, band: ZoomBand,
                            date: Date, hitTesting: Bool) {
        guard !frame.vehicles.commuteByPlotID.isEmpty else { return }
        let caster = shadowPainter(voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm))
        let cull = plan.visibleRect.insetBy(dx: -19, dy: -19)
        let headlightsOn = frame.policy.vehicleHeadlightsOn
        let cone = headlightsOn ? CityRenderPolicies.headlightCone(band: band) : nil
        for plot in scape.sortedPlots {
            guard let cars = frame.vehicles.commuteByPlotID[plot.id] else { continue }
            for car in cars where cull.contains(IsoProjection.project(car.x, car.y, car.surfaceZ)) {
                guard chasm?.contains(car.worldPosition) != true else { continue }
                queue.shadows.add(on: nil) { ctx in
                    caster.drawVehicle(context: &ctx, car: car, sample: sample)
                }
                let voxel = renderStyle == .voxel
                let carBounds = hitTesting ? vehicleVisualBounds(car) : nil
                let box = vehicleDepthBox(car)
                queue.enqueue(CitySceneEntity(
                    id: "car-\(car.id)", layer: .world, anchor: CityWorldAnchor(x: car.x, y: car.y, z: car.surfaceZ + 0.5),
                    sortKey: IsoProjection.sortKey(x: car.x, y: car.y), box: box,
                    projectedVisualBounds: carBounds, hitTarget: .commuteCar(car.id)
                )) { [self] context in
                    drawVehicle(context: &context, car: car, sample: sample, headlightsOn: headlightsOn)
                    if !voxel, car.canRunLights, let cone {
                        var light = context
                        light.translateBy(x: 0, y: -car.surfaceZ * IsoProjection.fz)
                        drawHeadlightCone(context: &light, at: (car.x, car.y), heading: car.voxelHeading.direction, cone: cone)
                    }
                }
                if let progress = CityWorldSimulation.eventProgress(since: frame.carHonks[car.id],
                                                                     duration: CityWorldSimulation.carHonkDuration, at: date) {
                    enqueueHonk(queue: &queue, id: car.id, x: car.x, y: car.y, alongX: car.alongX, progress: progress, surfaceZ: car.surfaceZ)
                }
            }
        }
    }

    func ferryVisualBounds(for ferry: CityVehicle) -> CGRect {
        if renderStyle == .voxel {
            return CityVoxelWatercraft.ferryBox(center: ferry.worldPosition, angle: CityVoxelWatercraft.ferryAngle(ferry))
                .projectedBounds.insetBy(dx: -1, dy: -1)
        }
        let p = IsoProjection.project(ferry.x, ferry.y, 0.05)
        let ferry = CityScale.Watercraft.ferry
        let halfWidth = (ferry.length + ferry.width) / 2
        return spriteAtlas.projectedSpriteBounds(key: "vehicle.ferry", at: p)
            ?? CGRect(x: p.x - halfWidth * IsoProjection.s,
                      y: p.y - halfWidth * IsoProjection.fy - ferry.height * IsoProjection.fz,
                      width: 2 * halfWidth * IsoProjection.s,
                      height: 2 * halfWidth * IsoProjection.fy + ferry.height * IsoProjection.fz)
    }

    func drawFerryHull(context: inout GraphicsContext, at point: CGPoint, axis: CGVector, sample: CityPalette.Sample) {
        let length = max(0.001, hypot(axis.dx, axis.dy))
        let x = axis.dx / length, y = axis.dy / length
        let size = CityScale.Watercraft.ferry
        let alongTexel = size.length * IsoProjection.s / 18
        let sideTexel = size.width * IsoProjection.s / 6
        let riseTexel = size.height * IsoProjection.fz / 5
        func p(_ along: CGFloat, _ sideways: CGFloat, _ rise: CGFloat = 0) -> CGPoint {
            let u = along * alongTexel, v = sideways * sideTexel
            return CGPoint(x: point.x + x * u - y * v, y: point.y + y * u + x * v - rise * riseTexel)
        }
        let hull = [p(-8, -3), p(-8, 3), p(4, 3), p(10, 0), p(4, -3)]
        fill(context: &context, hull, color: nightColor(72, 109, 120, sample: sample))
        fill(context: &context, [p(-6, -2, 1), p(-6, 2, 1), p(4, 2, 1), p(7, 0, 1), p(4, -2, 1)],
             color: nightColor(192, 163, 124, sample: sample))
        fill(context: &context, [p(-3, -2, 1), p(-3, 2, 1), p(-3, 2, 5), p(-3, -2, 5)],
             color: nightColor(166, 157, 132, sample: sample))
        fill(context: &context, [p(-3, 2, 1), p(3, 2, 1), p(3, 2, 5), p(-3, 2, 5)],
             color: nightColor(217, 190, 159, sample: sample))
        fill(context: &context, [p(-4, -2, 5), p(-4, 2, 5), p(4, 2, 5), p(4, -2, 5)],
             color: nightColor(154, 84, 69, sample: sample))
    }

    func drawFerryFX(context: inout GraphicsContext, lantern: CGPoint, horn: Date?, celebration: Double,
                     celebrationElapsed: TimeInterval?, date: Date, sample: CityPalette.Sample) {
        if sample.night > 0.25 {
            let warm = Color(red: 1, green: 0.75, blue: 0.38)
            fillSoftRadialEllipse(context: &context, center: lantern, radiusX: 6.5, radiusY: 5,
                                  color: warm.opacity(0.5))
            context.fill(Path(CGRect(x: lantern.x - 0.7, y: lantern.y - 0.7, width: 1.4, height: 1.4)),
                         with: .color(warm))
        }
        let whistle = CGPoint(x: lantern.x, y: lantern.y - 4)
        func toot(_ progress: Double, intensity: Double, offset: CGFloat = 0, in draw: inout GraphicsContext) {
            let t = reduceMotion ? 0.3 : progress
            let source = CGPoint(x: whistle.x + offset, y: whistle.y)
            draw.opacity *= intensity
            for i in 0..<4 {
                let lag = max(0, t - Double(i) * 0.07)
                let x = source.x + Double(i - 1) * lag * 6
                let y = source.y - lag * 21
                let spread = 1.3 + lag * 3
                draw.fill(Path(ellipseIn: CGRect(x: x - spread, y: y - spread, width: spread * 2, height: spread * 2)),
                          with: .color(Color.white.opacity((0.46 - Double(i) * 0.07) * (1 - t))))
            }
            CityWeatherFX.drawHornSpark(context: &draw, at: source, progress: t)
        }
        if let manual = CityWorldSimulation.eventProgress(since: horn, duration: 1.2, at: date) {
            var draw = context
            toot(manual, intensity: 1, in: &draw)
        } else if let age = celebrationElapsed, celebration > 0.12, (0..<1.25).contains(age) {
            if age < 0.8 {
                var draw = context
                toot(age / 0.8, intensity: celebration, in: &draw)
            }
            if age >= 0.55 {
                var draw = context
                toot((age - 0.55) / 0.7, intensity: celebration, offset: 2.5, in: &draw)
            }
        }
    }
}
