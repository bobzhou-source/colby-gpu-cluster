import CoreGraphics
import SwiftUI

/// Projected, palette-independent stamps shared by retained ground tiles and
/// the live receiver pass. No contour tracing or terrain sampling at draw time.
struct CanyonArtwork: Sendable {
    enum Tone: Int, CaseIterable, Sendable {
        case waterDeep, waterJade, waterShallows, foam, whitewater
        case shale, slate, basalt, amber, damp, cleft, gravel, quartz
        case moss, grass, grassLight, coniferDark, conifer, coniferTip, trunk

        var pigment: RGB {
            switch self {
            case .waterDeep: RGB(r: 45, g: 112, b: 134)
            case .waterJade: RGB(r: 58, g: 130, b: 145)
            case .waterShallows: RGB(r: 73, g: 147, b: 150)
            case .foam: RGB(r: 143, g: 198, b: 196)
            case .whitewater: RGB(r: 207, g: 230, b: 220)
            case .shale: RGB(r: 111, g: 111, b: 114)
            case .slate: RGB(r: 89, g: 95, b: 105)
            case .basalt: RGB(r: 73, g: 80, b: 92)
            case .amber: RGB(r: 139, g: 124, b: 99)
            case .damp: RGB(r: 75, g: 103, b: 101)
            case .cleft: RGB(r: 55, g: 64, b: 74)
            case .gravel: RGB(r: 139, g: 141, b: 113)
            case .quartz: RGB(r: 181, g: 172, b: 143)
            case .moss: RGB(r: 108, g: 127, b: 80)
            case .grass: RGB(r: 130, g: 147, b: 82)
            case .grassLight: RGB(r: 162, g: 172, b: 106)
            case .coniferDark: RGB(r: 48, g: 80, b: 65)
            case .conifer: RGB(r: 76, g: 111, b: 71)
            case .coniferTip: RGB(r: 117, g: 144, b: 82)
            case .trunk: RGB(r: 80, g: 67, b: 59)
            }
        }
    }

    let layers: [(tone: Tone, path: Path)]
    let water: Path
    let waterBounds: CGRect

    init(rim: CGRect, opening: Path, north: [CGPoint], west: [CGPoint], columns: Int, rows: Int,
         dx: CGFloat, dy: CGFloat, levels: [Int8], sites: [LandingSite]) {
        let waterline = CanyonTerrain.waterZ
        var stamps: [Int: Path] = [:]
        var surface = Path(), occluders = Path()
        let paletteStride = 32 // Palette indices in each quarter-height stratum.
        let strata: [CGFloat] = [-16, -13, -9, -5, -2, 0]
        func add(_ points: [CGPoint], at level: CGFloat, tone: Tone, occludes: Bool = false) {
            guard let first = points.first else { return }
            let key = Int((level * 4).rounded()) * paletteStride + tone.rawValue
            stamps[key, default: Path()].move(to: first)
            for point in points.dropFirst() { stamps[key, default: Path()].addLine(to: point) }
            stamps[key, default: Path()].closeSubpath()
            if occludes {
                occluders.move(to: first)
                for point in points.dropFirst() { occluders.addLine(to: point) }
                occluders.closeSubpath()
            }
        }
        func roll(_ i: Int, _ j: Int) -> Int {
            let hash = (i &* 104729) ^ (j &* 7919) ^ ((i + j) &* 127)
            return (hash ^ (hash >> 9)) & 1023
        }
        func elevation(_ i: Int, _ j: Int) -> CGFloat {
            guard i >= 0, j >= 0, i < columns, j < rows else { return 0 }
            return CGFloat(levels[j * columns + i]) * 0.25
        }
        func inundated(_ i: Int, _ j: Int) -> Bool { elevation(i, j) < waterline }
        func ground(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ d: CGFloat, _ z: CGFloat) -> [CGPoint] {
            [IsoProjection.project(x, y, z), IsoProjection.project(x + w, y, z),
             IsoProjection.project(x + w, y + d, z), IsoProjection.project(x, y + d, z)]
        }
        // All occluding subpaths must wind the same way so adjacent strata
        // join, rather than punching holes where two rock faces overlap.
        func face(_ x: CGFloat, _ y: CGFloat, _ ex: CGFloat, _ ey: CGFloat, _ low: CGFloat, _ high: CGFloat,
                  shade: CGFloat, seed: Int) {
            var bottom = low
            for seam in strata where seam > bottom {
                let top = min(high, seam)
                let grain = seed % 9
                let color: Tone = if seam <= -16 { .damp }
                else if seam <= -13 { grain <= 2 ? .cleft : .basalt }
                else if seam <= -9 { grain <= 1 ? .shale : .slate }
                else if seam <= -5 && grain <= 1 { .amber }
                else if seam > -5 && (1...3).contains(grain) { .moss }
                else { shade == 0 ? .shale : .slate }
                let a = IsoProjection.project(x, y, top), b = IsoProjection.project(ex, ey, top)
                let c = IsoProjection.project(ex, ey, bottom), d = IsoProjection.project(x, y, bottom)
                add(a.x <= b.x ? [a, b, c, d] : [b, a, d, c], at: top, tone: color, occludes: true)
                bottom = top
                if top >= high { break }
            }
        }
        // Ribs run *into* the canyon, not down a single wall plane. Alternating
        // slanted faces and exposed benches carry scree and juniper down the cut.
        let downhill: [(run: CGFloat, z: CGFloat)] = [
            (0, 0), (0.21, -1.35), (0.74, -1.67), (1.10, -3.75),
            (1.68, -4.06), (2.02, -6.35), (2.72, -6.73), (3.15, -9.15),
        ]
        for (side, edge) in [north, west].enumerated() {
            func flight(_ index: Int) -> [CGPoint] {
                let p = edge[index]
                let bend = 0.26 * sin(CGFloat(index) * 0.64) + 0.19 * sin(CGFloat(index) * 2.02)
                return downhill.map { step in
                    let run = step.run * (1 + bend)
                    let z = step.z * (1 + 0.53 * bend)
                    return side == 0 ? IsoProjection.project(p.x + bend * run, p.y + run, z)
                                     : IsoProjection.project(p.x + run, p.y + bend * run, z)
                }
            }
            var a = flight(0)
            for i in 1..<edge.count {
                let b = flight(i), seed = roll(i, side + 9)
                for k in 1..<downhill.count {
                    let color: Tone
                    switch k {
                    case 1: color = seed % 3 == 0 ? .slate : .moss
                    case 2: color = seed % 4 == 0 ? .quartz : .grass
                    case 3: color = seed % 5 == 0 ? .amber : side == 0 ? .shale : .slate
                    case 4: color = seed % 3 == 0 ? .grassLight : .gravel
                    case 5: color = seed % 4 == 0 ? .slate : .shale
                    case 6: color = seed % 4 == 0 ? .quartz : .moss
                    default: color = seed % 5 == 0 ? .amber : .slate
                    }
                    let face = a[k - 1].x < b[k - 1].x
                        ? [a[k - 1], b[k - 1], b[k], a[k]]
                        : [b[k - 1], a[k - 1], a[k], b[k]]
                    add(face, at: downhill[k - 1].z + 0.22, tone: color, occludes: true)
                }
                a = b
            }
        }

        func category(_ i: Int, _ j: Int, _ h: CGFloat) -> Tone {
            if h < waterline {
                if h == CanyonTerrain.riverbedZ { return sin(CGFloat(i) * 0.47 - CGFloat(j) * 0.31) > 0.23 ? .waterJade : .waterDeep }
                return .waterShallows
            }
            let green = sin(CGFloat(i) * 0.19 + CGFloat(j) * 0.31) + sin(CGFloat(j) * 0.16 - CGFloat(i) * 0.37)
            if h > -16.15 && green > -0.74 { return green > 0.12 ? .grass : .moss }
            if h > -11 && roll(i / 3, j / 3) % 7 == 0 { return .amber }
            return h < -16.85 ? .damp : .gravel
        }
        for j in 0..<rows {
            let y = rim.minY + CGFloat(j) * dy
            var i = 0
            while i < columns {
                let h = elevation(i, j)
                guard h < 0 else { i += 1; continue }
                let tone = category(i, j, h)
                let wet = h < waterline
                let z = wet ? waterline : h
                var end = i + 1
                while end < columns, elevation(end, j) == h, category(end, j, h) == tone { end += 1 }
                let points = ground(rim.minX + CGFloat(i) * dx, y, CGFloat(end - i) * dx, dy, z)
                add(points, at: z, tone: tone, occludes: !wet)
                if wet { surface.addLines(points); surface.closeSubpath() }
                i = end
            }
            for i in 0..<columns {
                let x = rim.minX + CGFloat(i) * dx, h = elevation(i, j)
                let seed = roll(i, j)
                let hx = max(waterline, elevation(i + 1, j)), hy = max(waterline, elevation(i, j + 1))
                if h < 0 && h > hx { face(x + dx, y, x + dx, y + dy, hx, h, shade: 0, seed: seed) }
                if h < 0 && h > hy { face(x, y + dy, x + dx, y + dy, hy, h, shade: 1, seed: seed) }
                guard h < 0 else { continue }
                if h < waterline {
                    guard seed % 17 < 3 else { continue }
                    let yFlow = inundated(i, j + 1) && inundated(i, j - 1)
                    let edge = hx > waterline || hy > waterline || !inundated(i - 1, j) || !inundated(i, j - 1)
                    guard edge || seed % 7 < 2 else { continue }
                    let a = x + dx * 0.28, b = y + dy * 0.34
                    for ripple in 0...1 {
                        let drift = CGFloat(ripple) * 0.21
                        let run = 0.31 + CGFloat(seed % 6) * 0.08
                        let w: CGFloat = yFlow ? 0.095 : run, d: CGFloat = yFlow ? run : 0.095
                        add(ground(a + drift, b - drift * 0.31, w, d, waterline), at: waterline,
                            tone: ripple == 0 || !edge ? .foam : .whitewater)
                    }
                    if edge && seed % 5 == 0 {
                        rock(x + dx * 0.57, y + dy * 0.56, at: waterline, width: 0.45 + CGFloat(seed % 7) * 0.07,
                             height: 0.42 + CGFloat(seed % 3) * 0.13, seed: seed)
                    }
                } else if seed % 10 < 4 {
                    let a = x + dx * 0.29, b = y + dy * 0.22
                    let coast = inundated(i + 1, j) || inundated(i, j + 1) || inundated(i - 1, j) || inundated(i, j - 1)
                    if coast || (h > -11 && seed % 5 == 0) {
                        rock(a + 0.14, b + 0.08, at: h, width: 0.23 + CGFloat(seed % 7) * 0.045,
                             height: 0.25 + CGFloat(seed % 5) * 0.16, seed: seed)
                    } else {
                        let color: Tone = seed % 3 == 0 ? .grassLight : .moss
                        let p = IsoProjection.project(a, b, h)
                        let q = IsoProjection.project(a + dx * 0.65, b + dy * 0.32, h)
                        add([CGPoint(x: p.x - 1.9, y: p.y + 0.2), CGPoint(x: p.x, y: p.y - 0.83),
                             CGPoint(x: q.x + 1, y: q.y - 0.4), CGPoint(x: q.x - 1.2, y: q.y + 0.65)],
                            at: h, tone: color)
                    }
                }
            }
        }

        func rock(_ x: CGFloat, _ y: CGFloat, at z: CGFloat, width: CGFloat, height: CGFloat, seed: Int) {
            let side = width * 0.7, top = z + height
            let a = IsoProjection.project(x - width, y - side * 0.2, top - height * 0.30)
            let b = IsoProjection.project(x - width * 0.25, y - side, top)
            let c = IsoProjection.project(x + width * 0.58, y - side * 0.63, top)
            let d = IsoProjection.project(x + width, y + side * 0.33, top - height * 0.15)
            let e = IsoProjection.project(x + width * 0.1, y + side, top - height * 0.25)
            let f = IsoProjection.project(x - width * 0.62, y + side * 0.73, top - height * 0.24)
            let foot = IsoProjection.project(x + width * 0.12, y + side * 0.94, z)
            add([a, b, c, d, e, f], at: top, tone: seed % 4 == 0 ? .moss : .gravel, occludes: z <= waterline)
            let seam = CGPoint(x: (b.x + d.x) * 0.5, y: (b.y + d.y) * 0.5)
            add([b, c, seam], at: top, tone: seed % 4 == 0 ? .grassLight : .quartz)
            add([f, e, foot, IsoProjection.project(x - width * 0.66, y + side * 0.68, z)], at: top,
                tone: .basalt, occludes: z <= waterline)
            add([e, d, IsoProjection.project(x + width * 0.94, y + side * 0.26, z), foot], at: top,
                tone: .slate, occludes: z <= waterline)
        }
        func pine(_ x: CGFloat, _ y: CGFloat, at z: CGFloat, height: CGFloat, width: CGFloat) {
            let foot = IsoProjection.project(x, y, z), tip = IsoProjection.project(x, y, z + height)
            add([CGPoint(x: foot.x - 0.55, y: foot.y), CGPoint(x: foot.x + 0.65, y: foot.y),
                 CGPoint(x: foot.x + 0.4, y: tip.y + 1), CGPoint(x: foot.x - 0.45, y: tip.y + 1)],
                at: z + height * 0.18, tone: .trunk)
            for spray in 0..<3 {
                let h = CGFloat(spray) * height * 0.235
                let center = IsoProjection.project(x, y, z + height * 0.20 + h)
                let w = width * IsoProjection.s * (1 - CGFloat(spray) * 0.21)
                let apex = CGPoint(x: center.x - 0.2, y: center.y - height * 0.38 * IsoProjection.fz)
                let left = CGPoint(x: center.x - w, y: center.y + 0.3)
                let right = CGPoint(x: center.x + w, y: center.y - 0.2)
                let skirt = CGPoint(x: center.x + 0.19 * w, y: center.y + w * 0.31)
                add([apex, right, skirt], at: z + h + height * 0.37, tone: .coniferDark, occludes: true)
                add([left, apex, skirt], at: z + h + height * 0.37,
                    tone: spray == 2 ? .coniferTip : .conifer, occludes: true)
            }
        }
        // Riparian groves occupy the exposed ledges, but the sockets and
        // waterfall approaches remain clear. All feet sample their own step.
        func clear(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let point = CGPoint(x: x, y: y)
            return !sites.contains {
                $0.footprint.insetBy(dx: -0.52, dy: -0.52).contains(point)
                    || $0.receivesSpill(point)
                    || hypot($0.powerAnchor.x - x, $0.powerAnchor.y - y) < 0.93
            }
        }
        for j in stride(from: 1, to: rows - 1, by: 3) {
            for i in stride(from: 1, to: columns - 1, by: 3) {
                let seed = roll(i, j), h = elevation(i, j)
                guard h < -1.6, h > -17, seed % 9 < 7 else { continue }
                let x = rim.minX + (CGFloat(i) + 0.55) * dx
                let y = rim.minY + (CGFloat(j) + 0.51) * dy
                guard clear(x, y) else { continue }
                let grove = sin(CGFloat(i) * 0.20) + sin(CGFloat(j) * 0.17 + CGFloat(i) * 0.12)
                if grove > -0.82 && seed % 7 < 4 {
                    let height = 2.10 + CGFloat(seed % 13) * 0.13
                    pine(x, y, at: h, height: height, width: 0.32 + height * 0.18)
                    for (di, dj) in [(1, 1), (-1, 0)] {
                        let nx = x + CGFloat(di) * dx, ny = y + CGFloat(dj) * dy
                        let floor = elevation(i + di, j + dj)
                        if floor > -17 && floor < -1.6 && clear(nx, ny) {
                            pine(nx, ny, at: floor, height: height * (di < 0 ? 0.62 : 0.78), width: 0.25 + height * 0.14)
                        }
                    }
                } else if seed % 5 < 3 {
                    rock(x, y, at: h, width: 0.31 + CGFloat(seed % 6) * 0.076, height: 0.31 + CGFloat(seed % 4) * 0.13,
                         seed: seed)
                } else {
                    let size = 0.26 + CGFloat(seed % 5) * 0.11
                    add(ground(x - size, y - 0.28, size * 2, 0.56, h + 0.20), at: h + 0.20, tone: .conifer)
                    add(ground(x - size * 0.58, y - 0.18, size, 0.35, h + 0.38), at: h + 0.38, tone: .coniferTip)
                }
            }
        }
        self.layers = stamps.keys.sorted().compactMap { key in
            let index = (key % paletteStride + paletteStride) % paletteStride
            guard let tone = Tone(rawValue: index), let path = stamps[key] else { return nil }
            return (tone, path)
        }
        let water = surface.intersection(opening).subtracting(occluders)
        self.water = water
        self.waterBounds = water.boundingRect
    }
}
