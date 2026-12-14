import SwiftUI

private func voxelHash(_ x: Int, _ y: Int, _ seed: Int = 0) -> UInt32 {
    let bits = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663 ^ seed &* 83_492_791)
    return (bits ^ (bits >> 13)) &* 0x5BD1E995
}

private func equalRuns<Value: Equatable>(in range: Range<Int>, maximum: Int = .max,
                                         value: (Int) -> Value, emit: (Int, Int, Value) -> Void) {
    var start = range.lowerBound
    while start < range.upperBound {
        let current = value(start)
        var end = start + 1
        while end < range.upperBound, end - start < maximum, value(end) == current { end += 1 }
        emit(start, end - start, current)
        start = end
    }
}

private func masonryRuns(y: Int, depth: Int, phase: Int, pitch: Int, emit: (Int, Int, Int) -> Void) {
    var start = y
    while start < y + depth {
        let key = start + phase, run = min(pitch - key % pitch, y + depth - start)
        emit(start, run, key / pitch)
        start += run
    }
}

/// Shared height field for relief, surface receivers and foothill groves.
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

    var bounds: CGRect { grid.bounds }
    let chunks: [Chunk]
    let projectedBounds: CGRect
    let canyon: CanyonTerrain?
    private let index: CitySceneStaticPaths.ProjectedCullIndex
    private let grid: Grid
    private let river, island: CityOccupancy.Polygon?

    init(bounds: CGRect, roads: CityRoadNetwork, occupancy: CityOccupancy,
         reserves: [CGRect], hills: [CitySceneStaticPaths.Hill], island: [(CGFloat, CGFloat)], canyon: CanyonTerrain? = nil) {
        self.canyon = canyon
        var grid = Grid(bounds: bounds)
        for road in roads.segments {
            let sidewalk = road.hasSidewalks ? CityRoadNetwork.sidewalkWidth(forHalf: road.half) : 0
            if road.isHorizontal || road.isVertical {
                grid.flatten(roads.asphaltRect(for: road).insetBy(dx: -sidewalk, dy: -sidewalk),
                             skirt: road.layer == .country ? 2.1 : 1.5)
            } else { grid.flatten(from: road.a, to: road.b, reach: road.half + sidewalk, skirt: 2.1) }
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
        // No positive relief may cross the rim and cover a canyon receiver.
        if let canyon { grid.flatten(canyon.rim, skirt: 2.5) }
        let river = occupancy.polygons.first { $0.tag == .river }
        if let river { grid.flatten(river, skirt: 2.5) }
        self.river = river
        self.island = island.isEmpty ? nil : CityOccupancy.Polygon(points: island.map { CGPoint(x: $0.0, y: $0.1) }, tag: .terrain)
        grid.shape(hills: hills)
        self.grid = grid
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
        return grid.cellIndex(x, y).map { CGFloat(grid.heights[$0]) / Self.texelsPerUnit } ?? 0
    }

    func flatMask(_ x: CGFloat, _ y: CGFloat) -> CGFloat { grid.cellIndex(x, y).map { CGFloat(grid.mask[$0]) / 255 } ?? 0 }

    func visibleChunks(intersecting rect: CGRect) -> [Int] { index.indices(intersecting: rect) }

    /// Seed a few shared terraces per grove. The bole stays inside its
    /// supporting cell even where a neighboring step descends.
    func foothillPines(avoiding forest: [Tree], occupancy: CityOccupancy) -> [Tree] {
        var pines: [Tree] = []
        let (rows, columns) = (grid.rows, grid.columns)
        let site = 7
        let blocked: Set<CityOccupancy.Tag> = [
            .road, .avenue, .river, .bridge, .parkingLot, .parkingDriveway, .plot,
            .lamp, .campground, .campClearing, .woodland, .prop, .parkedCar, .activity, .fixture, .tree,
        ]
        for row in stride(from: 1, to: rows - 1, by: site) {
            for col in stride(from: 1, to: columns - 1, by: site) {
                let grove = Self.noise(CGFloat(col) / 19, CGFloat(row) / 19, 53)
                if grove < -0.34 || (grove < 0.12 && Self.hash(col, row, 43) % 3 == 0) { continue }
                var best: (i: Int, j: Int, roll: Int)?
                var bestRank = Int.min
                for j in row..<min(row + site, rows - 1) {
                    for i in col..<min(col + site, columns - 1) {
                        let k = j * columns + i
                        let h = grid.heights[k]
                        guard h >= 36, h <= 108, grid.mask[k] == 255 else { continue }
                        let west = grid.heights[k - 1], east = grid.heights[k + 1]
                        let north = grid.heights[k - columns], south = grid.heights[k + columns]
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
                let center = grid.center(i, j)
                let x = center.x + CGFloat(roll % 13 - 6) * 0.004
                let y = center.y + CGFloat(roll / 13 % 13 - 6) * 0.004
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
        guard let center = grid.cellIndex(x, y) else { return path }
        let r = Int(ceil(radius / Self.pitch))
        let (rows, columns) = (grid.rows, grid.columns)
        let i = center % columns, j = center / columns
        let h = Int16((z * Self.texelsPerUnit).rounded())
        for row in max(0, j - r)...min(rows - 1, j + r) {
            for col in max(0, i - r)...min(columns - 1, i + r) where grid.heights[row * columns + col] == h {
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
        let columns, rows: Int
        var heights: [Int16]
        var mask: [UInt8]

        init(bounds: CGRect) {
            self.bounds = bounds
            columns = Int(bounds.width / pitch)
            rows = Int(bounds.height / pitch)
            heights = .init(repeating: 0, count: columns * rows)
            mask = .init(repeating: 255, count: columns * rows)
        }

        func cellIndex(_ x: CGFloat, _ y: CGFloat) -> Int? {
            let u = (x - bounds.minX) / pitch, v = (y - bounds.minY) / pitch
            guard u >= 0, v >= 0, u < CGFloat(columns), v < CGFloat(rows) else { return nil }
            return Int(v) * columns + Int(u)
        }

        private func indexRange(_ rect: CGRect) -> (Range<Int>, Range<Int>) {
            func range(_ low: CGFloat, _ high: CGFloat, _ origin: CGFloat, _ limit: Int) -> Range<Int> {
                let start = min(limit, max(0, Int(((low - origin) / pitch).rounded(.down))))
                let end = max(start, min(limit, Int(((high - origin) / pitch).rounded(.up))))
                return start..<end
            }
            return (range(rect.minX, rect.maxX, bounds.minX, columns), range(rect.minY, rect.maxY, bounds.minY, rows))
        }

        func center(_ i: Int, _ j: Int) -> CGPoint {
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
            for j in js { for i in isRange where polygon.contains(center(i, j)) { mask[j * columns + i] = 0 } }
            for i in polygon.points.indices {
                flatten(from: polygon.points[i], to: polygon.points[(i + 1) % polygon.points.count], reach: 0, skirt: skirt)
            }
        }

        mutating func shape(hills: [CitySceneStaticPaths.Hill]) {
            let north = (0..<columns).map {
                CityTerrainField.Ridge(along: (CGFloat($0) + 0.5) * pitch, length: bounds.width, phase: 0.7)
            }
            let west = (0..<rows).map { CityTerrainField.Ridge(along: (CGFloat($0) + 0.5) * pitch, length: bounds.height, phase: 1.5) }
            for j in 0..<rows {
                let v = (CGFloat(j) + 0.5) * pitch
                for i in 0..<columns {
                    let k = j * columns + i
                    guard mask[k] > 0 else { continue }
                    let u = (CGFloat(i) + 0.5) * pitch
                    let raw = CityTerrainField.highland(u, v, width: bounds.width, depth: bounds.height, north: north[i], west: west[j])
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
            if z > 6.2 + CGFloat(tone % 4) * 0.24 { return Self.granite[tone % Self.granite.count] }
            if z > 3.3 + CGFloat(tone % 4) * 0.38 || (z > 1.0 && tone % 7 == 0)
                || (z > 0.75 && mask[j * columns + i] < 170) {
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
                for col in stride(from: 0, to: columns, by: chunkCells) { if let chunk = makeChunk(col, row) { result.append(chunk) } }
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
                    let x = (i - col) * cellTexels, y = (j - row) * cellTexels
                    let width = (end - i) * cellTexels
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
        let spine, rise, shoulderRise, shoulderRun, fade: CGFloat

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

    private static func highland(_ u: CGFloat, _ v: CGFloat, width: CGFloat, depth: CGFloat, north: Ridge, west: Ridge) -> CGFloat {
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
        func row(_ j: Int) -> CGFloat {
            let a = at(x, j)
            return a + (at(x + 1, j) - a) * s
        }
        let top = row(y), bottom = row(y + 1)
        return top + (bottom - top) * t
    }

    private static func hash(_ a: Int, _ b: Int, _ c: Int) -> Int {
        let h = voxelHash(a, b, c)
        return Int((h ^ (h >> 15)) & 0xFFFF)
    }
}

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
        for index in field.visibleChunks(intersecting: plan.visibleRect) {
            let chunk = field.chunks[index], box = chunk.box
            let foot = IsoProjection.project(chunk.origin.x, chunk.origin.y)
            let center = IsoProjection.project((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2)
            queue.enqueue(CitySceneEntity(id: "\(chunk.key).\(index)", anchor: .init(x: chunk.origin.x, y: chunk.origin.y, z: 0),
                sortKey: box.minX + box.minY - 0.01, box: box, screenBounds: chunk.screenBounds
            )) { [self] context in
                drawVoxel(context: &context, key: chunk.key, at: foot, lightCenter: center,
                          scale: CityTerrainField.scale) { chunk.stack }
            }
        }
    }

    func drawVoxelTree(context: inout GraphicsContext, tree: Tree, lollipop: Bool = false, surfaceZ: CGFloat = 0, wind: TreeWind? = nil) {
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
        let anchor = IsoProjection.project(tree.x, tree.y, surfaceZ)
        let scale = model.scale(tree)
        var crown = context
        if let wind, !reduceMotion, let field = voxelFrame {
            let shear = model.windShear(gust: wind.gust)
            // Skip distant sways below half a Retina pixel.
            let threshold = field.rasterStride == 6 ? 0.25 / (model.height(tree) * IsoProjection.fz * field.cameraScale) : 0
            if shear >= threshold {
                let time = wind.date.timeIntervalSinceReferenceDate
                let phase = Double(tree.x * 0.17 + tree.y * 0.11)
                let bend = shear * CGFloat(0.56 + 0.32 * sin(time * 1.24 + phase) + 0.12 * sin(time * 2.74 + phase))
                if bend >= threshold { crown.concatenate(.init(a: 1, b: 0, c: -bend, d: 1, tx: bend * anchor.y, ty: 0)) }
            }
        }
        drawVoxel(context: &crown, key: model.rawValue, at: anchor, surfaceZ: surfaceZ, scale: scale, build: model.build)
    }

    func drawVoxelTreeShadow(context: inout GraphicsContext, tree: Tree, lollipop: Bool, z: CGFloat,
                             layer: CityVoxelStack.ShadowLayer = .combined) {
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
        drawVoxelShadow(context: &context, key: model.rawValue, at: IsoProjection.project(tree.x, tree.y, z),
                        scale: model.scale(tree), layer: layer, build: model.build)
    }
}

/// The model key describes geometry only. Size is a stamp transform so a whole
/// grove shares the same six sets of normal maps and projected shadows.
enum CityVoxelTree: String {
    case pine = "tree.voxel.pine"
    case poplar = "tree.voxel.poplar"
    case birch = "tree.voxel.birch"
    case oak = "tree.voxel.oak"
    case cherry = "tree.voxel.cherry"
    case giant = "tree.voxel.giant"

    static func model(for tree: Tree, lollipop: Bool = false) -> Self {
        if tree.isGiant { return .giant }
        let species = tree.speciesKey(lollipop: lollipop)
        if tree.isBlooming(speciesKey: species) { return .cherry }
        switch species {
        case 0...4: return .pine
        case 5...7: return .poplar
        case 8...10: return .birch
        default: return .oak
        }
    }

    /// Visual bounds include the native isometric projection of the branches.
    private var profile: (height: Int, trunk: Int, crown: Int, side: CGFloat, top: CGFloat, bottom: CGFloat) {
        switch self {
        case .pine: (178, 7, 48, 62, 186, 12)
        case .poplar: (183, 4, 22, 28, 187, 7)
        case .birch: (170, 4, 42, 57, 179, 7)
        case .cherry: (150, 7, 60, 80, 164, 12)
        case .oak: (156, 9, 70, 96, 182, 15)
        case .giant: (CityScale.giantTreeHeightTexels, CityScale.giantTreeTrunkRadiusTexels,
                      70, 96, 182 + CGFloat(giantCrownLift), 22)
        }
    }

    func windShear(gust: Double) -> CGFloat { CGFloat(0.025 + 0.14 * gust) * (self == .giant ? 0.30 : 1) }

    func scale(_ tree: Tree) -> CGFloat {
        self == .giant ? CityScale.giantTreeScale : CGFloat(tree.standardHeightTexels) / CGFloat(profile.height)
    }

    func height(_ tree: Tree) -> CGFloat { self == .giant ? CityScale.giantTreeHeight : CityScale.world(tree.standardHeightTexels) }

    func trunkRadius(_ tree: Tree) -> CGFloat { CityScale.world(profile.trunk) * scale(tree) }

    func canopyRadius(_ tree: Tree) -> CGFloat { CityScale.world(profile.crown) * scale(tree) }

    func visualBounds(_ tree: Tree, baseZ: CGFloat = 0, includeWind: Bool = false) -> CGRect {
        let (_, _, _, side, top, bottom) = profile
        let foot = IsoProjection.project(tree.x, tree.y, baseZ)
        let pitch = scale(tree) * IsoProjection.s / CityScale.groundTexelsPerWorldUnit
        let halfWidth = (side + (includeWind ? top * windShear(gust: 1) : 0)) * pitch
        return CGRect(x: foot.x - halfWidth, y: foot.y - top * pitch, width: 2 * halfWidth, height: (top + bottom) * pitch)
    }

    private var giantCrownLift: Int { CityScale.giantTreeHeightTexels - Self.oak.profile.height }

    func build() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let radius = profile.trunk
        for i in 0..<6 {
            let a = Double(i) * .pi / 3 + 0.32
            let reach = Double(radius * 2 + i % 4)
            limb(&stack, from: (0, 0, radius + 4), to: (Int(cos(a) * reach), Int(sin(a) * reach), 1), radius: radius / 2 + 1)
        }
        let stem = self == .pine ? 148 : self == .poplar ? 149 : 123
        limb(&stack, from: (0, 0, 0), to: (2, -2, stem), radius: radius)
        if self == .pine {
            pine(&stack)
        } else { crown(&stack) }
        return stack
    }

    private typealias Point = (x: Int, y: Int, z: Int)

    private func limb(_ stack: inout CityVoxelStack, from p: Point, to q: Point, radius: Int) {
        let dx = q.x - p.x, dy = q.y - p.y, dz = q.z - p.z
        let lateralSteps = (max(abs(dx), abs(dy)) + 1) / 2
        let steps = max(1, lateralSteps, (abs(dz) + 2) / 3)
        let bark: UInt32 = self == .birch ? 0xE5D9BF : self == .cherry ? 0x64404A : 0x79513D
        let ridge: UInt32 = self == .birch ? 0xFFF0D2 : self == .cherry ? 0x935C54 : 0xAB7950
        let seam: UInt32 = self == .birch ? 0x54484A : 0x503A39
        for i in 0...steps {
            let r = max(1, radius - (radius - 1) * i / steps)
            let x = p.x + dx * i / steps + (r > 2 ? (i / 4) % 2 : 0)
            let y = p.y + dy * i / steps
            let z = p.z + dz * i / steps
            let cut = r / 3
            let h = min(8, 3 + r)
            let base = max(0, z - (dz < 0 ? 1 : 0))
            stack.box(x - r, y - r + cut, base, 2 * r, 2 * (r - cut), h, bark, material: .wood)
            stack.box(x - r + cut, y - r, base, 2 * (r - cut), 2 * r, h, bark, material: .wood)
            if r > 2 {
                stack.box(x - 1, y + r - 1, base, 2, 1, h, ridge, material: .wood)
                let knot = self == .birch && i % 3 == 0
                stack.box(x + r - 1, y - r / 2, base, 1, knot ? r : 1, knot ? 2 : h, seam, material: .wood)
            }
        }
    }

    /// Four whorls. Each spray droops outwards, with a dark skirt and a
    /// raised spine that catches light independently of its neighbours.
    private func pine(_ stack: inout CityVoxelStack) {
        let needles: [UInt32] = [0x294849, 0x365A4D, 0x476B50, 0x597E52, 0x759451, 0x96A95A]
        for (tier, reach) in [44, 37, 29, 20].enumerated() {
            let count = 11 - tier
            let base = 71 + tier * 22
            for i in 0..<count {
                let a = Double(i) * 2 * .pi / Double(count) + Double(tier) * 0.83
                let u = cos(a), v = sin(a)
                let length = reach - (i * 7 + tier) % 6
                for offset in stride(from: 0, through: length, by: 4) {
                    let t = Double(offset) / Double(length)
                    let r = 3 + Int((1 - t) * 5 + sin(t * .pi) * 4)
                    let x = Int(u * Double(offset)), y = Int(v * Double(offset))
                    let z = base + Int((1 - t) * 31) - (i * 3 % 5)
                    let tone = 2 + (i + tier) % 2 + (tier > 1 ? 1 : 0)
                    let normal = SIMD3<Float>(Float(u), Float(v), 1.1)
                    stack.box(x - r, y - r, z - 6, 2 * r, 2 * r, 9, needles[tier / 2], material: .foliage, ao: 24)
                    stack.box(x - r, y - r, z, 2 * r, 2 * r, 8, needles[tone], material: .foliage, normal: normal)
                    stack.box(x - r / 2, y - r / 2, z + 7, r, r, 3, needles[tone + 1], material: .foliage, normal: normal)
                }
            }
        }
    }

    private var leaves: [UInt32] {
        switch self {
        case .cherry: [0x79455F, 0xA85E78, 0xCB7888, 0xE5949A, 0xF6B2AD, 0xFFD6BC, 0xFFF0D2]
        case .birch: [0x36574A, 0x476B50, 0x5C8053, 0x749451, 0x8FAB62, 0xA7B96D, 0xC2CC80]
        case .poplar: [0x324D45, 0x426748, 0x537B4C, 0x72944C, 0x8AA451, 0xA3B65B, 0xB9C972]
        default: [0x304C45, 0x3C6049, 0x4C714C, 0x5E844C, 0x78974F, 0x93AB58, 0xB6C36D]
        }
    }

    private func crown(_ stack: inout CityVoxelStack) {
        let whorls: [(Int, Int, Int, Int, Int)]
        switch self {
        case .birch: whorls = [(5, 77, 24, 16, 22), (4, 110, 19, 17, 23), (1, 144, 0, 21, 25)]
        case .poplar: whorls = [(5, 68, 10, 10, 32), (4, 105, 9, 10, 35), (1, 144, 0, 13, 38)]
        case .cherry: whorls = [(7, 88, 35, 21, 21), (4, 113, 21, 24, 20), (1, 131, 0, 26, 20)]
        default: whorls = [(8, 88, 43, 23, 21), (5, 113, 28, 27, 24), (1, 132, 0, 31, 24)]
        }
        let palette = leaves
        let crownLift = self == .giant ? giantCrownLift : 0
        for (tier, whorl) in whorls.enumerated() {
            let (count, base, reach, radius, height) = whorl
            let z = base + crownLift
            for i in 0..<count {
                let a = Double(i) * 2 * .pi / Double(count) + Double(tier) * 0.55
                let x = Int(cos(a) * Double(reach)), y = Int(sin(a) * Double(reach))
                let lift = tier == 0 ? max(0, (x + y) / 3) : 0
                let center = (x, y, z + lift + (i * 7) % 11 - 4)
                if reach > 0 {
                    let fork = (x / 2, y / 2, z - 23)
                    let r = self == .giant ? 7 : self == .oak ? 5 : 3
                    limb(&stack, from: (1, -1, z - 41), to: fork, radius: r)
                    limb(&stack, from: fork, to: center, radius: r - 1)
                }
                lobe(&stack, center: center, radius: radius, height: height, palette: palette, seed: tier * 23 + i)
            }
        }
    }

    /// Sample an ellipsoid by vertical columns. Split each at the equator
    /// so the cool underside is visible even under flat noon illumination.
    private func lobe(_ stack: inout CityVoxelStack, center: Point, radius: Int, height: Int, palette: [UInt32], seed: Int) {
        let step = radius < 18 ? 3 : 4
        for dy in stride(from: -radius, through: radius, by: step) {
            for dx in stride(from: -radius, through: radius, by: step) {
                let hash = (dx + 67) * 151 + (dy + 71) * 349 + seed * 281
                let noise = (hash * hash / 73) % 101
                let u = Float(dx) / Float(radius), v = Float(dy) / Float(radius)
                let depth = 1 - u * u - v * v + Float(noise - 50) * 0.002
                guard depth > 0 else { continue }
                let t = depth.squareRoot()
                let h = max(2, Int(t * Float(height)))
                let x = center.x + dx - step / 2, y = center.y + dy - step / 2
                let z = center.z + noise % 5 - 2
                let tone = min(5, 2 + Int(t * 2.5) + (noise > 65 ? 1 : 0))
                let normal = SIMD3<Float>(u, v, t * Float(radius) / Float(height))
                stack.box(x, y, z - h, step, step, h, palette[noise % 2], material: .foliage, normal: SIMD3<Float>(u, v, -0.35), ao: 20)
                stack.box(x, y, z, step, step, h, palette[tone], material: .foliage, normal: normal)
                if noise > 77 || (self == .cherry && t > 0.76 && noise > 48) {
                    let tip = self == .cherry ? 6 : min(6, tone + 1)
                    stack.box(x - 1, y, z + h - 1, step + 1, 2, 3, palette[tip], material: .foliage, normal: normal)
                    stack.box(x + 1, y - 1, z + h, 2, step + 1, 2, palette[tip], material: .foliage, normal: normal)
                }
            }
        }
    }
}

/// Stone bridge built at 18 texels per world unit. The shared stamp pivot
/// and cast receiver are both the river surface; negative Z is submerged.
extension CityVoxelProps {
    struct BridgeLayout: Sendable {
        let halfLength, halfWidth, parapet, ground, foundation, pierCentre, pierHalf, cutwater: Int
        private let columns: [Column]

        private struct Column: Equatable, Sendable {
            let deck: Int
            let soffit: Int?
            let bed: Int
        }

        static let current = BridgeLayout()

        private init() {
            let t = CityBridge.modelTexelsPerWorldUnit
            let deck = CityBridge.deck
            let bridge = CityBridge.shared
            func localY(_ y: CGFloat) -> Int { Int(((y - deck.midY) * t).rounded()) }
            func localZ(_ z: CGFloat) -> Int { Int(((z - CityWaterline.surfaceZ) * t).rounded()) }
            let hl = Int((deck.height * t / 2).rounded())
            let bedrock = localZ(CityBridge.foundationZ)
            let street = localZ(0)
            let north = localY(CityBridge.wetSpan.lowerBound), south = localY(CityBridge.wetSpan.upperBound)
            halfLength = hl
            halfWidth = Int((deck.width * t / 2).rounded())
            parapet = Int((CityBridge.parapetDepth * t).rounded())
            ground = street
            foundation = bedrock
            pierCentre = localY(CityBridge.crownY)
            pierHalf = Int(((CityBridge.arches.pier.upperBound - CityBridge.crownY) * t).rounded())
            cutwater = Int((CityBridge.cutwaterReach * t).rounded())
            let spandrel = Int((CityBridge.spandrelDepth * t).rounded(.up))
            columns = (-hl..<hl).map { y in
                let worldY = deck.midY + (CGFloat(y) + 0.5) / t
                let top = localZ(bridge.surfaceZ(alongY: worldY))
                let soffit = bridge.soffitZ(alongY: worldY).map { min(top - spandrel, localZ($0)) }
                return Column(deck: top, soffit: soffit, bed: (north..<south).contains(y) ? bedrock : street)
            }
        }

        func deck(atColumn y: Int) -> Int { columns[y + halfLength].deck }
        func soffit(atColumn y: Int) -> Int? { columns[y + halfLength].soffit }
        func bed(atColumn y: Int) -> Int { columns[y + halfLength].bed }

        fileprivate func deckRuns(from start: Int, to end: Int, _ body: (Int, Int, Int) -> Void) {
            equalRuns(in: start..<end, value: deck(atColumn:), emit: body)
        }

        fileprivate func vaultRuns(_ body: (Int, Int, Int, Int, Bool) -> Void) {
            equalRuns(in: -halfLength..<halfLength, value: { columns[$0 + halfLength] }) { y, depth, column in
                body(y, depth, column.deck, column.soffit ?? column.bed, column.soffit != nil)
            }
        }
    }

    private static let cobbles: [UInt32] = [0x92908A, 0xA19A92, 0x827E7A, 0xA9A095, 0x8C8580]
    private static let ashlar: [UInt32] = [0xB2A691, 0xA79A86, 0xBDB19C, 0x9E927F]
    private static let wetAshlar: UInt32 = 0x748076
    private static let coping: UInt32 = 0xD2C6AF
    private static let portalStone: [UInt32] = [0xE2D3BA, 0xBFA98B, 0xD9C6A9, 0xCCB89B]

    private static func hash(_ a: Int, _ b: Int) -> Int { Int(voxelHash(a, b) >> 7) }

    static func bridgeSpan(aboveWaterOnly: Bool = false) -> CityVoxelStack {
        let b = BridgeLayout.current
        let hl = b.halfLength, hw = b.halfWidth, face = hw + b.parapet
        let t = CityBridge.modelTexelsPerWorldUnit
        let relief = Int((CityBridge.portalRelief * t).rounded())
        let band = Int((CityBridge.portalBand * t).rounded())
        var stack = CityVoxelStack()

        // One cavity through the full width for each barrel, not a painted
        // arch over a solid deck. The pier and both springings reach bedrock.
        b.vaultRuns { y, depth, top, bed, vaulted in
            let underside = aboveWaterOnly ? max(0, bed) : bed
            stack.box(-face, y, underside, 2 * face, depth, top - underside, 0x776F63, material: .stone)
            for side in [-1, 1] {
                let x = side == -1 ? -face : face - 3
                for course in stride(from: b.foundation, to: top, by: 3) {
                    let low = max(course, underside), high = min(course + 3, top)
                    guard high > low else { continue }
                    let offset = ((course - b.foundation) / 3 & 1) * 4
                    masonryRuns(y: y, depth: depth, phase: hl + offset, pitch: 8) { start, width, key in
                        let stone = high <= 2 ? wetAshlar : ashlar[hash(course, key) % ashlar.count]
                        stack.box(x, start, low, 3, width, high - low, stone, material: .stone)
                    }
                }
                if vaulted {
                    let front = side == -1 ? x - relief : x
                    let height = min(band, top - underside - 1)
                    masonryRuns(y: y, depth: depth, phase: hl, pitch: 6) { start, run, key in
                        let stone = portalStone[hash(key, 19) % portalStone.count]
                        stack.box(front, start, underside, 3 + relief, run, height, stone, material: .stone)
                    }
                }
                stack.box(x, y, top - 2, 3, depth, 2, coping, material: .stone)
            }
        }

        for (row, y) in stride(from: -hl, to: hl, by: 3).enumerated() {
            let threshold = y < -hl + 6 || y >= hl - 6
            let pitch = threshold ? 9 : 6
            b.deckRuns(from: y, to: min(hl, y + (threshold ? 3 : 2))) { startY, depth, top in
                var x = -hw - (row & 1) * (pitch / 2)
                var stone = 0
                while x < hw {
                    let start = max(-hw, x), end = min(hw, x + pitch - 1)
                    let tone = threshold ? ashlar[stone % ashlar.count] : cobbles[hash(row, stone) % cobbles.count]
                    stack.box(start, startY, top - 1, end - start, depth, 1, tone, material: .stone)
                    x += pitch
                    stone += 1
                }
            }
        }
        let walk = Int((CityBridge.walkwayWidth * t).rounded())
        for y in stride(from: -hl, to: hl, by: 8) {
            b.deckRuns(from: y, to: min(y + 8, hl)) { start, depth, top in
                let stone: UInt32 = ((y + hl) / 8).isMultiple(of: 2) ? 0xBBAE9D : 0xADA397
                for x in [-hw, hw - walk] { stack.box(x, start, top - 1, walk, depth, 1, stone, material: .stone) }
                for x in [-hw + walk, hw - walk - 2] { stack.box(x, start, top - 1, 2, depth, 1, coping, material: .stone) }
            }
        }

        let shoulder = min(b.deck(atColumn: b.pierCentre) - 4, Int((CityBridge.cutwaterRise * t).rounded()))
        let footing = aboveWaterOnly ? 0 : b.foundation
        for k in 0..<b.cutwater {
            let half = max(1, b.pierHalf * (b.cutwater - k) / b.cutwater)
            let top = shoulder - k * (shoulder - 3) / b.cutwater
            for side in [-1, 1] {
                let x = side == 1 ? face + k : -face - k - 1
                let y = b.pierCentre - half - side * k / 4
                let stone: UInt32 = side == 1 ? 0xC0AA8D : 0xAA947D
                stack.box(x, y, footing, 1, 2 * half, top - footing, stone, material: .stone)
                stack.box(x, y, max(-1, footing), 1, 2 * half, aboveWaterOnly ? 3 : 4, wetAshlar, material: .stone)
                stack.box(x, y, top - 2, 1, 2 * half, 2, coping, material: .stone)
            }
        }
        return stack
    }

    /// Side-local X, but the same world-Y profile and vertical pivot as the span.
    static func bridgeParapet() -> CityVoxelStack {
        let b = BridgeLayout.current
        let hl = b.halfLength, p = b.parapet, x = -p / 2
        var stack = CityVoxelStack()
        b.deckRuns(from: -hl, to: hl) { y, depth, z in
            for course in 0..<2 {
                masonryRuns(y: y, depth: depth, phase: hl + course * 4, pitch: 8) { start, run, key in
                    stack.box(x, start, z + course * 2, p, run, 2, ashlar[hash(course, key) % ashlar.count], material: .stone)
                }
            }
            stack.box(x - 1, y, z + 4, p + 2, depth, 1, coping, material: .stone)
            stack.box(-1, y, z + 7, 2, depth, 1, woodEdge, material: .wood)
        }
        for post in stride(from: -hl + 9, to: hl - 9, by: 12) where abs(post - b.pierCentre) > 8 {
            stack.box(-1, post, b.deck(atColumn: post) + 5, 2, 2, 2, endGrain, material: .wood)
        }
        let top = parapetTopTexels
        for centre in [-hl + 6, b.pierCentre, hl - 6] {
            let z = b.deck(atColumn: centre)
            b.deckRuns(from: centre - 5, to: centre + 5) { y, depth, deckZ in
                stack.box(x - 1, y, deckZ, p + 2, depth, z + top - 1 - deckZ, 0xBDB19C, material: .stone)
            }
            stack.box(x - 2, centre - 6, z + top - 1, p + 4, 12, 1, 0xD8CCB5, material: .stone)
        }
        return stack
    }

    static func bridgeWaterCaster() -> CityVoxelStack {
        let deck = CityBridge.deck
        let water = CityWaterline.surfaceZ
        let t = Float(CityBridge.modelTexelsPerWorldUnit)
        let parapet = bridgeParapet()
        var stack = bridgeSpan()
        for socket in CityBridge.lampSockets { stack.add(parapet, at: SIMD3((socket.x - Float(deck.midX)) * t, 0, 0), reversed: false) }
        stack.magnify(by: Float(CityBridge.modelScale))
        let lantern = lantern(emission: 0)
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        for socket in CityBridge.lampSockets {
            stack.add(lantern, at: SIMD3(socket.x - Float(deck.midX), socket.y - Float(deck.midY),
                                        Float(CityBridge.lampBaseZ - water)) * density, reversed: false)
        }
        return stack
    }

    static let parapetTopTexels = 10
}

/// Deterministic shoreline scatter for the recessed river: boulders and reed
/// tufts at the foot of the banks, plus the river island's boulder, reeds and
/// picnic lantern. Positions depend only on the authored river, so every
/// scenario shares them.
enum CityShoreline {
    struct Feature: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case boulder, reeds, lantern }
        let kind: Kind
        let x, y, z: CGFloat
        let variant: Int

        var radius: CGFloat {
            switch kind {
            case .boulder: 0.38
            case .reeds: 0.3
            case .lantern: 0.5
            }
        }

        var height: CGFloat {
            switch kind {
            case .boulder: 0.5
            case .reeds: 0.95
            case .lantern: 0.9
            }
        }

        var box: CityWorldBox { .around(x: x, y: y, radius: radius, z0: z, z1: z + height) }
    }

    /// Lateral run of the camera-side sand bevel, from the bank lip at z = 0
    /// down to the water surface.
    static let bevelRun: CGFloat = 2

    /// Nothing is scattered inside this distance of the dock or its mooring.
    static let ferryDockClearance: CGFloat = 6

    /// Flow range where the ferry swings across to the camera-side bank.
    static let ferryApproach: ClosedRange<CGFloat> = 0.15...0.41

    static func isClear(x: CGFloat, y: CGFloat, radius: CGFloat) -> Bool {
        if CityBridge.natureClearance.insetBy(dx: -radius - 0.6, dy: -radius - 0.6).contains(CGPoint(x: x, y: y)) { return false }
        let dock = CityVehicleSystem.ferryDock
        for point in [dock.anchor, dock.mooring] where hypot(point.x - x, point.y - y) < ferryDockClearance + radius { return false }
        return true
    }

    static let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2

    static let islandLantern: Feature = {
        let p = CityScape.riverPoint(islandMid + 0.004, lateral: CityScape.riverIslandLateral + 0.5)
        return Feature(kind: .lantern, x: p.x, y: p.y, z: 0, variant: 0)
    }()

    static let features: [Feature] = {
        var result: [Feature] = []
        for station in CityRiverLife.stations where station.s > 0.03 && station.s < 0.97 {
            let hash = station.hash >> 20
            let west = -CityScape.riverHalfWidth(station.s)
            let east = CityScape.riverHalfWidth(station.s) + CityScape.riverLagoonBulge(station.s)
            let variant = Int((hash >> 4) % 3)
            let candidate: (Feature.Kind, CGFloat, CGFloat)?
            switch hash % 7 {
            case 0: candidate = (.boulder, west + 0.45, CityWaterline.surfaceZ)
            case 1: candidate = (.reeds, west + 0.55, CityWaterline.surfaceZ)
            case 2: candidate = ferryApproach.contains(station.s) ? nil : (.reeds, east - bevelRun - 0.3, CityWaterline.surfaceZ)
            case 3: candidate = ferryApproach.contains(station.s) ? nil : (.boulder, east - bevelRun / 2, CityWaterline.surfaceZ / 2)
            default: candidate = nil
            }
            guard let (kind, lateral, z) = candidate else { continue }
            let p = CityScape.riverPoint(station.s, lateral: lateral)
            let feature = Feature(kind: kind, x: p.x, y: p.y, z: z, variant: variant)
            guard isClear(x: p.x, y: p.y, radius: feature.radius) else { continue }
            result.append(feature)
        }
        let range = CityScape.riverIslandRange
        let lateral = CityScape.riverIslandLateral
        let tip = (islandSandStep + 0.5) / riverYPerS
        for (index, s) in [range.lowerBound - tip, range.upperBound + tip].enumerated() {
            let p = CityScape.riverPoint(s, lateral: lateral)
            result.append(Feature(kind: .reeds, x: p.x, y: p.y, z: CityWaterline.surfaceZ, variant: index))
        }
        let boulderS = islandMid - 0.02
        let boulder = CityScape.riverPoint(boulderS, lateral: lateral + CityScape.riverIslandHalfLens(boulderS) + 0.35)
        result.append(Feature(kind: .boulder, x: boulder.x, y: boulder.y, z: islandSandTopZ, variant: 2))
        result.append(islandLantern)
        return result
    }()

    // MARK: Island banks

    static let islandSandStep: CGFloat = 0.9
    /// `CityScape.riverCenter` advances 112 world units of y per unit of s.
    private static let riverYPerS: CGFloat = 112
    static let islandSoilStep: CGFloat = 0.45
    static let islandSandTopZ: CGFloat = -0.40
    static let islandSoilTopZ: CGFloat = -0.14

    static func islandLens(expand: CGFloat, z: CGFloat) -> Path {
        let range = CityScape.riverIslandRange
        let mid = (range.lowerBound + range.upperBound) / 2
        let span = (range.upperBound - range.lowerBound) / 2 + expand / riverYPerS
        let half = 2.5 + expand
        let samples = 32
        var west: [CGPoint] = [], east: [CGPoint] = []
        for index in 0...samples {
            let t = CGFloat(index) / CGFloat(samples)
            let s = mid - span + 2 * span * t
            let width = half * sin(.pi * t)
            let a = CityScape.riverPoint(s, lateral: CityScape.riverIslandLateral - width)
            let b = CityScape.riverPoint(s, lateral: CityScape.riverIslandLateral + width)
            west.append(IsoProjection.project(a.x, a.y, z))
            east.append(IsoProjection.project(b.x, b.y, z))
        }
        var path = Path()
        path.addLines(west + east.reversed())
        path.closeSubpath()
        return path
    }

    // MARK: Models (36 texels per world unit)

    private static func hash(_ a: Int, _ b: Int, _ c: Int) -> Int { Int(voxelHash(a, b, c) >> 9) }

    private static let granite: [UInt32] = [0x7D8088, 0x8A8C92, 0x6F727B, 0x959690]
    private static let moss: [UInt32] = [0x6E8A4E, 0x7E9A57, 0x5F7B47]

    static func boulder(variant: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let radii = [(11, 9, 16), (9, 8, 13), (12, 8, 12)][variant % 3]
        let rx = radii.0, ry = radii.1, height = radii.2
        let layers = 6
        for layer in 0..<layers {
            let t = (CGFloat(layer) + 0.5) / CGFloat(layers)
            let taper = (1 - t * t).squareRoot() * 0.9 + 0.1
            let hx = max(2, Int((CGFloat(rx) * taper).rounded()))
            let hy = max(2, Int((CGFloat(ry) * taper).rounded()))
            let z0 = height * layer / layers, z1 = height * (layer + 1) / layers
            let lean = layer / 3 - 1
            for column in -hx..<hx {
                let u = (CGFloat(column) + 0.5) / CGFloat(hx)
                let reach = Int((CGFloat(hy) * (1 - u * u * 0.55)).rounded())
                guard reach > 0 else { continue }
                let n = hash(column, layer, variant)
                var color = granite[n % granite.count]
                if layer == 0 { color = 0x5A5E68 }
                if layer == layers - 1 || (layer == layers - 2 && n % 3 == 0) { color = moss[n % moss.count] }
                stack.box(column + lean, -reach, z0, 1, 2 * reach, z1 - z0, color, material: layer >= layers - 2 ? .foliage : .stone)
            }
        }
        return stack
    }

    private static let reedGreens: [UInt32] = [0x6F8F45, 0x86A052, 0x5D7A3D, 0x98A85A]

    static func reeds(variant: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-6, -5, 0, 12, 10, 2, 0x4F6236, material: .foliage)
        let count = 11 + variant * 2
        for index in 0..<count {
            let n = hash(index, variant, 7)
            let x = n % 13 - 6, y = (n >> 4) % 11 - 5
            let height = 18 + (n >> 8) % 16
            let color = reedGreens[(n >> 12) % reedGreens.count]
            let bend = (n >> 14) % 3 - 1
            let knee = height * 2 / 3
            stack.box(x, y, 1, 1, 1, knee, color, material: .foliage)
            stack.box(x + bend, y, 1 + knee, 1, 1, height - knee, color, material: .foliage)
            if (n >> 16) % 3 == 0 { stack.box(x + bend, y, 1 + height - 1, 1, 1, 4, 0x7A4E2C) }
        }
        return stack
    }

    static let lanternGlassZ = 22
    static let lanternLightColor = CityVoxelProps.lanternLightColor
    fileprivate static let lanternSocket = SIMD3<Float>(5.5, -4.5, Float(lanternGlassZ) + 2.5)

    static func picnicLantern(emission: UInt8) -> CityVoxelStack {
        var stack = CityVoxelStack()
        for cx in 0..<4 {
            for cy in 0..<3 {
                let color: UInt32 = (cx + cy) % 2 == 0 ? 0xC4564A : 0xF1E6D2
                stack.box(-14 + cx * 5, -2 + cy * 5, 0, 5, 5, 1, color)
            }
        }
        stack.box(-10, 1, 1, 6, 4, 4, 0xA77B46, material: .wood)
        stack.box(-10, 1, 5, 6, 4, 1, 0x8C6236, material: .wood)
        stack.box(-8, 2, 6, 2, 2, 2, 0x8C6236, material: .wood)
        stack.box(8, -6, 0, 3, 3, 1, 0x4A4650, material: .metal)
        stack.box(9, -5, 1, 1, 1, 31, 0x2F2C35, material: .metal)
        stack.box(5, -5, 31, 5, 1, 1, 0x2F2C35, material: .metal)
        stack.box(5, -5, 28, 1, 1, 3, 0x2F2C35, material: .metal)
        let glass = lanternGlassZ
        stack.box(3, -7, glass - 1, 5, 5, 1, 0xB98A3E, material: .metal)
        stack.box(3, -7, glass, 5, 5, 5, 0xD28E50, material: .glass, emission: emission / 2)
        stack.box(4, -3, glass + 1, 3, 1, 3, lanternLightColor, material: .glass, emission: emission)
        stack.box(7, -6, glass + 1, 1, 3, 3, lanternLightColor, material: .glass, emission: emission)
        stack.box(3, -7, glass + 5, 5, 5, 1, 0xB98A3E, material: .metal)
        stack.box(4, -6, glass + 6, 3, 3, 1, 0x8C6A30, material: .metal)
        return stack
    }

    static var islandLanternLight: SIMD3<Float> {
        let lantern = islandLantern
        return SIMD3(Float(lantern.x), Float(lantern.y), Float(lantern.z))
            + lanternSocket / Float(CityScale.groundTexelsPerWorldUnit)
    }
}

extension CityRenderer {
    func gatherShoreLights(into field: CityVoxelFrame, visible: CGRect) {
        let lantern = CityShoreline.islandLantern
        guard field.sample.night > 0.2, visible.contains(IsoProjection.project(lantern.x, lantern.y)) else { return }
        field.emit(CityShoreline.islandLanternLight, CityShoreline.lanternLightColor, 4.2, 1.35)
    }

    func enqueueShoreline(queue: inout CityLiveQueue, visibleRect: CGRect, lighting: CityLighting.Sample) {
        guard let voxelFrame else { return }
        let caster = shadowPainter(lighting)
        let emissionStep = min(8, Int((voxelFrame.localIntensity * 8).rounded()))
        let texels = Float(CityScale.groundTexelsPerWorldUnit)
        for (index, feature) in CityShoreline.features.enumerated() {
            let box = feature.box
            let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
            guard visibleRect.intersects(bounds) else { continue }
            let foot = IsoProjection.project(feature.x, feature.y, feature.z)
            let key: String
            let build: () -> CityVoxelStack
            let lights: [CityPixelLight]
            switch feature.kind {
            case .boulder: key = "shore.boulder.\(feature.variant)"
                build = { CityShoreline.boulder(variant: feature.variant) }
                lights = []
            case .reeds: key = "shore.reeds.\(feature.variant)"
                build = { CityShoreline.reeds(variant: feature.variant) }
                lights = []
            case .lantern: key = "shore.picnic.\(emissionStep)"
                build = { CityShoreline.picnicLantern(emission: UInt8(emissionStep * 30)) }
                lights = emissionStep > 0
                    ? [CityPixelLight(position: CityShoreline.lanternSocket,
                                      color: CityShoreline.lanternLightColor, radius: 2.4 * texels, intensity: Float(emissionStep) / 8)]
                    : []
            }
            if feature.kind != .reeds {
                queue.shadows.add { ctx in
                    caster.drawVoxel(context: &ctx, key: key, at: foot, surfaceZ: feature.z, build: build)
                }
            }
            queue.enqueue(CitySceneEntity(
                id: "shore-\(index)", layer: .world, anchor: CityWorldAnchor(x: feature.x, y: feature.y, z: feature.z),
                sortKey: box.centroidKey, box: box, screenBounds: bounds, projectedVisualBounds: bounds
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: key, at: foot, surfaceZ: feature.z, extraLights: lights, build: build)
            }
        }
    }
}

/// River craft authored at half scale and stamped at scale 2, bow along +X.
/// Every pivot sits on the waterline; nothing is modelled below it.
enum CityVoxelWatercraft {
    static let scale: CGFloat = 2
    static var texelsPerWorldUnit: CGFloat { CityScale.groundTexelsPerWorldUnit / scale }

    static let ferryLanternSocket = SIMD3<Float>(25.5, 0.5, 11.5)
    static let ferryLanternColor: UInt32 = 0xFFC171
    static let ferryDeckTexels = 6
    static let rowerFrameCount = 8
    private static let rowerSeatTexels = 4
    static let rowerFloorTexels = 2
    static var rowerSeatHeightTexels: Int { Int(scale) * (rowerSeatTexels - rowerFloorTexels) }
    private static let rowingHalfSpanTexels = 18

    private static let ink: UInt32 = 0x26262B
    private static let iron: UInt32 = 0x3A3A40
    private static let brass: UInt32 = 0xCBB477
    private static let hemp: UInt32 = 0xC9B48A
    private static let glass: UInt32 = 0x3E5F6E
    private static let litGlass: UInt32 = 0xFFC66E

    // MARK: Ferry poses

    static func ferryAngle(_ ferry: CityVehicle) -> Int {
        guard case let .ferry(ahead, _, _) = ferry.kind else { return 0 }
        return CityVoxelStack.angleStep(heading: atan2(ahead.y - ferry.y, ahead.x - ferry.x))
    }

    static func worldOffset(_ x: CGFloat, _ y: CGFloat, angle: Int) -> CGVector {
        let heading = CityVoxelStack.heading(angleStep: angle)
        let c = cos(heading), s = sin(heading)
        return CGVector(dx: (x * c - y * s) / texelsPerWorldUnit, dy: (x * s + y * c) / texelsPerWorldUnit)
    }

    static func ferryLanternPoint(_ ferry: CityVehicle) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let socket = ferryLanternSocket
        let offset = worldOffset(CGFloat(socket.x), CGFloat(socket.y), angle: ferryAngle(ferry))
        return (ferry.x + offset.dx, ferry.y + offset.dy,
                     CityWaterline.surfaceZ + CGFloat(socket.z) / texelsPerWorldUnit)
    }

    static let poses = CityVoxelActorModel.Library(capacity: 96)

    static func ferryFootprint(center: CGPoint, angle: Int) -> [CGPoint] {
        let hull = ferryBox(center: .zero, angle: 0)
        let axis = CityVoxelStack.directions[angle & 15]
        let c = CGFloat(axis.x), s = CGFloat(axis.y)
        return [(hull.minX, hull.minY), (hull.maxX, hull.minY), (hull.maxX, hull.maxY), (hull.minX, hull.maxY)].map { x, y in
            CGPoint(x: center.x + x * c - y * s, y: center.y + x * s + y * c)
        }
    }

    static func ferryBox(center: CGPoint, angle: Int) -> CityWorldBox {
        poses.posed("ferry", angle: angle, scale: scale) { ferry(lit: false) }.worldBox(at: center, z: CityWaterline.surfaceZ)
    }

    // MARK: Ferry

    private static func ferryBeam(_ x: Int) -> Int {
        if x < -28 { return 8 + (x + 30) }
        if x < 18 { return 10 }
        return max(2, 10 - (x - 17) * (x - 17) / 16)
    }

    static func ferry(lit: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let half = CityScale.Watercraft.ferry.lengthTexels / 4
        let deckZ = ferryDeckTexels
        let cabinRoof = deckZ + CityScale.humanHeightTexels / 2 + 1
        let wheelhouseRoof = CityScale.Watercraft.ferry.heightTexels / 2 - 1
        let cabinHeight = cabinRoof - deckZ
        let bootTop: UInt32 = 0x7E3426, hull: UInt32 = 0xE6D8BA, sheer: UInt32 = 0x3B7C83
        let strake: UInt32 = 0x8A5A36, rail: UInt32 = 0xF3EBD8
        let decks: [UInt32] = [0xC99A63, 0xBA8A56]
        let sideGate = -5..<6
        // Split equal-beam runs at the gate and plank seams.
        equalRuns(in: -half..<half, maximum: 3, value: { ferryBeam($0) * 2 + (sideGate.contains($0) ? 1 : 0) }) { x, run, profile in
            let beam = profile / 2, gate = profile & 1 == 1
            stack.box(x, -beam, 0, run, 2 * beam, 1, bootTop, material: .metal)
            stack.box(x, -beam, 1, run, 2 * beam, 3, hull, material: .wood)
            stack.box(x, -beam, 4, run, 2 * beam, 1, sheer, material: .wood)
            for side in [-beam, beam - 1] {
                stack.box(x, side, 5, run, 1, 1, gate ? decks[0] : strake, material: .wood)
                if !gate {
                    if (x + half).isMultiple(of: 2) { stack.box(x, side, deckZ, 1, 1, 5, strake, material: .wood) }
                    stack.box(x, side, deckZ + 4, run, 1, 1, rail, material: .wood)
                }
            }
            stack.box(x, 1 - beam, deckZ - 1, run, 2 * beam - 2, 1, decks[((x + half) / 3) & 1], material: .wood)
        }
        stack.box(-half, -7, deckZ + 4, 1, 14, 1, rail, material: .wood)
        for y in [-7, 6] { stack.box(-half, y, deckZ, 1, 1, 4, strake, material: .wood) }

        for y in [-9, 7] { stack.box(-26, y, deckZ, 6, 2, 3, 0x8A5C3B, material: .wood) }

        let cream: UInt32 = 0xEFE3C8
        let pane = lit ? litGlass : glass, paneGlow: UInt8 = lit ? 220 : 0
        stack.box(-15, -6, deckZ, 24, 12, cabinHeight, cream)
        for wall in [-7, 6] {
            for bay in stride(from: -16, to: 8, by: 4) {
                stack.box(bay, wall, deckZ, 1, 1, cabinHeight, cream)
                stack.box(bay + 1, wall, deckZ, 3, 1, 5, cream)
                stack.box(bay + 1, wall, deckZ + 5, 3, 1, 5, pane, material: .glass, emission: paneGlow)
                stack.box(bay + 1, wall, deckZ + 10, 3, 1, cabinHeight - 10, cream)
            }
            stack.box(8, wall, deckZ, 2, 1, cabinHeight, cream)
        }
        stack.box(-16, -6, deckZ, 1, 4, cabinHeight, cream)
        stack.box(-16, -2, deckZ, 1, 4, cabinHeight - 1, 0x6B4A33, material: .wood)
        stack.box(-16, -2, cabinRoof - 1, 1, 4, 1, cream)
        stack.box(-16, 2, deckZ, 1, 4, cabinHeight, cream)
        stack.box(9, -6, deckZ, 1, 12, 5, cream)
        stack.box(9, -6, deckZ + 5, 1, 12, 5, pane, material: .glass, emission: paneGlow)
        stack.box(9, -6, deckZ + 10, 1, 12, cabinHeight - 10, cream)
        for y in [-8, 7] { stack.box(-13, y, deckZ + 5, 2, 1, 2, 0xE8743B) }
        stack.box(-17, -8, cabinRoof, 28, 16, 1, 0xB04A3A, material: .slate)

        let wheelhouseZ = cabinRoof + 1
        let wheelhouseTeal: UInt32 = 0x2F6B70
        stack.box(-2, -4, wheelhouseZ, 11, 8, 4, wheelhouseTeal, material: .wood)
        for y in [-4, 3] {
            stack.box(-1, y, wheelhouseZ + 4, 9, 1, 4, pane, material: .glass, emission: paneGlow / 2)
            for x in [-2, 8] { stack.box(x, y, wheelhouseZ + 4, 1, 1, wheelhouseRoof - wheelhouseZ - 4, brass, material: .metal) }
        }
        stack.box(-2, -3, wheelhouseZ + 4, 1, 6, 4, pane, material: .glass, emission: paneGlow / 2)
        stack.box(8, -3, wheelhouseZ + 4, 1, 6, 4, pane, material: .glass, emission: paneGlow / 2)
        stack.box(-3, -5, wheelhouseRoof - 1, 13, 10, 1, wheelhouseTeal, material: .wood)
        stack.box(-3, -5, wheelhouseRoof, 13, 10, 1, 0x2E5B54, material: .slate)

        stack.box(-11, -2, wheelhouseZ, 4, 4, wheelhouseRoof - wheelhouseZ, 0xC0503C, material: .metal)
        stack.box(-11, -2, wheelhouseRoof, 4, 4, 1, ink, material: .metal)

        stack.box(14, -1, deckZ, 2, 2, 2, iron, material: .metal)
        stack.box(25, 0, deckZ, 1, 1, 4, brass, material: .metal)
        stack.box(24, -1, 10, 3, 3, 3, lit ? 0xFFC779 : 0xD8A35A, material: .glass, emission: lit ? 255 : 0)
        stack.box(24, -1, 13, 3, 3, 1, brass, material: .metal)

        stack.box(-29, 0, deckZ, 1, 1, 14, iron, material: .metal)
        stack.box(-29, 1, deckZ + 11, 1, 4, 3, 0x2F6FA0)
        return stack
    }

    static func boardedFerry(lit: Bool, port: CityVoxelActors?, starboard: CityVoxelActors?) -> CityVoxelStack {
        var hull = ferry(lit: lit)
        hull.magnify(by: Float(scale))
        port?.addAboard(CityWatercraftCrew.port, to: &hull)
        starboard?.addAboard(CityWatercraftCrew.starboard, to: &hull)
        return hull
    }

    static func duck(drake: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let brown: UInt32 = drake ? 0x736F67 : 0x8B694C
        let wing: UInt32 = drake ? 0xA6A299 : 0xBF9868
        let head: UInt32 = drake ? 0x286857 : 0xA78159
        stack.box(-4, -2, 0, 7, 4, 2, brown)
        stack.box(-5, -1, 1, 2, 2, 1, wing)
        stack.box(-3, -2, 2, 4, 4, 1, wing)
        for y in [-2, 1] { stack.box(-3, y, 1, 2, 1, 1, drake ? 0x516B95 : 0x765238) }
        stack.box(1, -1, 2, 2, 2, 1, drake ? 0xE9DDC4 : brown)
        stack.box(2, -1, 3, 2, 2, 2, head)
        stack.box(3, -1, 4, 1, 1, 1, ink)
        stack.box(4, -1, 3, 1, 2, 1, 0xE0AB53)
        return stack
    }

    // MARK: Rowboat

    private static func rowboatBeam(_ x: Int) -> Int {
        if x >= 6 { return max(1, 7 - (x - 5) * (x - 5) * 6 / 81) }
        if x < -8 { return 7 - (-8 - x + 1) / 3 }
        return 7
    }

    static func rowboatHull() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let half = CityScale.Watercraft.rowboat.lengthTexels / 4
        let keel: UInt32 = 0x4A3E36, paint: UInt32 = 0xE9E1CC, stripe: UInt32 = 0xC75B45
        let gunwale: UInt32 = 0x9C6A40, floor: UInt32 = 0x7D5235
        equalRuns(in: -half..<half, value: rowboatBeam) { x, run, beam in
            stack.box(x, -beam, 0, run, 2 * beam, 1, keel, material: .wood)
            for side in [-beam, beam - 1] {
                stack.box(x, side, 1, run, 1, 2, paint, material: .wood)
                stack.box(x, side, 3, run, 1, 1, stripe, material: .wood)
                stack.box(x, side, 4, run, 1, 1, gunwale, material: .wood)
            }
            stack.box(x, 1 - beam, 1, run, 2 * beam - 2, rowerFloorTexels - 1, floor, material: .wood)
        }
        let transom = rowboatBeam(-half)
        stack.box(-half, 1 - transom, 2, 1, 2 * transom - 2, 2, paint, material: .wood)
        stack.box(-half, 1 - transom, 4, 1, 2 * transom - 2, 1, gunwale, material: .wood)
        for (tx, length) in [(-9, 2), (-1, 2), (8, 2)] {
            let beam = rowboatBeam(tx)
            stack.box(tx, 1 - beam, rowerSeatTexels - 1, length, 2 * beam - 2, 1, CityVoxelProps.wood, material: .wood)
        }
        for side in [-7, 6] { stack.box(1, side, 5, 1, 1, 2, brass, material: .metal) }
        return stack
    }

    static func rowerStroke(frame: Int) -> (sweep: CGFloat, bladeZ: Int) {
        let f = ((frame % rowerFrameCount) + rowerFrameCount) % rowerFrameCount
        let sweep = cos(CGFloat.pi * CGFloat(f) / 4)
        let bladeZ = f == 0 || f == 4 ? 1 : f < 4 ? 0 : 3
        return (sweep, bladeZ)
    }

    static func rowerGripX(frame: Int) -> Int { -2 * oarHandleX(sweep: rowerStroke(frame: frame).sweep) }

    private static func oarHandleX(sweep: CGFloat) -> Int { Int((-2 * sweep).rounded()) }

    /// One native stamp resolves the shared actor, gunwales and oars
    /// without overpainting either the open hull or the rower's legs.
    static func rowboat(frame: Int?, rower: CityVoxelActors? = nil) -> CityVoxelStack {
        var hull = rowboatHull()
        if let frame {
            addOars(to: &hull, frame: frame)
        } else {
            for y in [-5, 4] {
                hull.box(-10, y, rowerSeatTexels, 16, 1, 1, CityVoxelProps.woodEdge, material: .wood)
                hull.box(5, y - 1, rowerSeatTexels, 4, 2, 1, CityVoxelProps.wood, material: .wood)
            }
        }
        hull.magnify(by: Float(scale))
        rower?.addAboard(CityWatercraftCrew.rowing, to: &hull)
        return hull
    }

    private static func addOars(to stack: inout CityVoxelStack, frame: Int) {
        let stroke = rowerStroke(frame: frame)
        let handleX = oarHandleX(sweep: stroke.sweep)
        let bladeX = Int((5 * stroke.sweep).rounded())
        let gripZ = rowerSeatTexels + 3
        let oar: UInt32 = CityVoxelProps.woodEdge
        for sign in [-1, 1] {
            // Each shaft pivots at its oarlock, not at the gunwale's edge.
            for step in 0...11 {
                let t = step < 5 ? CGFloat(step) / 4 : CGFloat(step - 4) / 7
                let (fromX, fromZ, toX, toZ) = step < 5
                    ? (handleX, gripZ, 1, 6) : (1, 6, bladeX, stroke.bladeZ + 1)
                let x = fromX + Int((CGFloat(toX - fromX) * t).rounded())
                let z = fromZ + Int((CGFloat(toZ - fromZ) * t).rounded())
                let y = sign > 0 ? 2 + step : -3 - step
                stack.box(x, y, z, 1, 1, 1, oar, material: .wood)
            }
            let bladeY = sign > 0 ? rowingHalfSpanTexels - 4 : -rowingHalfSpanTexels
            stack.box(bladeX - 1, bladeY, stroke.bladeZ, 3, 4, 1, CityVoxelProps.wood, material: .wood)
        }
    }

    // MARK: Mooring lines

    static func moorings(deckEdge: (Int) -> Int, hullSide: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let plank: UInt32 = 0xA86F45
        let edge = deckEdge(Int(CityVoxelWaterfront.gangwayX))
        for y in edge..<hullSide {
            let z = -7 + (y - edge) * 3 / max(1, hullSide - edge)
            stack.box(0, y, z, 9, 1, 1, plank, material: .wood)
            for rail in [0, 8] where y > edge { stack.box(rail, y, z + 2, 1, 1, 1, hemp, material: .wood) }
        }
        for x in [-13, 14] {
            let start = deckEdge(x) - 3
            for y in start..<hullSide {
                let t = CGFloat(y - start) / CGFloat(max(1, hullSide - start))
                let sag = Int((4 * t * (1 - t) * 2).rounded())
                stack.box(x, y, -5 + Int((CGFloat(2) * t).rounded()) - sag, 1, 1, 1, hemp, material: .wood)
            }
        }
        return stack
    }
}

extension CityRenderer {
    func enqueueVoxelFerry(queue: inout CityLiveQueue, ferry: CityVehicle, crew: CityWatercraftCrew,
                           bounds: CGRect, load: CGFloat, horn: Date?, celebration: Double, celebrationElapsed: TimeInterval?,
                           date: Date, sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        guard let voxelFrame else { return }
        let port = crew.portPassenger.map { CityVoxelActors(agent: $0, field: voxelFrame, reduceMotion: reduceMotion) }
        let starboard = crew.starboardPassenger.map { CityVoxelActors(agent: $0, field: voxelFrame, reduceMotion: reduceMotion) }
        let angle = CityVoxelWatercraft.ferryAngle(ferry)
        let pos = ferry.worldPosition
        let lit = sample.night > 0.25
        let key = "vehicle.ferry.voxel.\(lit ? 1 : 0).\(port?.key ?? "-").\(starboard?.key ?? "-")"
        let vessel = CityVoxelWatercraft.poses.posed(key, angle: angle) {
            CityVoxelWatercraft.boardedFerry(lit: lit, port: port, starboard: starboard)
        }
        let box = vessel.worldBox(at: pos, z: CityWaterline.surfaceZ)
        let position = CityWorldAnchor(x: pos.x, y: pos.y, z: CityWaterline.surfaceZ)
        let occluder = pos.x < CityBridge.faceX + CityScale.Watercraft.ferry.length / 2 ? CityBridgeArtwork.hull : nil
        let hidden = occluder?.contains(IsoProjection.project(pos.x, pos.y, position.z)) == true
        let entity = CitySceneEntity(id: ferry.id, anchor: position, sortKey: IsoProjection.sortKey(x: pos.x, y: pos.y),
                                     box: box, screenBounds: bounds, hitTarget: hidden ? nil : .ferry)
        let lantern = CityVoxelWatercraft.ferryLanternPoint(ferry)
        let point = IsoProjection.project(lantern.x, lantern.y, lantern.z)
        let effects: CityLiveDraw = { [self] context in
            drawFerryFX(context: &context, lantern: point, horn: horn, celebration: celebration,
                        celebrationElapsed: celebrationElapsed, date: date, sample: sample)
        }
        enqueueWatercraft(queue: &queue, entity: entity, lighting: lighting, key: key, angle: angle,
                          occluder: occluder, lightCenter: IsoProjection.project(pos.x, pos.y), wake: { [self] context in
                              drawVoxelFerryWater(context: &context, ferry: ferry, angle: angle,
                                                 wakeCount: 3 + Int((load * 4).rounded()), load: load, date: date, sample: sample)
                          }, effects: (point, effects)) { vessel.stack }
    }

    private func drawVoxelFerryWater(context: inout GraphicsContext, ferry: CityVehicle, angle: Int, wakeCount: Int,
                                     load: CGFloat, date: Date, sample: CityPalette.Sample) {
        let surfaceZ = CityWaterline.surfaceZ
        let texel = IsoProjection.s * CityVoxelWatercraft.scale / CityScale.groundTexelsPerWorldUnit
        let foam = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.82), sample: sample, attenuation: 0.78)
        func dash(_ x: CGFloat, _ y: CGFloat, length: CGFloat, opacity: Double) {
            let offset = CityVoxelWatercraft.worldOffset(x, y, angle: angle)
            let p = IsoProjection.project(ferry.x + offset.dx, ferry.y + offset.dy, surfaceZ)
            let w = (length * texel).rounded(.up), h = max(1, texel.rounded())
            context.fill(Path(CGRect(x: (p.x - w / 2).rounded(), y: p.y.rounded(), width: w, height: h)),
                         with: .color(foam.opacity(opacity)))
        }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        if ferry.isDocked {
            let lap = CGFloat(sin(time * 1.7))
            for x in stride(from: -24, through: 20, by: 11) {
                for side: CGFloat in [-1, 1] {
                    dash(CGFloat(x) + 3 * lap * side, side * 11.5, length: 6, opacity: 0.45 + 0.15 * Double(lap))
                }
            }
            return
        }
        let drift = CGFloat((time * 3).truncatingRemainder(dividingBy: 1))
        let arms = wakeCount * 2
        for step in 0..<arms {
            let along = (CGFloat(step) + drift) * (6 + 2 * load)
            let fade = 1 - Double(step) / Double(arms) * 0.8
            for side: CGFloat in [-1, 1] {
                dash(-31 - along, side * (9 + along * 0.42), length: 5 + CGFloat(step), opacity: 0.7 * fade)
            }
            if step < 3 { dash(-33 - along, 0, length: 4, opacity: 0.5 * fade) }
        }
    }

    func enqueueVoxelRowboat(queue: inout CityLiveQueue, pose: CityWatercraftCrew.RowboatPose, rower: CityAgentFrame,
                             visibleRect: CGRect, lighting: CityLighting.Sample) {
        guard let voxelFrame else { return }
        let world = pose.position
        let surfaceZ = CityWaterline.surfaceZ
        let rowing = rower.state == .sit
        let frame = rowing ? pose.frame : nil
        let grip = frame.map(CityVoxelWatercraft.rowerGripX(frame:))
        let actor = CityVoxelActors(agent: rower, field: voxelFrame, reduceMotion: reduceMotion, oarGripX: grip)
        let key = "vehicle.rowboat.voxel.\(frame ?? -1).\(actor.key)"
        let vessel = CityVoxelWatercraft.poses.posed(key, angle: pose.angle) {
            CityVoxelWatercraft.rowboat(frame: frame, rower: actor)
        }
        let box = vessel.worldBox(at: world, z: surfaceZ)
        let bounds = vessel.projectedBounds(at: IsoProjection.project(world.x, world.y, surfaceZ))
        guard visibleRect.intersects(bounds) else { return }
        let entity = CitySceneEntity(id: "river-rowboat", anchor: .init(x: world.x, y: world.y, z: surfaceZ),
                                     sortKey: box.centroidKey, box: box, screenBounds: bounds)
        enqueueWatercraft(queue: &queue, entity: entity, lighting: lighting, key: key, angle: pose.angle) { vessel.stack }
    }

    private func enqueueWatercraft(queue: inout CityLiveQueue, entity: CitySceneEntity, lighting: CityLighting.Sample,
                                  key: String, angle: Int, occluder: Path? = nil, lightCenter: CGPoint? = nil,
                                  wake: CityLiveDraw? = nil, effects: (origin: CGPoint, draw: CityLiveDraw)? = nil,
                                  build: @escaping () -> CityVoxelStack) {
        let anchor = entity.anchor
        let origin = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        let opening = staticPaths.river
        let surface = opening.offsetBy(dx: 0, dy: CityWaterline.screenDrop)
        let visible = waterlineVisibleRegion(height: entity.box.maxZ)
        let caster = shadowPainter(lighting)
        queue.shadows.add { context in
            var water = context
            water.clip(to: opening)
            water.clip(to: surface)
            if let occluder { water.clip(to: occluder, options: .inverse) }
            caster.drawVoxel(context: &water, key: key, at: origin, angle: angle, surfaceZ: anchor.z, build: build)
        }
        queue.enqueue(entity) { [self] context in
            var effectsContext = context
            if let occluder { effectsContext.clip(to: occluder, options: .inverse) }
            var water = effectsContext
            water.clip(to: visible)
            wake?(&water)
            drawVoxel(context: &water, key: key, at: origin, angle: angle, surfaceZ: anchor.z, lightCenter: lightCenter, build: build)
            if let effects, visible.contains(effects.origin) { effects.draw(&effectsContext) }
        }
    }
}

/// The ferry landing on the east bank: a paved stone quay whose steps follow
/// the shore bevel down to a timber landing stage on piles, a ticket booth,
/// cargo, bollards and a brass lantern. Authored at half scale, stamped at
/// scale 2 in the berth frame: +X runs downstream along the bank, +Y points
/// out over the water toward the moored ferry.
enum CityVoxelWaterfront {
    static let angle = 7
    static let scale: CGFloat = 2
    static var texelsPerWorldUnit: CGFloat { CityScale.groundTexelsPerWorldUnit / scale }

    static let axisX: CGVector = {
        let heading = CityVoxelStack.heading(angleStep: angle)
        return CGVector(dx: cos(heading), dy: sin(heading))
    }()
    static var axisY: CGVector { CGVector(dx: -axisX.dy, dy: axisX.dx) }

    /// Bank point straight landward of the mooring: the stamp pivot.
    static let pivot: CGPoint = {
        let mooring = CityVehicleSystem.ferryDock.mooring
        var near: CGFloat = 0, far: CGFloat = 6
        for _ in 0..<48 {
            let mid = (near + far) / 2
            let p = CGPoint(x: mooring.x - axisY.dx * mid, y: mooring.y - axisY.dy * mid)
            if p.x > eastBankX(atWorldY: p.y) { far = mid } else { near = mid }
        }
        return CGPoint(x: mooring.x - axisY.dx * near, y: mooring.y - axisY.dy * near)
    }()

    static let hullSideY: Int = {
        let mooring = CityVehicleSystem.ferryDock.mooring
        let standoff = (mooring.x - pivot.x) * axisY.dx + (mooring.y - pivot.y) * axisY.dy
        let halfBeam = CGFloat(CityScale.Watercraft.ferry.widthTexels) / 2 / scale
        return Int((standoff * texelsPerWorldUnit - halfBeam).rounded(.down))
    }()

    static let quayX = -46..<30
    static let quayLandY = -16
    static let deckSpans: [(x: Range<Int>, edge: Int)] = [
        (-46 ..< -27, 25), (-27..<0, 23), (0..<9, 21), (9..<18, 20), (18..<26, 19),
    ]
    static let deckX = deckSpans[0].x.lowerBound..<deckSpans[deckSpans.count - 1].x.upperBound
    static let pileXs = [-42, -33, -24, -15, -6, 3, 12, 21]
    static let lanternBase = SIMD2<Int>(-31, 20)
    static let lanternGlassZ = 6, lanternGlassHeight = 4
    static let boothOrigin = SIMD2<Int>(-45, -15)
    static let boothHeight = 17
    private static let benchX = -20
    private static let benchY = -12
    private static let benchWidth = 8

    enum Stop: CaseIterable, Hashable, Sendable {
        case entrance, ticketBooth, bench, pier, waiting
    }

    struct WalkPoint: Sendable {
        let point: CGPoint
        let z: CGFloat
        let stop: Stop?
    }

    /// Walk the actual gravel, stone treads and timber deck, around the
    /// furniture and bollards. Both the mesh and the nav graph share the
    /// berth frame and the height of each surface.
    static let walkingPaths: [[WalkPoint]] = {
        func at(_ x: CGFloat, _ y: CGFloat, _ stop: Stop? = nil, seat: Bool = false) -> WalkPoint {
            let point = world(x, y)
            return WalkPoint(point: point, z: seat ? 2 / texelsPerWorldUnit : walkingSurface(at: point) ?? 0, stop: stop)
        }
        let stairX = gangwayX
        let pierY = CGFloat(deckEdge(atX: Int(stairX))) - 1
        let entrance = at(-4, CGFloat(quayLandY - 13), .entrance)
        let junction = at(-4, -18)
        let head = at(stairX, -7)
        let pier = at(stairX, pierY, .pier)
        let stairs = stride(from: -5, to: Int(pierY), by: 2).map { at(stairX, CGFloat($0)) }
        let seatX = CGFloat(benchX + benchWidth / 2)
        return [
            [entrance, junction, head] + stairs + [pier, at(-3, pierY, .waiting)],
            [junction, at(seatX, CGFloat(benchY + 3)), at(seatX, CGFloat(benchY) + 1.2, .bench, seat: true)],
            [junction, at(-18, -23), at(-40, -23, .ticketBooth)],
        ]
    }()

    private static let deckTop = -7

    private static func deckStart(atX x: Int) -> Int { toeY(atX: x) - 4 }

    private static func treadTop(x: Int, y: Int) -> Int? {
        let fraction = bevelFraction(at: world(CGFloat(x) + 1, CGFloat(y) + 1))
        guard fraction < 1 else { return nil }
        if fraction == 0 { return y == quayLandY || x == quayX.lowerBound ? 2 : 1 }
        if x == quayX.lowerBound { return 2 }
        return 1 - 2 * Int((fraction * 5).rounded(.up))
    }

    static func walkingSurface(at point: CGPoint) -> CGFloat? {
        let dx = point.x - pivot.x, dy = point.y - pivot.y
        let x = (dx * axisX.dx + dy * axisX.dy) * texelsPerWorldUnit
        let y = (dx * axisY.dx + dy * axisY.dy) * texelsPerWorldUnit
        guard CGFloat(quayX.lowerBound) <= x, x < CGFloat(quayX.upperBound),
              CGFloat(quayLandY - 14) <= y, y < CGFloat(deckSpans[0].edge) else { return nil }
        if y < CGFloat(quayLandY) { return x >= -8 && x < 2 ? 1 / texelsPerWorldUnit : nil }
        let row = Int(floor(y / 2)) * 2, col = Int(floor(x / 2)) * 2
        if deckX.contains(col), row >= deckStart(atX: col) {
            return y < CGFloat(deckEdge(atX: col)) ? CGFloat(deckTop) / texelsPerWorldUnit : nil
        }
        return treadTop(x: col, y: row).map { CGFloat($0) / texelsPerWorldUnit }
    }

    /// The transient connection from the ferry's side gate to the pier.
    /// It only exists while the ferry is moored, not in the static graph.
    static let gangwayX: CGFloat = 4.5
    static let boardingPoint = world(gangwayX, CGFloat(hullSideY) + 1.5)
    static var boardingZ: CGFloat {
        CityWaterline.surfaceZ + CGFloat(CityVoxelWatercraft.ferryDeckTexels) / CityVoxelWatercraft.texelsPerWorldUnit
    }

    static func deckEdge(atX x: Int) -> Int { deckSpans.first { $0.x.contains(x) }?.edge ?? deckSpans[deckSpans.count - 1].edge }

    static func world(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let t = texelsPerWorldUnit
        return CGPoint(x: pivot.x + (axisX.dx * x + axisY.dx * y) / t, y: pivot.y + (axisX.dy * x + axisY.dy * y) / t)
    }

    static func eastBankX(atWorldY y: CGFloat) -> CGFloat {
        let s = (y - 28) / 112
        return CityScape.riverCenter(s).x + CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)
    }

    static func bevelFraction(at p: CGPoint) -> CGFloat { min(1, max(0, (eastBankX(atWorldY: p.y) - p.x) / CityShoreline.bevelRun)) }

    /// First texel row, per two-texel column, where the bevel meets the water.
    static func toeY(atX x: Int) -> Int {
        var y = quayLandY
        while y < 40, bevelFraction(at: world(CGFloat(x) + 1, CGFloat(y) + 1)) < 1 { y += 1 }
        return y
    }

    static func corners(x: Range<Int>, y: Range<Int>) -> [CGPoint] {
        let x0 = CGFloat(x.lowerBound), x1 = CGFloat(x.upperBound)
        let y0 = CGFloat(y.lowerBound), y1 = CGFloat(y.upperBound)
        return [world(x0, y0), world(x1, y0), world(x1, y1), world(x0, y1)]
    }

    static let deckFootprints = deckSpans.map { corners(x: $0.x, y: quayLandY..<$0.edge) }

    static func box(around points: [CGPoint], z0: CGFloat, z1: CGFloat) -> CityWorldBox {
        let first = points.first ?? .zero
        var x0 = first.x, x1 = first.x, y0 = first.y, y1 = first.y
        for point in points.dropFirst() {
            x0 = min(x0, point.x); x1 = max(x1, point.x)
            y0 = min(y0, point.y); y1 = max(y1, point.y)
        }
        return CityWorldBox(minX: x0, maxX: x1, minY: y0, maxY: y1, minZ: z0, maxZ: z1)
    }

    static let quayBox = box(around: corners(x: quayX, y: (quayLandY - 14)..<hullSideY),
                            z0: CityWaterline.surfaceZ, z1: 11 / texelsPerWorldUnit)
    static let boothBox = box(around: corners(x: (boothOrigin.x - 1)..<(boothOrigin.x + 11),
                                             y: (boothOrigin.y - 3)..<(boothOrigin.y + 11)),
                             z0: 0, z1: CGFloat(boothHeight) / texelsPerWorldUnit)
    static let lanternBox = box(around: corners(x: (lanternBase.x - 1)..<(lanternBase.x + 3),
                                                y: (lanternBase.y - 1)..<(lanternBase.y + 3)),
                                z0: -7 / texelsPerWorldUnit, z1: CGFloat(lanternGlassZ + lanternGlassHeight + 2) / texelsPerWorldUnit)
    static let projectedBounds = quayBox.projectedBounds.union(boothBox.projectedBounds)
        .union(lanternBox.projectedBounds).insetBy(dx: -2, dy: -2)

    static var lanternPoint: (x: CGFloat, y: CGFloat, z: CGFloat) {
        let p = world(CGFloat(lanternBase.x) + 1, CGFloat(lanternBase.y) + 1)
        return (p.x, p.y, (CGFloat(lanternGlassZ) + CGFloat(lanternGlassHeight) / 2) / texelsPerWorldUnit)
    }

    static let lanternLightColor: UInt32 = 0xFFC779
    static let lanternLightRadius: CGFloat = 3.6
    static let lanternLightPower: CGFloat = 1.3

    static let lanternLights: [CityPixelLight] = {
        let p = lanternPoint, t = Float(texelsPerWorldUnit)
        return [CityPixelLight(position: SIMD3(Float(p.x - pivot.x), Float(p.y - pivot.y), Float(p.z)) * t,
                               color: lanternLightColor, radius: Float(lanternLightRadius) * t, intensity: Float(lanternLightPower))]
    }()

    // MARK: Stacks

    private static let ashlar: [UInt32] = [0xA79A86, 0x9E927F, 0xB2A691, 0x948877]
    private static let paving: [UInt32] = [0xB9AC95, 0xAA9D87]
    private static let coping: UInt32 = 0xD2C6AF
    private static let wetStone: UInt32 = 0x7F8574
    private static let algae: UInt32 = 0x5C6656
    private static let planks: [UInt32] = [0xB47B4D, 0xA86F45]
    private static let pileWood: UInt32 = 0x6E4A2F
    private static let iron: UInt32 = 0x3A3A40

    static func quay() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for x in stride(from: quayX.lowerBound, to: quayX.upperBound, by: 2) {
            let end = deckX.contains(x) ? deckStart(atX: x) : Int.max
            var y = quayLandY
            while y < end, let top = treadTop(x: x, y: y) {
                let cell = (x / 2 + y / 2) & 3
                if top >= 1 {
                    let curb = top == 2
                    let base = x == quayX.lowerBound ? -11 : 0
                    stack.box(x, y, base, 2, 2, top - base, curb ? coping : paving[((x >> 2) + (y >> 2)) & 1], material: .stone)
                } else {
                    let color = top <= -9 ? algae : top == -7 ? wetStone : ashlar[cell]
                    stack.box(x, y, -11, 2, 2, top + 11, color, material: .stone)
                }
                y += 2
            }
        }
        for y in stride(from: quayLandY - 14, to: quayLandY, by: 2) {
            for x in stride(from: -8, to: 2, by: 2) {
                stack.box(x, y, 0, 2, 2, 1, (x / 2 + y / 2) & 1 == 0 ? 0xBFAE8C : 0xAE9C7B, material: .stone)
            }
        }
        for span in deckSpans {
            for x in stride(from: span.x.lowerBound, to: span.x.upperBound, by: 2) {
                let inner = deckStart(atX: x)
                stack.box(x, inner, deckTop - 1, 2, span.edge - inner - 1, 1, planks[(x / 2) & 1], material: .wood)
                stack.box(x, span.edge - 1, -9, 2, 1, 2, CityVoxelProps.endGrain, material: .wood)
            }
        }
        let first = deckSpans[0].x.lowerBound
        for y in stride(from: toeY(atX: first) - 2, to: deckSpans[0].edge - 1, by: 4) {
            stack.box(first, y, -10, 2, 2, 2, pileWood, material: .wood)
        }
        for x in pileXs {
            let edge = deckEdge(atX: x)
            stack.box(x, edge - 2, -10, 2, 2, 7, pileWood, material: .wood)
            stack.box(x, edge - 2, -3, 2, 2, 1, 0x4A3326, material: .wood)
        }
        for x in [-13, 14] {
            let edge = deckEdge(atX: x)
            stack.box(x, edge - 4, -7, 2, 2, 2, iron, material: .metal)
            stack.box(x, edge - 4, -5, 2, 2, 1, 0x4A4A52, material: .metal)
        }
        let coilY = deckEdge(atX: -6) - 6
        for (cx, cy, w, d) in [(-7, coilY, 3, 1), (-7, coilY + 2, 3, 1), (-7, coilY + 1, 1, 1), (-5, coilY + 1, 1, 1)] {
            stack.box(cx, cy, -7, w, d, 1, 0xC9B48A, material: .wood)
        }
        for (cx, cy, cz) in [(8, -14, 1), (13, -13, 1), (10, -13, 6)] {
            stack.box(cx, cy, cz, 5, 5, 2, CityVoxelProps.wood, material: .wood)
            stack.box(cx, cy, cz + 2, 5, 5, 1, 0x8A5C3B, material: .wood)
            stack.box(cx, cy, cz + 3, 5, 5, 2, CityVoxelProps.woodEdge, material: .wood)
        }
        for (z, h, color) in [(1, 1, UInt32(0x5E4330)), (2, 2, UInt32(0x8A5C3B)), (4, 1, UInt32(0x5E4330)),
                              (5, 1, UInt32(0xA2724A))] {
            stack.box(19, -12, z, 3, 3, h, color, material: .wood)
        }
        for legX in [benchX, benchX + benchWidth - 1] { stack.box(legX, benchY, 1, 1, 2, 1, iron, material: .metal) }
        stack.box(benchX, benchY, 2, benchWidth, 2, 1, CityVoxelProps.woodEdge, material: .wood)
        stack.box(benchX, benchY - 1, 2, benchWidth, 1, 3, CityVoxelProps.wood, material: .wood)
        stack.box(-2, -4, 1, 1, 1, 8, 0xEFE3C8, material: .wood)
        let buoy: UInt32 = 0xE8743B, band: UInt32 = 0xF3EBD8
        stack.box(-3, -5, 7, 3, 1, 1, band)
        stack.box(-3, -5, 3, 3, 1, 1, band)
        stack.box(-4, -5, 4, 1, 1, 3, buoy)
        stack.box(0, -5, 4, 1, 1, 3, buoy)
        return stack
    }

    static func lantern(emission: UInt8) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let x = lanternBase.x, y = lanternBase.y, glass = lanternGlassZ
        stack.box(x - 1, y - 1, -7, 4, 4, 1, iron, material: .metal)
        stack.box(x, y, -6, 2, 2, glass - 1 + 6, iron, material: .metal)
        stack.box(x - 1, y - 1, glass - 1, 4, 4, 1, CityVoxelProps.brass, material: .metal)
        let h = lanternGlassHeight, pane: UInt32 = emission > 0 ? lanternLightColor : 0x5E6B6A
        for (cx, cy) in [(x - 1, y - 1), (x + 2, y - 1), (x - 1, y + 2), (x + 2, y + 2)] {
            stack.box(cx, cy, glass, 1, 1, h, iron, material: .metal)
        }
        stack.box(x, y - 1, glass, 2, 4, h, pane, material: .glass, emission: emission)
        stack.box(x - 1, y, glass, 4, 2, h, pane, material: .glass, emission: emission)
        stack.box(x - 1, y - 1, glass + h, 4, 4, 1, iron, material: .slate)
        stack.box(x, y, glass + lanternGlassHeight + 1, 2, 2, 1, CityVoxelProps.brass, material: .metal)
        return stack
    }

    static func booth(lit: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let x0 = boothOrigin.x, y0 = boothOrigin.y
        let teal: UInt32 = 0x3B7C83, cream: UInt32 = 0xEFE3C8
        let pane: UInt32 = lit ? 0xFFC66E : 0x3E5F6E, glow: UInt8 = lit ? 210 : 0
        stack.box(x0 - 1, y0 - 1, 0, 12, 12, 2, 0x9E927F, material: .stone)
        for (px, py) in [(x0, y0), (x0 + 9, y0), (x0, y0 + 9), (x0 + 9, y0 + 9)] {
            stack.box(px, py, 2, 1, 1, 9, cream, material: .wood)
        }
        stack.box(x0 + 1, y0, 2, 2, 1, 9, teal, material: .wood)
        stack.box(x0 + 3, y0, 2, 4, 1, 4, cream, material: .wood)
        stack.box(x0 + 3, y0, 6, 4, 1, 4, pane, material: .glass, emission: glow)
        stack.box(x0 + 3, y0, 10, 4, 1, 1, teal, material: .wood)
        stack.box(x0 + 7, y0, 2, 2, 1, 9, teal, material: .wood)
        stack.box(x0, y0 + 1, 2, 1, 3, 9, teal, material: .wood)
        stack.box(x0, y0 + 4, 2, 1, 2, 4, teal, material: .wood)
        stack.box(x0, y0 + 4, 6, 1, 2, 2, pane, material: .glass, emission: glow)
        stack.box(x0, y0 + 4, 8, 1, 2, 3, teal, material: .wood)
        stack.box(x0, y0 + 6, 2, 1, 3, 9, teal, material: .wood)
        stack.box(x0 + 1, y0 + 1, 2, 8, 8, 9, teal, material: .wood)
        stack.box(x0 + 9, y0 + 1, 2, 1, 8, 9, teal, material: .wood)
        stack.box(x0 + 1, y0 + 9, 2, 8, 1, 9, teal, material: .wood)
        for row in 1...3 {
            for x in stride(from: x0, to: x0 + 10, by: 2) {
                stack.box(x, y0 - row, 11 - row, 2, 1, 1, ((x - x0) / 2).isMultiple(of: 2) ? 0xC44B3A : 0xF1E6CF)
            }
        }
        stack.box(x0 - 1, y0 - 1, 11, 12, 12, 1, 0xB04A3A, material: .slate)
        stack.box(x0, y0, 12, 10, 10, 1, 0x9A3E30, material: .slate)
        stack.box(x0 + 2, y0 + 2, 13, 6, 6, 1, 0x9A3E30, material: .slate)
        stack.box(x0 + 1, y0 + 4, 14, 8, 1, 3, 0xF3EBD8, material: .wood)
        for x in [x0 + 2, x0 + 4, x0 + 6] { stack.box(x, y0 + 3, 15, 1, 1, 1, 0x2F4A78) }
        return stack
    }
}

extension CityRenderer {
    /// Layer the low quay, booth and lantern independently so a walking
    /// passenger can pass behind the booth but in front of the quay.
    func enqueueVoxelWaterfront(queue: inout CityLiveQueue, visibleRect: CGRect, lighting: CityLighting.Sample, ferryDocked: Bool) {
        guard let voxelFrame else { return }
        typealias Port = CityVoxelWaterfront
        guard visibleRect.intersects(Port.projectedBounds) else { return }
        let origin = IsoProjection.project(Port.pivot.x, Port.pivot.y, 0)
        let lights = Port.lanternLights
        let emissionStep = min(8, Int((voxelFrame.localIntensity * 8).rounded()))
        let anchor = CityWorldAnchor(x: Port.pivot.x, y: Port.pivot.y, z: 0)
        let lit = voxelFrame.sample.night > 0.25
        let caster = shadowPainter(lighting)
        queue.shadows.add { context in
            caster.drawVoxel(context: &context, key: "prop.port.booth.0", at: origin, angle: Port.angle,
                             scale: Port.scale) { Port.booth(lit: false) }
        }
        func draw(_ context: inout GraphicsContext, _ key: String, _ build: () -> CityVoxelStack) {
            drawVoxel(context: &context, key: key, at: origin, angle: Port.angle, scale: Port.scale,
                      extraLights: lights, nearbyLights: false, build: build)
        }
        func enqueue(_ id: String, _ box: CityWorldBox, _ hit: CityHitTarget, draw: @escaping CityLiveDraw) {
            queue.enqueue(.init(id: id, anchor: anchor, sortKey: box.centroidKey, box: box,
                                hitTarget: hit, hitsProjectedBox: true), draw: draw)
        }
        enqueue("ferry-port", Port.quayBox, .ferryPier) { context in
            draw(&context, "prop.port.quay", Port.quay)
            if ferryDocked {
                draw(&context, "prop.port.moorings") {
                    CityVoxelWatercraft.moorings(deckEdge: Port.deckEdge(atX:), hullSide: Port.hullSideY)
                }
            }
        }
        enqueue("ferry-port-lantern", Port.lanternBox, .ferryPier) { context in
            draw(&context, "prop.port.lantern.\(emissionStep)") { Port.lantern(emission: UInt8(emissionStep * 30)) }
        }
        enqueue("ferry-ticket-booth", Port.boothBox, .ferryTicketBooth) { context in
            draw(&context, "prop.port.booth.\(lit ? 1 : 0)") { Port.booth(lit: lit) }
        }
    }

    func gatherWaterfrontLights(into field: CityVoxelFrame, visible: CGRect) {
        let p = CityVoxelWaterfront.lanternPoint
        guard visible.contains(IsoProjection.project(p.x, p.y, p.z)) else { return }
        field.emit(SIMD3(Float(p.x), Float(p.y), Float(p.z)), CityVoxelWaterfront.lanternLightColor,
                   Float(CityVoxelWaterfront.lanternLightRadius), Float(CityVoxelWaterfront.lanternLightPower))
    }

    func drawVoxelPortRipples(context: inout GraphicsContext, time: TimeInterval, visibleRect: CGRect) {
        typealias Port = CityVoxelWaterfront
        let ink = CalmCityStyle.ink.color
        for (index, x) in Port.pileXs.enumerated() {
            let foot = Port.world(CGFloat(x) + 1, CGFloat(Port.deckEdge(atX: x)) - 1)
            let center = IsoProjection.project(foot.x, foot.y, CityWaterline.surfaceZ)
            guard visibleRect.contains(center) else { continue }
            let phase = reduceMotion ? 0.4 : time / 2.6 + Double(index) * 0.37
            for ring in 0..<2 {
                let progress = CGFloat((phase + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1))
                let radius = 0.12 + 0.26 * progress
                let rx = radius * IsoProjection.s * 1.414_213_562, ry = radius * IsoProjection.fy * 1.414_213_562
                let grid = CityPixelGrid.detail
                var wake = Path()
                for side: CGFloat in [-1, 1] {
                    let y = center.y + side * ry
                    grid.addLine(&wake, from: CGPoint(x: center.x - rx * 0.6, y: y), to: CGPoint(x: center.x + rx * 0.6, y: y))
                    grid.addCell(&wake, at: CGPoint(x: center.x + side * rx, y: center.y))
                }
                context.fill(wake, with: .color(ink.opacity(0.16 * Double(1 - progress * 0.8))))
            }
        }
    }
}
