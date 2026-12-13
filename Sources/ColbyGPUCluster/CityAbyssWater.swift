import SwiftUI

/// Fixed river contours and seeded whitecap sites; only the current's short
/// strokes and the shore fog advance with time.
@MainActor
private struct CityAbyssWaterGeometry {
    struct Crest {
        let center: CGPoint
        let phase: CGFloat
        let length: CGFloat
        let lean: CGFloat
        let whitecap: Bool
    }

    let wet: Path
    let shelf: Path
    let channel: Path
    let trench: Path
    let bounds: CGRect

    init(recessed: Bool) {
        let z = recessed ? CityWaterline.surfaceZ : 0
        let stations = CityScape.riverStations
        let shore = recessed ? CityShoreline.bevelRun + 0.08 : 0.20
        func band(_ low: CGFloat, _ high: CGFloat) -> Path {
            func p(_ station: CityScape.RiverStation, _ ratio: CGFloat) -> CGPoint {
                let west = station.west + 0.20, east = station.east - shore
                return IsoProjection.project(station.x + west + (east - west) * ratio, station.y, z)
            }
            var path = Path()
            path.addLines(stations.map { p($0, low) } + stations.reversed().map { p($0, high) })
            path.closeSubpath()
            return path
        }
        let shelf = band(0, 1)
        self.shelf = shelf
        channel = band(0.13, 0.85)
        trench = band(0.34, 0.74)
        bounds = shelf.boundingRect
        var wet = shelf
        wet.addPath(CityShoreline.islandLens(expand: recessed ? CityShoreline.islandSandStep + 0.36 : 0.30,
                                            z: recessed ? z / 2 : 0))
        self.wet = wet
    }

    static let recessed = CityAbyssWaterGeometry(recessed: true)
    static let flat = CityAbyssWaterGeometry(recessed: false)

    static let crests: [Crest] = {
        var crests: [Crest] = []
        crests.reserveCapacity(CityScape.riverStationCount * 3)
        for station in CityScape.riverStations.dropFirst().dropLast() {
            let count = CityScape.riverLagoonRange.contains(station.s) ? 10 : 2
            for index in 0..<count {
                let seed = UInt(bitPattern: cityStableByteHash("abyss-crest-\(Int(station.s * 600))-\(index)"))
                let s = station.s + CGFloat(seed % 13) * 0.001 - 0.006
                let half = CityScape.riverHalfWidth(s), east = half + CityScape.riverLagoonBulge(s)
                let u = 0.08 + CGFloat((seed >> 8) % 85) * 0.01
                let world = CityScape.riverPoint(s, lateral: -half + (half + east) * u)
                guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
                crests.append(Crest(center: IsoProjection.project(world.x, world.y),
                                    phase: CGFloat((seed >> 16) % 100) * 0.15,
                                    length: 2.6 + CGFloat((seed >> 24) % 10) * 0.44,
                                    lean: CGFloat(Int((seed >> 29) % 9) - 4) * 0.23, whitecap: (seed >> 5) % 3 == 0))
            }
        }
        return crests
    }()
}

private enum CityAbyssGulls {
    static let scale: CGFloat = 3.25
    static let flightTime = 7.5
    static let count = 7
    static let keys = (0..<4).map { "fantasy.rlyeh.gull.\($0)" }

    static func stack(beat: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-3, -1, 0, 6, 2, 2, 0xC6CDCB, material: .matte)
        stack.box(2, -1, 1, 2, 2, 2, 0xE5E7DF, material: .matte)
        stack.box(4, 0, 1, 2, 1, 1, 0xB3A482, material: .matte)
        stack.box(-5, -1, 0, 3, 2, 1, 0xABB6B6, material: .matte)
        let lift = [1, 3, 1, -2][beat]
        for side in [-1, 1] {
            for span in 0..<7 {
                let y = side == 1 ? span + 1 : -span - 2
                let z = lift * span / 5
                stack.box(1 - span / 2, y, z, span < 4 ? 3 : 2, 1, 1,
                          span > 4 ? 0x525F63 : 0xD0D9D6, material: .matte)
            }
        }
        return stack
    }
}

extension CityRenderer {
    func clipAbyssWater(_ context: inout GraphicsContext) {
        let geometry = renderStyle == .voxel ? CityAbyssWaterGeometry.recessed : .flat
        context.clip(to: geometry.wet, style: FillStyle(eoFill: true))
    }

    func drawAbyssWater(context: inout GraphicsContext, cthulhu: CityFantasyFrame.Cthulhu, time: TimeInterval,
                        sample: CityPalette.Sample, wind: Double, visible: CGRect) {
        let voxel = renderStyle == .voxel
        let geometry = voxel ? CityAbyssWaterGeometry.recessed : .flat
        guard visible.intersects(geometry.bounds.insetBy(dx: -12, dy: -12)) else { return }
        let risen = cthulhu.stage == .risen
        let power = risen ? 1.0 : 0.76
        var surface = context
        clipAbyssWater(&surface)
        // A silted shelf and submerged trench, not a color filter over land.
        surface.fill(geometry.shelf, with: .color(nightified(RGB(r: 49, g: 82, b: 77), sample: sample).opacity(0.91 * power)))
        surface.fill(geometry.channel, with: .color(nightified(RGB(r: 19, g: 44, b: 43), sample: sample).opacity(0.92 * power)))
        surface.fill(geometry.trench, with: .color(nightified(RGB(r: 9, g: 25, b: 24), sample: sample).opacity(0.88 * power)))

        let drop = voxel ? CityWaterline.screenDrop : 0
        let drift = CGFloat(time * (0.9 + 0.7 * wind))
        var breaking = Path(), ripple = Path(), trough = Path()
        for crest in CityAbyssWaterGeometry.crests {
            let p = CGPoint(x: crest.center.x, y: crest.center.y + drop)
            guard visible.contains(p) else { continue }
            let cycle = drift + crest.phase
            let roll = sin(cycle)
            let x = p.x + 1.1 * roll, y = p.y + 0.7 * cos(cycle)
            let l = crest.length * (0.87 + 0.13 * roll)
            let dy = crest.lean
            trough.move(to: CGPoint(x: x - l * 0.46, y: y + 1.04))
            trough.addQuadCurve(to: CGPoint(x: x + l * 0.54, y: y + 1.04 + dy),
                                control: CGPoint(x: x, y: y + 0.75 + dy * 0.5))
            let cap = (crest.whitecap || roll > 0.66) && roll > (risen ? -0.35 : 0.22)
            if cap {
                breaking.move(to: CGPoint(x: x - l * 0.5, y: y))
                breaking.addQuadCurve(to: CGPoint(x: x + l * 0.12, y: y + dy * 0.6),
                                      control: CGPoint(x: x - l * 0.21, y: y - 0.55))
                breaking.move(to: CGPoint(x: x + l * 0.28, y: y + dy * 0.64))
                breaking.addLine(to: CGPoint(x: x + l * 0.5, y: y + dy))
            } else {
                ripple.move(to: CGPoint(x: x - l * 0.43, y: y))
                ripple.addQuadCurve(to: CGPoint(x: x + l * 0.36, y: y + dy),
                                    control: CGPoint(x: x - l * 0.01, y: y - 0.38 + dy * 0.5))
            }
        }
        surface.stroke(trough, with: .color(Color(red: 0.02, green: 0.085, blue: 0.08).opacity(0.56 * power)), lineWidth: 1.1)
        surface.stroke(ripple, with: .color(Color(red: 0.57, green: 0.65, blue: 0.64).opacity(0.36 * power)), lineWidth: 0.77)
        surface.stroke(breaking, with: .color(Color(red: 0.85, green: 0.89, blue: 0.87).opacity(0.73 * power)), lineWidth: 1.0)
    }

    func enqueueAbyssMonoliths(_ rocks: [CityAbyssMonolith], queue: inout CityLiveQueue,
                               context: inout GraphicsContext, caster: CityRenderer,
                               seen: (CGFloat, CGFloat, CGFloat) -> Bool) {
        var shadowSurface = context
        var clipped = false
        let z = CityWaterline.surfaceZ
        for rock in rocks {
            let c = rock.center
            guard seen(c.x, c.y, z + rock.height / 2) else { continue }
            let origin = IsoProjection.project(c.x, c.y, z)
            let rect = rock.footprint
            let shape = CityAbyssBasalt.shapes[rock.variant]
            if !clipped {
                clipAbyssWater(&shadowSurface)
                clipped = true
            }
            caster.drawVoxelShadow(context: &shadowSurface, key: rock.stackKey, at: origin,
                                   scale: CityAbyssBasalt.scale, build: shape.stack)
            let box = CityWorldBox(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height, z0: z, z1: z + rock.height)
            queue.enqueue(CitySceneEntity(
                id: rock.stackKey, layer: .world, anchor: CityWorldAnchor(x: c.x, y: c.y, z: z),
                sortKey: IsoProjection.sortKey(x: c.x, y: c.y), box: box
            )) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: rock.stackKey, at: origin, surfaceZ: z, scale: CityAbyssBasalt.scale,
                          nearbyLights: false, build: shape.stack)
            }
        }
    }

    /// A small fan of gulls leaves the shore once at the onset of a new stage.
    /// Never wakes on a clock modulo; the settled storm is empty again.
    func enqueueAbyssGulls(queue: inout CityLiveQueue, site: CGPoint, elapsed: TimeInterval,
                           seen: (CGFloat, CGFloat, CGFloat) -> Bool) {
        let origin = CityFantasyLayout.riverCoordinates(site).s
        guard elapsed >= 0, elapsed < CityAbyssGulls.flightTime else { return }
        for index in 0..<CityAbyssGulls.count {
            let age = reduceMotion ? 1.6 + Double(index % 3) * 0.28 : elapsed - Double(index) * 0.115
            guard age > 0 else { continue }
            let s = origin + CGFloat(index - 3) * 0.009
            let shore = CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)
            let start = CityScape.riverPoint(s, lateral: shore + 0.15 * CGFloat(index % 3))
            let vx = 1.1 + 0.17 * CGFloat(index % 3), vy = CGFloat(index - 3) * 0.61
            let x = start.x + vx * CGFloat(age), y = start.y + vy * CGFloat(age)
            let z = CGFloat(0.25 + 6.5 * (1 - exp(-age * 0.64)) + age * 0.55)
            guard seen(x, y, z) else { continue }
            let point = IsoProjection.project(x, y, z)
            let beat = reduceMotion ? 1 : Int(age * 8 + Double(index)) & 3
            let angle = CityVoxelStack.angleStep(heading: atan2(vy, vx))
            let opacity = min(1, age * 4, (CityAbyssGulls.flightTime - elapsed) * 0.8)
            queue.enqueue(CitySceneEntity(
                id: "abyss-gull-\(index)", layer: .aerial, anchor: CityWorldAnchor(x: x, y: y, z: z),
                sortKey: IsoProjection.sortKey(x: x, y: y),
                projectedVisualBounds: CGRect(x: point.x - 5, y: point.y - 4, width: 10, height: 8)
            )) { [self] ctx in
                var bird = ctx
                bird.opacity *= opacity
                drawVoxel(context: &bird, key: CityAbyssGulls.keys[beat], at: point, angle: angle, surfaceZ: z,
                          scale: CityAbyssGulls.scale, nearbyLights: false) { CityAbyssGulls.stack(beat: beat) }
            }
        }
    }

    /// A short wake on the lee side of a rising tentacle, never a ring.
    func drawAbyssLeeWash(context: inout GraphicsContext, at foot: CGPoint, time: Double, phase: CGFloat) {
        let shift = 0.65 * sin(CGFloat(time) * 1.7 + phase)
        var foam = Path()
        foam.move(to: CGPoint(x: foot.x + shift - 2.3, y: foot.y + 1.8))
        foam.addLine(to: CGPoint(x: foot.x + shift + 0.9, y: foot.y + 1.3))
        foam.move(to: CGPoint(x: foot.x + shift + 2.0, y: foot.y + 1.2))
        foam.addLine(to: CGPoint(x: foot.x + shift + 3.3, y: foot.y + 0.9))
        let salt = Color(red: 0.82, green: 0.86, blue: 0.84)
        context.stroke(foam, with: .color(salt.opacity(0.69)), lineWidth: 0.84)
    }

    func drawAbyssShoreFog(context: inout GraphicsContext, cthulhu: CityFantasyFrame.Cthulhu, time: TimeInterval,
                          wind: Double, visible: CGRect) {
        let originS = CityFantasyLayout.riverCoordinates(cthulhu.site).s
        let power = cthulhu.stage == .risen ? 1.0 : 0.62
        let mist = Color(red: 0.72, green: 0.80, blue: 0.78)
        let visible = visible.insetBy(dx: -46, dy: -16)
        for index in 0..<10 {
            let phase = CGFloat(time * 0.34 + Double(index) * 1.22)
            let side: CGFloat = index.isMultiple(of: 3) ? -1 : 1
            let s = originS + CGFloat(index - 4) * 0.024 + sin(phase) * 0.012
            guard (0.04...0.96).contains(s) else { continue }
            func bankPoint(_ s: CGFloat) -> CGPoint {
                let bulge = side > 0 ? CityScape.riverLagoonBulge(s) : 0
                let offset = side * (CityScape.riverHalfWidth(s) + bulge - 0.6 + cos(phase) * CGFloat(0.7 + wind))
                let p = CityScape.riverPoint(s, lateral: offset)
                return IsoProjection.project(p.x, p.y, 0.22 + sin(phase) * 0.12)
            }
            let c = bankPoint(s)
            guard visible.contains(c) else { continue }
            let a = bankPoint(s - 0.025), b = bankPoint(s + 0.025)
            let dx = b.x - a.x, dy = b.y - a.y
            let length = max(1, hypot(dx, dy))
            let ux = dx / length, uy = dy / length
            let run = 16 + CGFloat(index % 4) * 5 + 2 * sin(phase)
            let loft = 3.4 + CGFloat(index % 3) * 1.1 + 0.8 * cos(phase)
            func p(_ along: CGFloat, _ cross: CGFloat) -> CGPoint {
                CGPoint(x: c.x + ux * along - uy * cross, y: c.y + uy * along + ux * cross)
            }
            var bank = Path()
            bank.move(to: p(-run, 0))
            bank.addCurve(to: p(run, -0.7), control1: p(-run * 0.45, -loft * 1.3), control2: p(run * 0.35, -loft * 0.62))
            bank.addCurve(to: p(-run, 0), control1: p(run * 0.25, loft * 1.1), control2: p(-run * 0.55, loft * 0.68))
            bank.closeSubpath()
            let alpha = power * (0.44 + 0.08 * Double(cos(phase)))
            var wisps = Path()
            for knot in 0..<13 {
                let u = CGFloat(knot - 6) / 7
                let q = p(u * run, 1.7 * sin(phase + u * 6))
                let span = loft * (1 - 0.7 * abs(u))
                wisps.addRect(CGRect(x: q.x - span, y: q.y - span, width: 2 * span, height: 1.4 * span))
            }
            context.fill(wisps, with: .color(mist.opacity(alpha * 0.36)))
            context.fill(bank, with: .linearGradient(
                Gradient(stops: [.init(color: mist.opacity(0), location: 0),
                                 .init(color: mist.opacity(alpha), location: 0.51),
                                 .init(color: mist.opacity(0), location: 1)]),
                startPoint: p(0, -loft), endPoint: p(0, loft)))
        }
    }
}
