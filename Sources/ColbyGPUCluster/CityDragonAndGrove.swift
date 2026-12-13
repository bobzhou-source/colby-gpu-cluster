import SwiftUI

/// Shared by the flight's culling, hit bounds and sunlight projection. All
/// dimensions here are in the dragon stack's local coarse texels.
enum CityDragonScene {
    private static let sculptPitch =
        CGFloat(CityVoxelFantasy.skySculptDensity) * CityVoxelFantasy.dragonScale * CityFantasyFX.texel

    static func bounds(at anchor: CGPoint, angle: Int, rise: CGVector = CGVector(dx: 0, dy: -1)) -> CGRect {
        let axisX = CityVoxelStack.screenDirection(local: CGVector(dx: 1, dy: 0), angleStep: angle)
        let axisY = CityVoxelStack.screenDirection(local: CGVector(dx: 0, dy: 1), angleStep: angle)
        // Contract with the sculpt: nose at +34, tail at -52, sails at ±36,
        // horns at +39. Pad for the normalized ink fringe at either stride.
        let midX = anchor.x - 9 * axisX.dx * sculptPitch + 19.5 * rise.dx * sculptPitch
        let midY = anchor.y - 9 * axisX.dy * sculptPitch + 19.5 * rise.dy * sculptPitch
        let rx = (43 * abs(axisX.dx) + 36 * abs(axisY.dx) + 19.5 * abs(rise.dx)) * sculptPitch + 3
        let ry = (43 * abs(axisX.dy) + 36 * abs(axisY.dy) + 19.5 * abs(rise.dy)) * sculptPitch + 3
        return CGRect(x: midX - rx, y: midY - ry, width: 2 * rx, height: 2 * ry)
    }

    /// Same bucketed ray as the cached voxel cast. Move the stamp by the
    /// altitude term instead of rerasterizing each time the body heaves.
    static func shadowProjection(_ dragon: CityFantasyFrame.Dragon, lighting: CityLighting.Sample)
        -> (anchor: CGPoint, rise: CGVector) {
        let geometry = lighting.geometryKey
        let dx = CGFloat(geometry.shadowXQuarterUnits) / 40
        let dy = CGFloat(geometry.shadowYQuarterUnits) / 40
        return (IsoProjection.project(dragon.x + dx * dragon.z, dragon.y + dy * dragon.z),
                CGVector(dx: dx - dy, dy: (dx + dy) * IsoProjection.fy / IsoProjection.s))
    }

    static let swiftCount = 5

    static func swift(_ index: Int, around dragon: CityFantasyFrame.Dragon, time: TimeInterval)
        -> (point: CGPoint, angle: Int, beat: Int, altitude: CGFloat) {
        let clock = CGFloat(time)
        let omega = 0.64 + 0.055 * CGFloat(index % 3)
        let theta = clock * omega + CGFloat(index) * 2 * .pi / CGFloat(swiftCount)
        let c = cos(theta), s = sin(theta), forward = cos(dragon.heading), right = sin(dragon.heading)
        // Elongated orbit: birds pass underneath the wing on the inside
        // turn, then climb clear on the outside turn.
        let localX = -6.4 + 9.2 * c, localY = 14.8 * s
        let x = dragon.x + localX * forward - localY * right
        let y = dragon.y + localX * right + localY * forward
        let z = dragon.z - 3.5 + 1.2 * cos(theta + 0.7)
        let heading = dragon.heading + atan2(14.8 * c, 3.2 / omega - 9.2 * s)
        let beat = Int(((clock * 3.8 + CGFloat(index) * 0.57) * 4).rounded(.down)) & 3
        return (IsoProjection.project(x, y, z), CityVoxelStack.angleStep(heading: heading), beat, z)
    }

    static func drawSunbeams(context: inout GraphicsContext, at anchor: CGPoint,
                             lighting: CityLighting.Sample, daylight: Double) {
        let opacity = daylight * (0.11 + (1 - lighting.altitude) * 0.20)
        guard opacity > 0.025 else { return }
        let towardShade = CGFloat(-lighting.screenSide), down: CGFloat = 0.8
        let length = hypot(towardShade, down)
        let dx = towardShade / length, dy = down / length
        let gold = CityFantasyFX.color(0xFFDA94)
        let gradient = Gradient(stops: [
            .init(color: .clear, location: 0), .init(color: gold.opacity(opacity * 0.72), location: 0.23),
            .init(color: gold.opacity(opacity), location: 0.49), .init(color: .clear, location: 1)
        ])
        var beams = context
        beams.blendMode = .screen
        for (lane, reach, width) in [(-33.0, 68.0, 7.0), (-12.0, 54.0, 4.0), (25.0, 62.0, 9.0)] as [(CGFloat, CGFloat, CGFloat)] {
            let cx = anchor.x - dy * lane, cy = anchor.y + dx * lane
            let start = CGPoint(x: cx - dx * reach, y: cy - dy * reach)
            let end = CGPoint(x: cx + dx * reach, y: cy + dy * reach)
            var shaft = Path()
            shaft.move(to: CGPoint(x: start.x - dy * width * 0.38, y: start.y + dx * width * 0.38))
            shaft.addLine(to: CGPoint(x: start.x + dy * width * 0.38, y: start.y - dx * width * 0.38))
            shaft.addLine(to: CGPoint(x: end.x + dy * width, y: end.y - dx * width))
            shaft.addLine(to: CGPoint(x: end.x - dy * width, y: end.y + dx * width))
            shaft.closeSubpath()
            beams.fill(shaft, with: .linearGradient(gradient, startPoint: start, endPoint: end))
        }
    }

    static func drawMotes(context: inout GraphicsContext, around dragon: CityFantasyFrame.Dragon, time: TimeInterval) {
        var dust = Path(), gleams = Path()
        let forward = cos(dragon.heading), right = sin(dragon.heading)
        for i in 0..<22 {
            let slot = time * 0.48 + Double(i) / 22
            let u = CGFloat(slot - floor(slot))
            let x = -1.6 - 11.4 * u
            let y = CGFloat(i % 2 == 0 ? 1 : -1) * (1.3 + 4.0 * u) + sin(CGFloat(i) * 2.4 + u * 5) * 1.7
            let z = dragon.z + 1.8 - 4.4 * u + 1.2 * cos(CGFloat(i) * 1.7 + u * 4)
            let point = IsoProjection.project(dragon.x + forward * x - right * y, dragon.y + right * x + forward * y, z)
            if i.isMultiple(of: 4), u < 0.68 {
                CityFantasyFX.addTexel(&gleams, point, 5)
            } else {
                CityFantasyFX.addTexel(&dust, point, 3)
            }
        }
        CityFantasyFX.fill(&context, dust, 0xF7BC62, 0.56)
        CityFantasyFX.fill(&context, gleams, 0xFFE5A2, 0.87)
    }
}

enum CityFairyGroveFX {
    static func insectActivity(glow: Double, night: Double) -> (butterflies: Double, fireflies: Double) {
        guard glow > 0 else { return (0, 0) }
        let t = max(0, min(1, (night - 0.30) / 0.40))
        let dusk = t * t * (3 - 2 * t)
        let activity = 0.52 + 0.48 * sqrt(glow)
        return (activity * (1 - dusk), activity * dusk)
    }

    static func drawInsects(context: inout GraphicsContext, center: CGPoint, glow: Double, night: Double, time: TimeInterval) {
        let activity = insectActivity(glow: glow, night: night)
        guard activity.butterflies > 0.02 || activity.fireflies > 0.02 else { return }
        let clock = CGFloat(time)
        if activity.butterflies > 0.02 {
            var amber = Path(), blue = Path(), body = Path()
            let b = CityFantasyFX.texel
            for i in 0..<5 {
                let seed = CGFloat(i)
                let a = seed * 2.4 + clock * (i.isMultiple(of: 2) ? 0.82 : -0.63)
                let r = 0.64 + 0.30 * sin(seed * 1.8 + clock * 1.1)
                let z = 0.62 + 0.32 * cos(clock * 1.7 + seed * 2.7)
                let p = IsoProjection.project(center.x + r * cos(a), center.y + r * sin(a), z)
                let width = (1.2 + 3.2 * abs(sin(clock * 16 + seed))) * b
                let left = CGPoint(x: p.x - width, y: p.y - b), right = CGPoint(x: p.x + width, y: p.y - b)
                if i.isMultiple(of: 2) {
                    CityFantasyFX.addTexel(&amber, left, 4)
                    CityFantasyFX.addTexel(&amber, right, 4)
                } else {
                    CityFantasyFX.addTexel(&blue, left, 4)
                    CityFantasyFX.addTexel(&blue, right, 4)
                }
                CityFantasyFX.addTexel(&body, p, 2)
            }
            CityFantasyFX.fill(&context, amber, 0xFFBF5C, activity.butterflies)
            CityFantasyFX.fill(&context, blue, 0x86DDEC, activity.butterflies)
            CityFantasyFX.fill(&context, body, 0x532F36, activity.butterflies)
        }
        if activity.fireflies > 0.02 {
            var dim = Path(), gleams = Path(), cores = Path()
            for i in 0..<10 {
                let seed = CGFloat(i)
                let a = seed * 2.4 + clock * 0.43
                let r = 0.66 + 0.40 * sin(clock * 0.73 + seed * 1.8)
                let z = 0.43 + 0.40 * (0.5 + 0.5 * sin(clock * 0.91 + seed))
                let p = IsoProjection.project(center.x + r * cos(a), center.y + r * sin(a), z)
                if sin(clock * 3.6 + seed * 2.3) > 0 {
                    CityFantasyFX.addTexel(&gleams, p, 7)
                    CityFantasyFX.addTexel(&cores, p, 4)
                } else {
                    CityFantasyFX.addTexel(&dim, p, 3)
                }
            }
            CityFantasyFX.fill(&context, gleams, 0xDDE982, 0.22 * activity.fireflies)
            CityFantasyFX.fill(&context, dim, 0xCFEA80, 0.58 * activity.fireflies)
            CityFantasyFX.fill(&context, cores, 0xF6FFA2, activity.fireflies)
        }
    }
}
