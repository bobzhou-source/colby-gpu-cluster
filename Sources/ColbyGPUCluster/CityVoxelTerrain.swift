import CoreGraphics
import SwiftUI

/// One world-space grid feeds the relief voxels, the woodland feet, and the
/// province frame. There are no model-local noise fields or peak footprints at
/// chunk seams. Positive relief joins the depth queue; the retained painter
/// uses the canyon stratum for the recessed rock and river.
struct CityTerrainField {
    static let scale: CGFloat = 2
    static let pitch: CGFloat = 0.5
    static let chunkSide: CGFloat = 12
    private static let texelsPerUnit = CityScale.groundTexelsPerWorldUnit / scale
    private static let cellTexels = Int(pitch * texelsPerUnit)
    private static let chunkCells = Int(chunkSide / pitch)

    struct Chunk {
        let key: String
        let origin: CGPoint
        let box: CityWorldBox
        let screenBounds: CGRect
        let stack: CityVoxelStack
    }

    let bounds: CGRect
    let chunks: [Chunk]
    let projectedBounds: CGRect
    let canyon: CanyonTerrain?
    private let index: CitySceneStaticPaths.ProjectedCullIndex
    private let columns: Int
    private let rows: Int
    private let heights: [Int16]
    private let mask: [UInt8]
    private let river: CityOccupancy.Polygon?
    private let island: CityOccupancy.Polygon?

    init(bounds: CGRect, roads: CityRoadNetwork, occupancy: CityOccupancy,
         reserves: [CGRect], hills: [CitySceneStaticPaths.Hill], island: [(CGFloat, CGFloat)],
         canyon: CanyonTerrain? = nil) {
        self.bounds = bounds
        self.canyon = canyon
        let columns = Int(bounds.width / Self.pitch)
        let rows = Int(bounds.height / Self.pitch)
        self.columns = columns
        self.rows = rows
        var grid = Grid(bounds: bounds, columns: columns, rows: rows)
        // RoadNetwork knows the painted road faces including sidewalks. A
        // capsule also protects the outer bend on a diagonal country leg.
        for road in roads.segments {
            let sidewalk = road.hasSidewalks ? CityRoadNetwork.sidewalkWidth(forHalf: road.half) : 0
            if road.isHorizontal || road.isVertical {
                grid.flatten(roads.asphaltRect(for: road).insetBy(dx: -sidewalk, dy: -sidewalk),
                             skirt: road.layer == .country ? 2.1 : 1.5)
            } else {
                grid.flatten(from: road.a, to: road.b, reach: road.half + sidewalk, skirt: 2.1)
            }
        }
        for footprint in occupancy.footprints {
            let skirt: CGFloat
            switch footprint.tag {
            case .plot, .parkingLot, .parkingDriveway, .campClearing, .bridge: skirt = 2.2
            case .activity, .fixture, .prop, .lamp, .intersection, .parkedCar: skirt = 1.5
            default: continue // Trees use the terrain. Other tags are nested in the grades above.
            }
            grid.flatten(footprint.rect, skirt: skirt)
        }
        for reserve in reserves { grid.flatten(reserve, skirt: 2.5) }
        if let canyon { grid.flatten(canyon.rim, skirt: 2.5) }
        let river = occupancy.polygons.first { $0.tag == .river }
        if let river { grid.flatten(river, skirt: 2.5) }
        self.river = river
        self.island = island.isEmpty ? nil : CityOccupancy.Polygon(
            points: island.map { CGPoint(x: $0.0, y: $0.1) }, tag: .terrain
        )
        grid.shape(hills: hills)
        self.heights = grid.heights
        self.mask = grid.mask
        let chunks = grid.makeChunks()
        self.chunks = chunks
        self.projectedBounds = chunks.reduce(CGRect.null) { $0.union($1.screenBounds) }
        self.index = CitySceneStaticPaths.ProjectedCullIndex(bounds: chunks.map(\.screenBounds), cellSize: 85)
    }

    /// Water is queried at the true polygon boundary (including the dry
    /// braided island), not approximated by the coarser relief cells.
    func elevation(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        let point = CGPoint(x: x, y: y)
        if let bed = canyon?.bedrockZ(at: point) { return max(bed, CanyonTerrain.waterZ) }
        if river?.contains(point) == true, island?.contains(point) != true { return CityWaterline.surfaceZ }
        guard let i = cellIndex(x, y) else { return 0 }
        return CGFloat(heights[i]) / Self.texelsPerUnit
    }

    func flatMask(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        cellIndex(x, y).map { CGFloat(mask[$0]) / 255 } ?? 0
    }

    private func cellIndex(_ x: CGFloat, _ y: CGFloat) -> Int? {
        let u = (x - bounds.minX) / Self.pitch, v = (y - bounds.minY) / Self.pitch
        guard u >= 0, v >= 0, u < CGFloat(columns), v < CGFloat(rows) else { return nil }
        return Int(v) * columns + Int(u)
    }

    func visibleChunks(intersecting rect: CGRect) -> [Int] { index.indices(intersecting: rect) }

    /// Seed a few shared terraces per grove. The bole stays inside its
    /// supporting cell even where a neighboring step descends.
    func foothillPines(avoiding forest: [Tree], occupancy: CityOccupancy) -> [Tree] {
        var pines: [Tree] = []
        let site = 7
        let blocked: Set<CityOccupancy.Tag> = [
            .road, .avenue, .river, .bridge, .parkingLot, .parkingDriveway, .plot,
            .lamp, .campground, .campClearing, .woodland, .prop, .parkedCar, .activity, .fixture, .tree,
        ]
        for row in stride(from: 1, to: rows - 1, by: site) {
            for col in stride(from: 1, to: columns - 1, by: site) {
                // Leave gaps between the denser stands to expose the stone.
                let grove = Self.noise(CGFloat(col) / 19, CGFloat(row) / 19, 53)
                if grove < -0.34 || (grove < 0.12 && Self.hash(col, row, 43) % 3 == 0) { continue }
                var best: (i: Int, j: Int, roll: Int)?
                var bestRank = Int.min
                for j in row..<min(row + site, rows - 1) {
                    for i in col..<min(col + site, columns - 1) {
                        let k = j * columns + i
                        let h = heights[k]
                        guard h >= 36, h <= 108, mask[k] == 255 else { continue }
                        let west = heights[k - 1], east = heights[k + 1]
                        let north = heights[k - columns], south = heights[k + columns]
                        let lo = min(h, min(min(west, east), min(north, south)))
                        let hi = max(h, max(max(west, east), max(north, south)))
                        let step = Int(hi - lo)
                        guard step <= 12 else { continue }
                        let roll = Self.hash(i, j, 47)
                        let rank = roll % 64 - step * 5
                        if rank > bestRank { bestRank = rank; best = (i, j, roll) }
                    }
                }
                guard let (i, j, roll) = best else { continue }
                let x = bounds.minX + (CGFloat(i) + 0.5) * Self.pitch + CGFloat(roll % 13 - 6) * 0.004
                let y = bounds.minY + (CGFloat(j) + 0.5) * Self.pitch + CGFloat(roll / 13 % 13 - 6) * 0.004
                guard !forest.contains(where: { abs($0.x - x) < 2.4 && abs($0.y - y) < 2.4 }),
                      !pines.contains(where: { abs($0.x - x) < 2.0 && abs($0.y - y) < 2.0 }),
                      occupancy.isClear(rect: CGRect(x: x - 0.7, y: y - 0.7, width: 1.4, height: 1.4),
                                        blockedBy: blocked) else { continue }
                pines.append(Tree(x: x, y: y, size: 2.7 + CGFloat(roll % 8) * 0.1, prefersPine: true))
            }
        }
        return pines
    }

    /// Piecewise-constant receiver for a short tree contact shadow. Trimming
    /// the sole print at a terrace lip keeps the shadow off empty space and
    /// the vertical riser below the bole.
    func contactSurface(x: CGFloat, y: CGFloat, radius: CGFloat, z: CGFloat) -> Path {
        var path = Path()
        guard let center = cellIndex(x, y) else { return path }
        let r = Int(ceil(radius / Self.pitch))
        let i = center % columns, j = center / columns
        let h = Int16((z * Self.texelsPerUnit).rounded())
        for row in max(0, j - r)...min(rows - 1, j + r) {
            for col in max(0, i - r)...min(columns - 1, i + r) where heights[row * columns + col] == h {
                let rect = CGRect(x: bounds.minX + CGFloat(col) * Self.pitch,
                                  y: bounds.minY + CGFloat(row) * Self.pitch, width: Self.pitch, height: Self.pitch)
                path.move(to: IsoProjection.project(rect.minX, rect.minY, z))
                path.addLine(to: IsoProjection.project(rect.maxX, rect.minY, z))
                path.addLine(to: IsoProjection.project(rect.maxX, rect.maxY, z))
                path.addLine(to: IsoProjection.project(rect.minX, rect.maxY, z))
                path.closeSubpath()
            }
        }
        return path
    }

    private struct Grid {
        let bounds: CGRect
        let columns: Int
        let rows: Int
        var heights: [Int16]
        var mask: [UInt8]

        init(bounds: CGRect, columns: Int, rows: Int) {
            self.bounds = bounds
            self.columns = columns
            self.rows = rows
            heights = .init(repeating: 0, count: columns * rows)
            mask = .init(repeating: 255, count: columns * rows)
        }

        private func indexRange(_ rect: CGRect) -> (Range<Int>, Range<Int>) {
            func range(_ low: CGFloat, _ high: CGFloat, _ origin: CGFloat, _ limit: Int) -> Range<Int> {
                let start = min(limit, max(0, Int(((low - origin) / pitch).rounded(.down))))
                let end = max(start, min(limit, Int(((high - origin) / pitch).rounded(.up))))
                return start..<end
            }
            return (range(rect.minX, rect.maxX, bounds.minX, columns), range(rect.minY, rect.maxY, bounds.minY, rows))
        }

        private func center(_ i: Int, _ j: Int) -> CGPoint {
            CGPoint(x: bounds.minX + (CGFloat(i) + 0.5) * pitch, y: bounds.minY + (CGFloat(j) + 0.5) * pitch)
        }

        private static let cellMargin = pitch * 2.squareRoot() / 2

        private mutating func grade(_ rect: CGRect, skirt: CGFloat, distance: (CGPoint) -> CGFloat) {
            let reach = skirt + Self.cellMargin
            let (isRange, js) = indexRange(rect.insetBy(dx: -reach, dy: -reach))
            for j in js {
                for i in isRange {
                    let index = j * columns + i
                    guard mask[index] > 0 else { continue }
                    let d = max(0, distance(center(i, j)) - Self.cellMargin)
                    guard d < skirt else { continue }
                    mask[index] = min(mask[index], UInt8((CityTerrainField.ease(d / skirt) * 255).rounded()))
                }
            }
        }

        mutating func flatten(_ rect: CGRect, skirt: CGFloat) {
            grade(rect, skirt: skirt) { p in
                hypot(max(0, rect.minX - p.x, p.x - rect.maxX), max(0, rect.minY - p.y, p.y - rect.maxY))
            }
        }

        mutating func flatten(from a: CGPoint, to b: CGPoint, reach: CGFloat, skirt: CGFloat) {
            let bounds = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            grade(bounds.insetBy(dx: -reach, dy: -reach), skirt: skirt) { cityPointSegmentDistance($0, a, b) - reach }
        }

        mutating func flatten(_ polygon: CityOccupancy.Polygon, skirt: CGFloat) {
            let (isRange, js) = indexRange(polygon.bounds)
            for j in js {
                for i in isRange where polygon.contains(center(i, j)) { mask[j * columns + i] = 0 }
            }
            for i in polygon.points.indices {
                flatten(from: polygon.points[i], to: polygon.points[(i + 1) % polygon.points.count], reach: 0, skirt: skirt)
            }
        }

        mutating func shape(hills: [CitySceneStaticPaths.Hill]) {
            let north = (0..<columns).map {
                CityTerrainField.Ridge(along: (CGFloat($0) + 0.5) * pitch, length: bounds.width, phase: 0.7)
            }
            let west = (0..<rows).map {
                CityTerrainField.Ridge(along: (CGFloat($0) + 0.5) * pitch, length: bounds.height, phase: 1.5)
            }
            for j in 0..<rows {
                let v = (CGFloat(j) + 0.5) * pitch
                for i in 0..<columns {
                    let k = j * columns + i
                    guard mask[k] > 0 else { continue }
                    let u = (CGFloat(i) + 0.5) * pitch
                    let raw = CityTerrainField.highland(u, v, width: bounds.width, depth: bounds.height,
                                                         north: north[i], west: west[j])
                    heights[k] = Self.quantize(raw, mask: mask[k])
                }
            }
            for hill in hills {
                let (isRange, js) = indexRange(CityVoxelTerrain.hillFootprint(hill))
                for j in js {
                    for i in isRange {
                        let k = j * columns + i
                        guard mask[k] > 0 else { continue }
                        let p = center(i, j)
                        let x = (p.x - hill.x) / hill.radius, y = (p.y - hill.y) / hill.radius
                        let radius = hypot(x, y)
                        guard radius < 1 else { continue }
                        let lobes = 0.91 + 0.09 * CityTerrainField.noise(x * 2.8, y * 2.8, 18)
                        let t = max(0, min(1, (radius - 0.12) / (lobes - 0.12)))
                        let h = hill.height * (1 - CityTerrainField.ease(t))
                        heights[k] = max(heights[k], Self.quantize(h, mask: mask[k]))
                    }
                }
            }
        }

        private static func quantize(_ height: CGFloat, mask: UInt8) -> Int16 {
            // Narrow wedges between two overlapping skirts should settle
            // to the same grade as the sidewalk, not form isolated slivers.
            let grade = CGFloat(mask) / 255
            let z = height * grade * (height < 1 ? grade : 1)
            let pitch = z < 2 ? 3 : z < 6 ? 6 : 12
            return Int16(Int((z * texelsPerUnit / CGFloat(pitch)).rounded(.down)) * pitch)
        }

        private func height(_ i: Int, _ j: Int) -> Int {
            i >= 0 && i < columns && j >= 0 && j < rows ? Int(heights[j * columns + i]) : 0
        }

        private func floor(_ i: Int, _ j: Int, top: Int) -> Int {
            // Only +x and +y faces can see the camera at this orientation.
            // Sample the WHOLE field, not the local chunk, on both axes.
            min(top, height(i + 1, j), height(i, j + 1))
        }

        private func cap(_ i: Int, _ j: Int, top: Int) -> Cap {
            let tone = CityTerrainField.hash(i / 3, j / 3, 31)
            let z = CGFloat(top) / texelsPerUnit
            if z > 10.8 && z > 12 + 1.2 * CityTerrainField.noise(CGFloat(i) / 11, CGFloat(j) / 11, 39) {
                return Self.snow[tone % Self.snow.count]
            }
            if z > 6.2 + CGFloat(tone % 4) * 0.24 {
                return Self.granite[tone % Self.granite.count]
            }
            if z > 3.3 + CGFloat(tone % 4) * 0.38 || (z > 1.0 && tone % 7 == 0) {
                return Self.alpine[tone % Self.alpine.count]
            }
            if mask[j * columns + i] < 170 && z > 0.75 {
                return Self.alpine[tone % Self.alpine.count]
            }
            return (z < 1.35 ? Self.meadow : Self.grass)[tone % 3]
        }

        private static let meadow: [Cap] = [
            .init(0x9BA499, .meadow), .init(0x97A095, .meadow), .init(0x9EA79B, .meadow),
        ]
        private static let grass: [Cap] = [
            .init(0x87977A, .foliage), .init(0x8B987B, .foliage), .init(0x929C7E, .foliage),
        ]
        private static let alpine: [Cap] = [
            .init(0x7D8673, .slate), .init(0x8C9381, .slate), .init(0x81906B, .foliage),
        ]
        private static let granite: [Cap] = [
            .init(0x9DA7AB, .stone), .init(0xA5AFAB, .stone), .init(0x949DA5, .slate),
        ]
        private static let snow: [Cap] = [
            .init(0xD8E5E6, .matte), .init(0xEDF1E9, .matte), .init(0xDEE6E7, .matte),
        ]
        private static let sediment: [Cap] = [
            .init(0x7C7357, .matte), .init(0x778557, .foliage), .init(0x737C58, .stone),
        ]
        private static let rock: [Cap] = [
            .init(0x727B80, .slate), .init(0x83898A, .stone), .init(0x84847D, .stone),
        ]

        private struct Cap: Equatable {
            let color: UInt32
            let material: CityVoxelMaterial
            init(_ color: UInt32, _ material: CityVoxelMaterial) { self.color = color; self.material = material }
        }

        func makeChunks() -> [Chunk] {
            var result: [Chunk] = []
            for row in stride(from: 0, to: rows, by: chunkCells) {
                for col in stride(from: 0, to: columns, by: chunkCells) {
                    if let chunk = makeChunk(col, row) { result.append(chunk) }
                }
            }
            return result
        }

        private func makeChunk(_ col: Int, _ row: Int) -> Chunk? {
            let endX = min(col + chunkCells, columns), endY = min(row + chunkCells, rows)
            let origin = CGPoint(x: bounds.minX + CGFloat(col) * pitch, y: bounds.minY + CGFloat(row) * pitch)
            // Matching rasters sample the same projected pixel grid. A
            // chunk border is a cache seam, not an inked silhouette.
            var stack = CityVoxelStack(silhouetteInk: false)
            var lowX = endX, highX = col, lowY = endY, highY = row, lowZ = Int.max, highZ = 0
            // Content-addressed, so a new build of the same scape reuses the
            // shaded stamps without cross-contaminating Colby and Demo.
            var digest: UInt64 = 14_695_981_039_346_656_037
            func emit(_ x: Int, _ y: Int, _ z: Int, _ width: Int, _ height: Int, _ color: Cap) {
                stack.box(x, y, z, width, cellTexels, height, color.color, material: color.material)
                digest = (digest ^ (UInt64(x) << 40 | UInt64(y) << 16 | UInt64(z))) &* 1_099_511_628_211
                digest = (digest ^ (UInt64(width) << 48 | UInt64(height) << 32
                    | UInt64(color.material.rawValue) << 24 | UInt64(color.color))) &* 1_099_511_628_211
            }
            for j in row..<endY {
                var i = col
                while i < endX {
                    let top = height(i, j)
                    guard top > 0 else { i += 1; continue }
                    let surface = cap(i, j, top: top)
                    var bottom = floor(i, j, top: top), end = i + 1
                    while end < endX, height(end, j) == top, cap(end, j, top: top) == surface {
                        bottom = min(bottom, floor(end, j, top: top)); end += 1
                    }
                    let x = i * cellTexels, y = j * cellTexels, width = (end - i) * cellTexels
                    let capDepth = top - (top > 192 ? 3 : 2)
                    let capBase = top <= 15 ? min(bottom, capDepth) : capDepth
                    var z = min(bottom, capBase)
                    lowX = min(lowX, i); highX = max(highX, end)
                    lowY = min(lowY, j); highY = max(highY, j + 1)
                    lowZ = min(lowZ, z); highZ = max(highZ, top)
                    while z < capBase {
                        let band = z / 6
                        let upper = min(capBase, (band + 1) * 6)
                        let strata = z < 48 ? Self.sediment : Self.rock
                        emit(x, y, z, width, upper - z, strata[band % strata.count])
                        z = upper
                    }
                    emit(x, y, capBase, width, top - capBase, surface)
                    i = end
                }
            }
            guard highZ > 0 else { return nil }
            let box = CityWorldBox(x: bounds.minX + CGFloat(lowX) * pitch, y: bounds.minY + CGFloat(lowY) * pitch,
                                   w: CGFloat(highX - lowX) * pitch, d: CGFloat(highY - lowY) * pitch,
                                   z0: CGFloat(lowZ) / texelsPerUnit, z1: CGFloat(highZ) / texelsPerUnit)
            return Chunk(key: "terrain.chunk.\(digest)", origin: origin, box: box,
                         screenBounds: box.projectedBounds.insetBy(dx: -2, dy: -2), stack: stack)
        }
    }

    /// Two bent spines join at the northwest shoulder. Their coarse octave
    /// sets the saddles and summit heights; shorter octaves erode the valleys
    /// and push individual buttresses outward without fragmenting the chain.
    private struct Ridge {
        let spine: CGFloat
        let rise: CGFloat
        let shoulderRise: CGFloat
        let shoulderRun: CGFloat
        let fade: CGFloat

        init(along: CGFloat, length: CGFloat, phase: CGFloat) {
            let bend = noise(along / 14, phase * 5, 57)
            let folds = noise(along / 8.5, phase * 5, 61)
            let mass = noise(along / 25, phase * 5, 67)
            spine = 8.6 + 2.3 * sin(along * 0.12 + phase) + 1.6 * bend
            rise = 10.5 + 2.1 * sin(along * 0.23 + phase + 1.3 * mass) + 1.7 * folds + 0.9 * mass
            shoulderRise = 2.5 + 1.1 * bend + 0.55 * folds
            shoulderRun = 13.4 + 2.3 * mass - 1.1 * bend
            fade = 1 - ease((along / length - 0.74) / 0.23)
        }

        func height(cross: CGFloat, broad: CGFloat, cut: CGFloat, scree: CGFloat) -> CGFloat {
            let inner = cross - spine
            let crest = 1 - ease(abs(inner) / (inner > 0 ? shoulderRun + 4.6 + 1.4 * broad : 9.8))
            let buttress = 1 - ease(abs(inner - 10.6 - 2.2 * cut) / shoulderRun)
            let shoulder = buttress * (shoulderRise + 1.05 * broad)
            return max(0, crest * (rise + broad * 1.9 + cut * 0.8 + scree * 0.35) + shoulder) * fade
        }
    }

    private static func highland(_ u: CGFloat, _ v: CGFloat, width: CGFloat, depth: CGFloat,
                                 north: Ridge, west: Ridge) -> CGFloat {
        let broad = noise(u / 12, v / 12, 7)
        let cut = noise(u / 5.2, v / 5.2, 13)
        let inRim = (north.fade > 0 && v < 39) || (west.fade > 0 && u < 39)
        let scree = inRim ? noise(u / 2.1, v / 2.1, 19) : 0
        let north = north.height(cross: v, broad: broad, cut: cut, scree: scree)
        let west = west.height(cross: u, broad: broad, cut: cut, scree: scree)
        let rim = max(north, west) + 0.12 * min(north, west)
        let meadow = max(0, 0.25 + 0.49 * broad + 0.18 * cut)
        let plateLip = ease(min(u, v, width - u, depth - v) / 4.7)
        return max(meadow, rim) * plateLip
    }

    private static func ease(_ t: CGFloat) -> CGFloat {
        let t = max(0, min(1, t))
        return t * t * (3 - 2 * t)
    }

    private static func noise(_ u: CGFloat, _ v: CGFloat, _ seed: Int) -> CGFloat {
        let x = Int(floor(u)), y = Int(floor(v))
        let s = ease(u - CGFloat(x)), t = ease(v - CGFloat(y))
        func at(_ i: Int, _ j: Int) -> CGFloat { CGFloat(hash(i, j, seed)) / 32_767.5 - 1 }
        let a = at(x, y), b = at(x, y + 1)
        let top = a + (at(x + 1, y) - a) * s
        let bottom = b + (at(x + 1, y + 1) - b) * s
        return top + (bottom - top) * t
    }

    private static func hash(_ a: Int, _ b: Int, _ c: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663 ^ c &* 83_492_791)
        h ^= h >> 13
        h = h &* 0x5BD1E995
        h ^= h >> 15
        return Int(h & 0xFFFF)
    }
}

/// Authored outcrops still reserve open meadow for both render styles.
enum CityVoxelTerrain {
    static func hillFootprint(_ hill: CitySceneStaticPaths.Hill) -> CGRect {
        CGRect(x: hill.x - hill.radius, y: hill.y - hill.radius, width: hill.radius * 2, height: hill.radius * 2)
    }

    static func hillIsClear(_ hill: CitySceneStaticPaths.Hill, occupancy: CityOccupancy) -> Bool {
        occupancy.isClear(rect: hillFootprint(hill).insetBy(dx: -0.5, dy: -0.5), blockedBy: Set(CityOccupancy.Tag.allCases))
            && !occupancy.touchesWater(hillFootprint(hill), margin: 1.5)
    }

    static func auditHills(staticPaths: CitySceneStaticPaths) -> Int {
        let tags: Set<CityOccupancy.Tag> = [
            .road, .avenue, .intersection, .plot, .plotCore, .parkingLot, .parkingDriveway, .parkingStall,
            .bridge, .campground, .campClearing, .activity, .river,
        ]
        var violations = 0
        for hill in staticPaths.hills {
            let rect = hillFootprint(hill)
            for footprint in staticPaths.occupancy.footprints where tags.contains(footprint.tag) && footprint.rect.intersects(rect) {
                violations += 1
                print("placement-audit VIOLATION: hill@\(hill.x),\(hill.y) vs \(footprint.tag.rawValue) rect \(footprint.rect)")
            }
            for polygon in staticPaths.occupancy.polygons where tags.contains(polygon.tag) && polygon.intersects(rect: rect) {
                violations += 1
                print("placement-audit VIOLATION: hill@\(hill.x),\(hill.y) touches the \(polygon.tag.rawValue) polygon")
            }
        }
        print("placement-audit: \(staticPaths.hills.count) hills, violations=\(violations)")
        return violations
    }
}

extension CityRenderer {
    func enqueueVoxelTerrain(queue: inout CityLiveQueue, plan: CityRenderPlan) {
        guard voxelFrame != nil else { return }
        let field = staticPaths.terrain
        let foot = IsoProjection.project(field.bounds.minX, field.bounds.minY)
        for index in field.visibleChunks(intersecting: plan.visibleRect) {
            let chunk = field.chunks[index]
            let point = chunk.origin
            queue.enqueue(CitySceneEntity(
                id: chunk.key, anchor: CityWorldAnchor(x: point.x, y: point.y, z: 0),
                // Interpenetrating boxes use the rear corner as a tie break
                // so trees on the chunk are painted over their own footing.
                sortKey: chunk.box.minX + chunk.box.minY - 0.01, box: chunk.box,
                screenBounds: chunk.screenBounds, projectedVisualBounds: chunk.screenBounds
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: chunk.key, at: foot, scale: CityTerrainField.scale, nearbyLights: false) { chunk.stack }
            }
        }
    }
}
