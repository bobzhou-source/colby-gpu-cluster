import CoreGraphics

/// Four illumination epochs; they never alter masonry or its silhouette.
struct CityWindowLight: Hashable, Sendable {
    static let night = Self(darkness: 1)

    let bucket: Int

    init(darkness: Double) {
        bucket = Int((4 * min(1, max(0, darkness))).rounded())
    }

    var isOn: Bool { bucket > 0 }
    var amount: Double { Double(bucket) / 4 }

    func emission(_ maximum: Int) -> UInt8 { UInt8(maximum * bucket / 4) }

    func color(reflective: UInt32, warm: UInt32) -> UInt32 {
        guard bucket != 0 else { return reflective }
        guard bucket != 4 else { return warm }
        func channel(_ shift: Int) -> UInt32 {
            let a = Int((reflective >> shift) & 255), b = Int((warm >> shift) & 255)
            return UInt32(a + (b - a) * bucket / 4) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}

/// GPU pavilions share a stone plinth and timber joinery; the slot seed changes
/// the roof form, fabric, paint and bay rhythm without changing the lot plan.
enum CityVoxelBuildings {
    static let texels = CityScale.groundTexelsPerWorldUnit
    private static let slab = CityScale.plotSlabHeightTexels
    static var foundationZ: CGFloat { CityScale.world(slab) }
    private static let plinth = 14
    private static let doorLeafInset = 2
    private static let ink: UInt32 = 0x343443
    private static let timber: UInt32 = 0x684437
    private static let brass: UInt32 = 0xad7946
    private static let iron: UInt32 = 0x58616d
    private static let stone: UInt32 = 0x989387
    private static let paper: UInt32 = 0xeed9ad
    private static let gold: UInt32 = 0xffbe63
    private static let beaconGold: UInt32 = 0xffd27a
    /// Texels above the top tier that `worldBounds` reserves for roofs.
    private static let crownHeadroom = 151

    enum State: String, Sendable {
        case free, allocated, drained, unknown, building
    }

    struct Activity {
        let state: State, heat: Int, owner: Bool
        var ruin: RuinTier? = nil
        var decay: AbandonmentStage = .maintained
        var warning: Int = 0
        var isStalled = false
        var windowLight: CityWindowLight = .night
        var emission: RoomEmissionMask = .empty
    }

    enum ScaffoldFace: CaseIterable, Sendable {
        case front, right, back, left

        var alongX: Bool { self == .front || self == .back }
    }

    struct Design: Sendable {
        let district: CityDistrict
        let slot: Int
        let seed: UInt32
        let w, d, height: Int
        let facade: UInt32
        let variants: Int
        let scaffoldFace: ScaffoldFace
        let kickoffPallet: SIMD2<Int>?

        init(plot: CityPlot, building: BuildingSpec, slot: Int, construction: Bool = true) {
            district = CityAtlasLayout.kind(for: plot.node)
            self.slot = slot
            let plotSeed = CityRandom.stringHash(plot.id)
            seed = plotSeed &+ UInt32(truncatingIfNeeded: slot) &* 0x9e37_79b9
            w = max(36, CityVoxelBuildings.units(building.bw))
            d = max(36, CityVoxelBuildings.units(building.bd))
            height = max(32, CityVoxelBuildings.units(min(building.h, CityRenderer.maxBuildingWorldHeight)))
            let pigment = CalmCityStyle.pavilionBase(facade: building.facade)
            facade = UInt32(clamping: Int(pigment.r.rounded())) << 16
                | UInt32(clamping: Int(pigment.g.rounded())) << 8
                | UInt32(clamping: Int(pigment.b.rounded()))
            // Consecutive lots on an island get distinct silhouettes, even on
            // the three permanent lots before the density reveal starts.
            variants = (Int(plotSeed % 10) + slot * 3) % 10
            scaffoldFace = construction ? Self.clearScaffoldFace(plot: plot, building: building) : .front
            if !construction {
                kickoffPallet = nil
            } else if scaffoldFace == .right {
                kickoffPallet = Self.rightScaffoldPallet(plot: plot, building: building, width: w, depth: d)
            } else {
                kickoffPallet = SIMD2(w + 1, d - 9)
            }
        }

        /// The right-hand decks and lift occupy the usual pallet site. Try
        /// clear ground beyond their outer rail, then around their ends.
        private static func rightScaffoldPallet(plot: CityPlot, building: BuildingSpec, width: Int, depth: Int) -> SIMD2<Int>? {
            let origin = CityVoxelBuildings.origin(plot: plot, building: building)
            let lot = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            for point in [SIMD2(width + 18, depth - 31), SIMD2(width + 1, depth + 3),
                          SIMD2(width + 1, -30), SIMD2(width - 16, -30), SIMD2(-16, depth - 30)] {
                let foot = CGRect(x: origin.x + CityScale.world(point.x - 1), y: origin.y + CityScale.world(point.y - 1),
                                  width: CityScale.world(16), height: CityScale.world(30))
                guard lot.contains(foot), !plot.buildings.contains(where: { neighbor in
                    CGRect(x: plot.x + neighbor.ox, y: plot.y + neighbor.oy, width: neighbor.bw, height: neighbor.bd)
                        .intersects(foot)
                }) else { continue }
                return point
            }
            return nil
        }

        private static func clearScaffoldFace(plot: CityPlot, building: BuildingSpec) -> ScaffoldFace {
            let x0 = building.ox, x1 = x0 + building.bw, y0 = building.oy, y1 = y0 + building.bd
            let need = CityScale.world(17)
            var best = ScaffoldFace.front, largest: CGFloat = -.infinity
            for face in ScaffoldFace.allCases {
                let positive = face == .front || face == .right
                let edge = face.alongX ? (positive ? y1 : y0) : (positive ? x1 : x0)
                let range = face.alongX ? x0..<x1 : y0..<y1
                let boundary = face.alongX ? plot.d : plot.w
                var clearance = positive ? boundary - edge : edge
                for n in plot.buildings where n.ox != x0 || n.oy != y0 {
                    let along = face.alongX ? n.ox : n.oy
                    let across = face.alongX ? n.oy : n.ox
                    let far = across + (face.alongX ? n.bd : n.bw)
                    guard along < range.upperBound, along + (face.alongX ? n.bw : n.bd) > range.lowerBound else { continue }
                    if positive && far > edge { clearance = min(clearance, across - edge) }
                    if !positive && across < edge { clearance = min(clearance, edge - far) }
                }
                if clearance >= need { return face }
                if clearance > largest { (best, largest) = (face, clearance) }
            }
            return best
        }

        var crossWing: Bool { (variants == 4 || variants == 7) && w >= 146 && d >= 94 }
        var masonry: Bool { district == .large || district == .metropolis }
        var gambrel: Bool { variants == 2 || variants == 9 }
        var mansard: Bool { variants == 3 || variants == 5 }
        var cupola: Bool { masonry && variants == 5 }
        var turret: Bool { masonry && variants == 8 }
        var clock: Bool { masonry && variants == 1 }
        var arcade: Bool { !crossWing && (variants == 1 || variants == 3 || variants == 8) && w >= 140 }
        var doorX: Int { crossWing ? w / 3 : w * (variants.isMultiple(of: 2) ? 44 : 56) / 100 }
        // The leaf is inset on both sides of the framed width.
        var doorW: Int { min(46, max(CityScale.minBuildingDoorWidthTexels + 2 * doorLeafInset, w * 27 / 100)) }
        var doorClearWidth: Int { doorW - 2 * doorLeafInset }
        var doorH: Int { min(60, max(CityScale.minBuildingDoorHeightTexels, height * (district == .hamlet ? 43 : 30) / 100)) }
        var doorLamp: SIMD3<Float> { SIMD3(Float(doorX + doorW / 2 + 12), Float(d + 10), Float(slab + plinth + doorH - 10)) }
        var diodeX: Int { doorX - doorW / 2 - 8 }
        var diodeZ: Int { slab + plinth + doorH - 11 }
        var wing: RoofSpan { RoofSpan(x: 0, y: 0, w: w, d: d, z: slab + height) }
        var pitched: Bool { !masonry || variants != 0 }
        var ridgeAlongX: Bool { variants != 1 && variants != 6 && variants != 9 }

        func tier(inset: CGFloat, z: Int) -> RoofSpan {
            let amount = min((min(w, d) - 32) / 2, units(inset))
            // Keep the street edge of the gallery clear on stepped terraces.
            let shift = variants == 6 || variants == 9 ? amount * 2 / 3 : 0
            return RoofSpan(x: amount + shift, y: amount - shift, w: w - 2 * amount, d: d - 2 * amount, z: z)
        }

        func top(building: BuildingSpec) -> RoofSpan {
            tier(inset: building.tiers.last?.inset ?? 0, z: slab + height)
        }

        func monitor(on roof: RoofSpan) -> RoofSpan {
            RoofSpan(x: roof.x + roof.w / 6, y: roof.y + roof.d / 5,
                     w: roof.w * 47 / 100, d: roof.d * 33 / 100, z: roof.z + 19)
        }

        func gableRidgeStep(run: Int, rise: Int, textured: Bool) -> Int {
            let brokenPitch = textured && gambrel
            let rowSize = textured && !brokenPitch ? 7 : 5
            let pitchStep = max(1, rise * rowSize / max(1, run / 2))
            return brokenPitch ? max(1, pitchStep / 3) : pitchStep
        }

        /// Top of the main roof's ridge flashing, not the top of a chimney or spire.
        func roofPeak(on roof: RoofSpan) -> SIMD3<Int> {
            if !pitched {
                let monitor = monitor(on: roof)
                return SIMD3(monitor.x + monitor.w / 2, monitor.y + monitor.d / 2,
                             monitor.z + 15 + gableRidgeStep(run: monitor.d, rise: 15, textured: false) + 6)
            }
            let rise = rise(of: roof)
            let depth = crossWing ? roof.rearDepth : roof.d
            let alongX = crossWing || ridgeAlongX
            let trim = mansard ? 9 : gableRidgeStep(run: alongX ? depth : roof.w, rise: rise, textured: true) + 6
            return SIMD3(roof.x + roof.w / 2, roof.y + depth / 2, roof.z + rise + trim)
        }

        func rise(of roof: RoofSpan) -> Int {
            guard pitched else { return 12 }
            if mansard || gambrel || clock { return min(60, max(24, min(roof.w, roof.d) * 39 / 100)) }
            let span = ridgeAlongX ? roof.d : roof.w
            let pitch = switch district {
            case .hamlet: variants % 2 == 0 ? 33 : 26
            case .town: 28
            case .mid: 23
            case .large: 18
            case .metropolis, .civic: 21
            }
            return max(15, min(60, span * pitch / 100))
        }

        var coolerCount: Int {
            switch district {
            case .metropolis: 2
            case .large, .mid: 1
            default: 0
            }
        }

        func cooler(on roof: RoofSpan, index: Int) -> SIMD3<Int> {
            let x = roof.x + roof.w * (crossWing ? 74 + index * 17 : ridgeAlongX ? 53 + index * 23 : 75) / 100
            let y = roof.y + roof.d * (crossWing ? 49 : ridgeAlongX ? 77 : 48 + index * 24) / 100
            return SIMD3(x, y, roof.z + roofSlope(atX: x, y: y, on: roof) - 3)
        }

        func roofSlope(atX x: Int, y: Int, on roof: RoofSpan) -> Int {
            guard pitched else { return 7 }
            let u = x - roof.x, v = y - roof.y
            let peak = rise(of: roof)
            if crossWing {
                let rear = profile(v, run: roof.rearDepth, peak: peak)
                let front = v >= roof.rearDepth / 2 ? profile(u, run: roof.frontWidth, peak: peak) : 0
                return max(rear, front) + 7
            }
            if mansard {
                let edge = min(u, roof.w - u, v, roof.d - v)
                return profile(edge, run: min(roof.w, roof.d), peak: peak) + 7
            }
            return profile(ridgeAlongX ? v : u, run: ridgeAlongX ? roof.d : roof.w, peak: peak) + 7
        }

        func profile(_ cross: Int, run: Int, peak: Int) -> Int {
            let distance = max(0, min(cross, run - cross))
            let half = max(1, run / 2)
            guard gambrel || mansard else { return distance * peak / half }
            let knee = max(1, half / 3)
            let shoulder = peak * 3 / 4
            if distance <= knee { return shoulder * distance / knee }
            return shoulder + (peak - shoulder) * (distance - knee) / max(1, half - knee)
        }

        func chimney(on roof: RoofSpan) -> SIMD3<Int> {
            let x = roof.x + roof.w * (cupola ? 19 : ridgeAlongX ? 28 : 48) / 100
            let y = roof.y + (crossWing ? roof.rearDepth / 2 : roof.d * (ridgeAlongX ? 50 : 25) / 100)
            return SIMD3(x, y, roof.z + rise(of: roof) + (district == .hamlet ? 23 : 28))
        }

        func maximumZ(on roof: RoofSpan, fixtures: [RoofFixture]) -> Int {
            let rise = rise(of: roof)
            let hasMast = fixtures.contains {
                if case .antennaMast = $0 { return true }
                return false
            }
            let detail = hasMast || district == .metropolis ? 89 : cupola || turret ? 81 : 45
            return roof.z + rise + detail
        }

        /// Era-aware top for visual bounds: campus antennas, the thriving
        /// cupola and the citadel spire rise above the plain roof detail.
        func maximumZ(on roof: RoofSpan, fixtures: [RoofFixture], era: CityRuntimeEra) -> Int {
            var top = maximumZ(on: roof, fixtures: fixtures)
            if era >= .campus { top = max(top, roof.z + rise(of: roof) + 60) }
            if era >= .thriving { top = max(top, crown(on: roof).top + 2) }
            if era == .citadel { top = max(top, spireTop(on: roof) + 2) }
            return top
        }

        /// Where the thriving cupola stands (or the existing bell/turret, for
        /// designs that already carry one) and the top it reaches.
        struct Crown {
            let x, y, foot, top: Int
            let tower: Bool
        }

        func crown(on roof: RoofSpan) -> Crown {
            if cupola || turret {
                let r = min(cupola ? 18 : 25, min(roof.w, roof.d) / 5)
                let top = roof.z + rise(of: roof) + 75
                return Crown(x: roof.x + (cupola ? roof.w * 40 / 100 : r),
                             y: roof.y + (cupola ? roof.d / 2 : roof.d - r), foot: top, top: top, tower: true)
            }
            let offset: (Int, Int) = if !pitched { (roof.w * 35 / 100, roof.d * 78 / 100) }
                else if crossWing { (roof.frontWidth / 2, roof.d * 84 / 100) }
                else if mansard { (roof.w * (ridgeAlongX ? 44 : 50) / 100, roof.d * (ridgeAlongX ? 50 : 78) / 100) }
                else if ridgeAlongX { (max(16, roof.w * 13 / 100), roof.d / 2) }
                else { (roof.w / 2, roof.d * 82 / 100) }
            let x = roof.x + offset.0, y = roof.y + offset.1
            let foot = roof.z + roofSlope(atX: x, y: y, on: roof) - 4
            return Crown(x: x, y: y, foot: foot, top: foot + 46, tower: false)
        }

        /// Ridge point of the antenna mast.
        func mastPoint(on roof: RoofSpan) -> (x: Int, y: Int) {
            (roof.x + roof.w * (ridgeAlongX ? 79 : 50) / 100,
             roof.y + (crossWing ? roof.rearDepth / 2 : roof.d * (ridgeAlongX ? 50 : 76) / 100))
        }

        /// The citadel spire sits on the crown and stays inside the headroom
        /// `worldBounds` reserves, so depth sorting and culling still hold.
        func spireTop(on roof: RoofSpan, crown mounted: Crown? = nil) -> Int {
            let base = (mounted ?? crown(on: roof)).top
            let available = slab + height + crownHeadroom - 2 - base
            return base + max(18, min(64, available))
        }

        func ownerLamp(on roof: RoofSpan) -> SIMD3<Int> {
            let fraction = !pitched ? 72 : cupola ? 65 : ridgeAlongX ? 59 : 50
            let x = roof.x + roof.w * fraction / 100
            let y = roof.y + (crossWing ? roof.rearDepth / 2 : roof.d / 2)
            return SIMD3(x, y, roof.z + rise(of: roof) + 28)
        }

        func bayCount(_ width: Int, base: Bool) -> Int {
            let rhythm = switch district {
            case .hamlet, .town: 52
            case .mid: 57
            case .large: 61
            case .metropolis, .civic: 49
            }
            return min(6, max(base ? 2 : 1, (width + (variants % 2) * 16) / rhythm))
        }

        func rowLayout(_ h: Int, ground: Bool) -> Rows {
            let count = min(5, max(1, (h + 19) / (district == .metropolis ? 59 : 68)))
            let bay = max(1, h / count)
            return Rows(count: count, bay: bay, head: min(42, max(12, bay * (ground ? 52 : 62) / 100)))
        }
    }

    struct RoofSpan: Equatable, Sendable {
        let x, y, w, d, z: Int
        var frontWidth: Int { w * 65 / 100 }
        var rearDepth: Int { d * 63 / 100 }
        var footprint: CGRect { CGRect(x: x, y: y, width: w, height: d) }
        func facade(_ side: Bool, along: Int, out: Int, width: Int, depth: Int) -> (x: Int, y: Int, w: Int, d: Int) {
            side ? (x + w + out, y + along, depth, width) : (x + along, y + d + out, width, depth)
        }
    }

    struct Rows: Sendable {
        let count, bay, head: Int
        func center(_ row: Int) -> Int { bay * row + bay * 54 / 100 }
    }

    /// The sole tier/wing/arcade subdivision. Both room allocation and the
    /// mason consume the same opening ranges, including missing door bays.
    struct Masonry: Sendable {
        struct Hall: Sendable {
            let shape: HallShape
            let front, side: Range<Int>
            var span: RoofSpan { shape.span }
            var bottom: Int { shape.bottom }
        }
        struct FloorPlan: Sendable {
            let span: RoofSpan
            let bottom: Int
            let halls: [Hall]
        }
        let design: Design
        let height: Int
        let complete: Bool
        let tiers: [FloorPlan]
        let inventory: MasonryInventory
        let tierKey: String
        var state: State

        /// Walk the massing once, without constructing any wall solids. The
        /// completed-capacity pass only visits these spans and counts bays.
        private static func walk(design: Design, building: BuildingSpec, height: Int,
                                 hall: (HallShape) -> Void, finish: (RoofSpan, Int) -> Void) {
            func emit(_ span: RoofSpan, _ bottom: Int, _ index: Int, _ start: Int = 0) {
                hall(HallShape(span: span, bottom: bottom, index: index, sideStart: start, design: design))
            }
            for index in 0..<max(1, building.tiers.count) {
                let tier = building.tiers.isEmpty ? nil : building.tiers[index]
                let top = Int((CGFloat(design.height) * (tier?.f1 ?? 1)).rounded())
                guard top <= height else { break }
                let bottom = slab + max(plinth, Int((CGFloat(design.height) * (tier?.f0 ?? 0)).rounded()))
                let span = design.tier(inset: tier?.inset ?? 0, z: slab + top)
                if design.crossWing {
                    let front = RoofSpan(x: span.x, y: span.y, w: span.frontWidth, d: span.d, z: span.z)
                    let rear = RoofSpan(x: span.x + front.w, y: span.y, w: span.w - front.w, d: span.rearDepth, z: span.z)
                    emit(front, bottom, index, rear.d)
                    emit(rear, bottom, index)
                } else if design.arcade && index == 0 && span.z - bottom >= 86 {
                    let deck = bottom + min(78, (span.z - bottom) * 2 / 3)
                    let inset = RoofSpan(x: span.x, y: span.y, w: span.w - 31, d: span.d, z: deck)
                    emit(inset, bottom, index)
                    emit(span, deck, index + 1)
                } else {
                    emit(span, bottom, index)
                }
                finish(span, bottom)
            }
        }

        struct Bays: Sendable {
            let length, count, width: Int

            init(_ length: Int, design: Design, ground: Bool) {
                self.length = length
                count = design.bayCount(length, base: ground && length >= 78)
                width = min(42, max(9, length / count * (design.masonry ? 61 : 54) / 100))
            }

            func center(_ bay: Int) -> Int { length * (2 * bay + 1) / (2 * count) }

            func crossesDoor(_ bay: Int, x: Int, design: Design) -> Bool {
                abs(x + center(bay) - design.doorX) < (design.doorW + width) / 2 + 2
            }
        }

        struct HallShape: Sendable {
            let span: RoofSpan
            let bottom, index, sideStart: Int
            let rows: Rows
            let front, side: Bays
            var habitable: Bool { span.z - bottom > 3 }

            init(span: RoofSpan, bottom: Int, index: Int, sideStart: Int, design: Design) {
                self.span = span
                self.bottom = bottom
                self.index = index
                self.sideStart = sideStart
                let sideLength = span.d - sideStart
                rows = design.rowLayout(span.z - bottom, ground: index == 0)
                front = Bays(span.w, design: design, ground: index == 0)
                side = Bays(sideLength, design: design, ground: index == 0)
            }
        }

        static func completedRoomCount(design: Design, building: BuildingSpec) -> Int {
            var count = 0
            walk(design: design, building: building, height: design.height) { shape in
                guard shape.habitable else { return }
                count += shape.rows.count * (shape.front.count + shape.side.count - 1)
                if shape.index == 0 {
                    // The side retains the corner room even when the door
                    // removes its front glazing.
                    for bay in 0..<(shape.front.count - 1) where shape.front.crossesDoor(bay, x: shape.span.x, design: design) {
                        count -= 1
                    }
                }
            } finish: { _, _ in }
            return count
        }

        init(design: Design, building: BuildingSpec, height: Int, complete: Bool, state: State = .free) {
            self.state = state
            self.design = design
            self.height = height
            self.complete = complete
            var tiers: [FloorPlan] = []
            var inventory = MasonryInventory()
            var mass = 0
            var halls: [Hall] = []
            Self.walk(design: design, building: building, height: height) { shape in
                let span = shape.span, rows = shape.rows
                func openings(side: Bool) -> Range<Int> {
                    let first = inventory.openings.count
                    guard shape.habitable else { return first..<first }
                    let bays = side ? shape.side : shape.front
                    for row in 0..<rows.count {
                        let z = shape.bottom + rows.center(row)
                        for bay in 0..<bays.count {
                            if !side && shape.index == 0 && row == 0 && bays.crossesDoor(bay, x: span.x, design: design) { continue }
                            let center = bays.center(bay)
                            let p = side ? SIMD3(span.x + span.w + 3, span.y + shape.sideStart + center, z)
                                         : SIMD3(span.x + center, span.y + span.d + 3, z)
                            inventory.add(mass: mass, floor: z, side: side, distanceFromCorner: bays.count - 1 - bay,
                                          position: p, width: bays.width, height: rows.head)
                        }
                    }
                    return first..<inventory.openings.count
                }
                halls.append(Hall(shape: shape, front: openings(side: false), side: openings(side: true)))
                mass += 1
            } finish: { span, bottom in
                tiers.append(FloorPlan(span: span, bottom: bottom, halls: halls))
                halls = []
            }
            self.tiers = tiers
            tierKey = tiers.map { "\($0.span.x),\($0.span.y),\($0.span.w),\($0.span.d),\($0.bottom),\($0.span.z)" }.joined(separator: ";")
            self.inventory = inventory
        }
    }

    static func plan(for plot: CityPlot, building: BuildingSpec, slot: Int, stage: Int, ruin: RuinTier?,
                     previous: BuildingPlan? = nil) -> BuildingPlan {
        let design = previous?.pavilion?.design ?? Design(plot: plot, building: building, slot: slot)
        let tierCount = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: stage)
        let complete = visible == tierCount
        let height = complete ? design.height : Int((CGFloat(design.height) * building.tiers[visible - 1].f1).rounded())
        let state = CityRenderer.voxelPavilionState(plot: plot, slot: slot, state: CalmCityStyle.buildingState(for: plot))
        let operational = ruin == nil && (state == .free || state == .allocated)
        if var previous, previous.pavilion?.height == height, previous.pavilion?.complete == complete {
            previous.update(state: state, operational: operational)
            return previous
        }
        let masonry = Masonry(design: design, building: building, height: height, complete: complete, state: state)
        let base = origin(plot: plot, building: building)
        let datum = CityWorldAnchor(x: base.x, y: base.y, z: 0)
        let entrance = EntranceSocket(anchor: datum.offset(texels: SIMD3(design.doorX, design.d + 8, slab + plinth)),
                                      width: design.doorClearWidth, height: design.doorH)
        let roof = complete ? design.top(building: building) : stalledRoof(design, building: building, height: height)
        let crest = complete ? design.roofPeak(on: roof)
            : SIMD3(roof.x + roof.w / 2, roof.y + roof.d / 2, roof.z + (design.pitched ? min(12, design.rise(of: roof)) : 5))
        var bounds = worldBounds(plot: plot, building: building)
        if !complete { bounds.maxZ = CityScale.world(roof.z + 18) }
        return BuildingPlan(id: BuildingID(plotID: plot.id, slot: slot), inventory: masonry.inventory, origin: datum,
                            operational: operational,
                            entrances: [entrance], roofSockets: [RoofSocket(anchor: datum.offset(texels: crest))],
                            physicalBounds: bounds, pavilion: masonry)
    }
    static func origin(plot: CityPlot, building: BuildingSpec) -> CGPoint {
        CGPoint(x: plot.x + building.ox, y: plot.y + building.oy)
    }

    static func roofAnchor(plot: CityPlot, building: BuildingSpec) -> CityWorldAnchor {
        let base = origin(plot: plot, building: building)
        let design = Design(plot: plot, building: building, slot: plot.buildings.firstIndex(of: building) ?? 0)
        let peak = design.roofPeak(on: design.top(building: building))
        return CityWorldAnchor(x: base.x + CGFloat(peak.x) / texels, y: base.y + CGFloat(peak.y) / texels,
                               z: CGFloat(peak.z) / texels)
    }

    /// One reservation list drives both the baked shell and live overlays.
    /// Bounds include overhangs and the swept envelope of moving roof props.
    struct RoofLayout {
        enum Kind: Equatable {
            case monitor, tower, crown, chimney, cooler, cistern, smokestack, radar, ownerLamp, tank, pennant, beacon
            case mast(Int)
            case dormer(RoofSpan, Int)
            case crossGable(RoofSpan)
        }

        struct Mount {
            let kind: Kind
            let footprint: CGRect
            let point: SIMD3<Int>
        }

        fileprivate(set) var mounts: [Mount] = []
        fileprivate(set) var crown: Design.Crown?

        func point(for kind: Kind) -> SIMD3<Int>? {
            mounts.first { $0.kind == kind }?.point
        }

        fileprivate mutating func reserve(_ kind: Kind, footprint: CGRect, point: SIMD3<Int>) -> Bool {
            guard clear(footprint) else { return false }
            mounts.append(Mount(kind: kind, footprint: footprint, point: point))
            return true
        }

        private func clear(_ footprint: CGRect) -> Bool {
            // Require a texel of daylight between any two occupied envelopes.
            !mounts.contains { mount in
                let other = mount.footprint
                return footprint.minX <= other.maxX && footprint.maxX >= other.minX
                    && footprint.minY <= other.maxY && footprint.maxY >= other.minY
            }
        }

        fileprivate func nearest(to target: SIMD2<Int>, envelope: CGRect, support: CGRect,
                                 on roof: RoofSpan, crossWing: Bool) -> SIMD2<Int>? {
            var best: SIMD2<Int>?
            var bestDistance = Int.max
            for region in 0..<(crossWing ? 2 : 1) {
                let w = crossWing && region == 1 ? roof.frontWidth : roof.w
                let d = crossWing && region == 0 ? roof.rearDepth : roof.d
                let minX = roof.x + 5 - Int(support.minX), maxX = roof.x + w - 5 - Int(support.maxX)
                let minY = roof.y + 5 - Int(support.minY), maxY = roof.y + d - 5 - Int(support.maxY)
                guard minX <= maxX, minY <= maxY else { continue }
                let px = min(max(target.x, minX), maxX), py = min(max(target.y, minY), maxY)
                let dx = px - target.x, dy = py - target.y
                let lowerBound = dx * dx + dy * dy
                guard lowerBound < bestDistance else { continue }
                if clear(envelope.offsetBy(dx: CGFloat(px), dy: CGFloat(py))) {
                    if lowerBound == 0 { return SIMD2(px, py) }
                    best = SIMD2(px, py)
                    bestDistance = lowerBound
                    continue
                }
                // A nearest free position either shares one coordinate with
                // the clamped preference or abuts a reservation on that axis.
                var xs = [px], ys = [py]
                for mount in mounts {
                    let other = mount.footprint
                    for x in [Int(other.minX - envelope.maxX) - 1, Int(other.maxX - envelope.minX) + 1]
                    where x >= minX && x <= maxX { xs.append(x) }
                    for y in [Int(other.minY - envelope.maxY) - 1, Int(other.maxY - envelope.minY) + 1]
                    where y >= minY && y <= maxY { ys.append(y) }
                }
                for x in xs {
                    let dx = x - target.x
                    for y in ys {
                        let dy = y - target.y, distance = dx * dx + dy * dy
                        guard distance < bestDistance,
                              clear(envelope.offsetBy(dx: CGFloat(x), dy: CGFloat(y))) else { continue }
                        best = SIMD2(x, y)
                        bestDistance = distance
                    }
                }
            }
            return best
        }
    }

    static func roofLayout(design: Design, building: BuildingSpec, activity: Activity,
                           era: CityRuntimeEra, telemetry: Bool) -> RoofLayout {
        let roof = design.top(building: building)
        let rise = design.rise(of: roof)
        let dressed = era >= .settling && activity.ruin == nil && activity.state != .unknown && activity.state != .building
        let crowned = dressed && era >= .thriving
        var layout = RoofLayout()
        func footprint(_ x: Int, _ y: Int) -> CGRect { CGRect(x: -x, y: -y, width: 2 * x, height: 2 * y) }
        func shifted(_ rectangle: CGRect, to point: SIMD3<Int>) -> CGRect {
            rectangle.offsetBy(dx: CGFloat(point.x), dy: CGFloat(point.y))
        }
        func fixed(_ kind: RoofLayout.Kind, around point: SIMD3<Int>, extent: CGRect) {
            _ = layout.reserve(kind, footprint: shifted(extent, to: point), point: point)
        }
        func mount(_ kind: RoofLayout.Kind, at target: SIMD2<Int>, extent: CGRect, support: CGRect? = nil, zBias: Int = 0,
                   absoluteZ: Int? = nil) {
            guard let p = layout.nearest(to: target, envelope: extent, support: support ?? extent,
                                         on: roof, crossWing: design.crossWing) else { return }
            let z = absoluteZ ?? (roof.z + design.roofSlope(atX: p.x, y: p.y, on: roof) + zBias)
            fixed(kind, around: SIMD3(p.x, p.y, z), extent: extent)
        }

        let crown = design.crown(on: roof)
        if design.cupola || design.turret {
            let radius = min(design.cupola ? 18 : 25, min(roof.w, roof.d) / 5)
            fixed(.tower, around: SIMD3(crown.x, crown.y, crown.foot), extent: footprint(radius + 8, radius + 8))
        } else if !design.pitched {
            let monitor = design.monitor(on: roof)
            _ = layout.reserve(.monitor, footprint: monitor.footprint.insetBy(dx: -8, dy: -8),
                               point: SIMD3(monitor.x, monitor.y, monitor.z))
        }
        if crowned {
            if crown.tower {
                layout.crown = crown
            } else {
                let point = SIMD3(crown.x, crown.y, crown.foot), extent = footprint(11, 11)
                if !layout.reserve(.crown, footprint: shifted(extent, to: point), point: point) {
                    mount(.crown, at: SIMD2(crown.x, crown.y), extent: extent, zBias: -4)
                }
                if let p = layout.point(for: .crown) {
                    layout.crown = Design.Crown(x: p.x, y: p.y, foot: p.z, top: p.z + 46, tower: false)
                }
            }
        }

        // Reserve the raised secondary gables as part of the architecture.
        // Slide them along the main eave when a tower occupies the first bay.
        func secondaryRoof(crossGable: Bool, offset: Int) {
            let alongX = design.ridgeAlongX, along = alongX ? roof.w : roof.d
            let width = crossGable ? min(56, max(26, along * 34 / 100)) : min(35, along / 4)
            let foot = roof.z + (design.mansard || design.gambrel ? rise / 2 : rise / 3)
            for bay in [offset, offset < 50 ? 69 : 29, 50, 85, 16] {
                let center = min(along - width / 2 - 4, max(width / 2 + 4, along * bay / 100))
                let cross = alongX ? roof.d : roof.w
                let start = crossGable ? cross / 2 : cross * 67 / 100
                let run = crossGable ? cross - start : cross * 24 / 100
                let z = crossGable ? roof.z : foot + 28
                let span = alongX
                    ? RoofSpan(x: roof.x + center - width / 2, y: roof.y + start, w: width, d: run, z: z)
                    : RoofSpan(x: roof.x + start, y: roof.y + center - width / 2, w: run, d: width, z: z)
                let margin: CGFloat = crossGable ? 9 : 8
                let kind: RoofLayout.Kind = crossGable ? .crossGable(span) : .dormer(span, 609 + offset)
                if layout.reserve(kind, footprint: span.footprint.insetBy(dx: -margin, dy: -margin),
                                  point: SIMD3(span.x, span.y, span.z)) { return }
            }
        }
        if design.pitched && !design.crossWing {
            let shortSide = min(roof.w, roof.d)
            let primary = design.turret ? 44 : 27
            let crossGabled = crowned && !design.mansard
            if crossGabled { secondaryRoof(crossGable: true, offset: primary) }
            if shortSide > 82 && (design.district != .hamlet || design.variants.isMultiple(of: 2)) {
                if !crossGabled { secondaryRoof(crossGable: false, offset: primary) }
                if (!design.masonry && shortSide > 142 && (design.gambrel || design.mansard))
                    || (crowned && design.mansard && shortSide > 100) {
                    secondaryRoof(crossGable: false, offset: 73)
                }
            }
        }

        let vent = design.chimney(on: roof)
        mount(.chimney, at: SIMD2(vent.x, vent.y), extent: footprint(10, 10), absoluteZ: vent.z)
        if telemetry {
            // Reserve sockets whether the corresponding job currently uses
            // them or not; live telemetry must never move the baked fixtures.
            func shoulder(_ x: Int, _ y: Int) -> SIMD2<Int> {
                let width = design.crossWing ? roof.frontWidth : roof.w
                return SIMD2(roof.x + width * x / 100, roof.y + roof.d * y / 100)
            }
            mount(.tank, at: shoulder(28, 77), extent: footprint(21, 15))
            mount(.pennant, at: shoulder(67, 84), extent: CGRect(x: -6, y: -10, width: 48, height: 24),
                  support: CGRect(x: -6, y: -5, width: 33, height: 10))
            mount(.beacon, at: shoulder(76, 23), extent: footprint(9, 9))
        }
        // Ownership energizes a reserved socket; it never relocates equipment.
        let lamp = design.ownerLamp(on: roof)
        mount(.ownerLamp, at: SIMD2(lamp.x, lamp.y), extent: footprint(12, 12), absoluteZ: lamp.z)

        func fixtureMount(_ kind: RoofLayout.Kind, _ dx: CGFloat, _ dy: CGFloat, _ rx: Int, _ ry: Int) {
            mount(kind, at: SIMD2(roof.x + roof.w / 2 + units(dx), roof.y + roof.d / 2 + units(dy)),
                  extent: footprint(rx, ry), zBias: -3)
        }
        var mastHeight: Int?
        for fixture in building.fixtures {
            switch fixture {
            case let .antennaMast(height): mastHeight = min(82, max(38, units(height)))
            case let .waterTower(x, y): fixtureMount(.cistern, x, y, 10, 9)
            case let .acUnit(x, y): fixtureMount(.cooler, x, y, 11, 10)
            case let .smokestack(x, y): fixtureMount(.smokestack, x, y, 10, 10)
            case let .radarDish(x, y): fixtureMount(.radar, x, y, 17, 17)
            }
        }
        if mastHeight == nil {
            if design.district == .metropolis { mastHeight = 49 + design.variants % 6 * 4 }
            else if dressed && era == .campus { mastHeight = 40 + design.variants % 4 * 3 }
        }
        if let mastHeight {
            let p = design.mastPoint(on: roof)
            mount(.mast(mastHeight), at: SIMD2(p.x, p.y), extent: footprint(15, 8), zBias: -2)
        }
        let count = design.coolerCount
        let campusCooler = dressed && era >= .campus && count < 2
        for index in 0..<(count + (campusCooler ? 1 : 0)) {
            let p = design.cooler(on: roof, index: index)
            mount(.cooler, at: SIMD2(p.x, p.y), extent: footprint(11, 10), zBias: -3)
        }
        return layout
    }

    static let radarPedestalHeight = 16

    /// A stepped concave reflector and feed horn, facing local +X. Only
    /// this head rotates; the building, roof socket and mast stay cached.
    static func radarHead() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-4, -3, -2, 7, 6, 5, iron, material: .metal)
        for y in stride(from: -12, to: 12, by: 3) {
            let lip = abs(y + 1)
            let x = -5 + lip * lip / 22
            let taper = lip / 4
            stack.box(x, y, 3 + taper, 3, 3, 15 - 2 * taper, 0x9cb2b7, material: .metal)
            stack.box(x + 2, y, 4 + taper, 1, 3, 13 - 2 * taper, 0xc6d3d0, material: .metal)
        }
        stack.box(-3, -1, 9, 12, 2, 2, iron, material: .metal)
        stack.box(8, -2, 8, 4, 4, 4, brass, material: .metal)
        return stack
    }

    static func worldBounds(plot: CityPlot, building: BuildingSpec) -> CityWorldBox {
        let at = origin(plot: plot, building: building)
        let height = min(building.h, CityRenderer.maxBuildingWorldHeight)
        return CityWorldBox(x: at.x - 0.40, y: at.y - 0.40, w: building.bw + 0.80,
                            d: building.bd + 1.55, z0: foundationZ, z1: foundationZ + height + 4.2)
    }

    /// The era layers a pavilion paints. Kickoff scaffolding and the
    /// thriving/citadel crown belong to the plot's host building only; the
    /// rest of the lot keeps the shared settling/campus dressing.
    static func layerEra(_ era: CityRuntimeEra, host: Bool) -> CityRuntimeEra {
        if host { return era }
        return era == .kickoff ? .idle : min(era, .campus)
    }

    /// Local scaffold geometry in texels; all heights are relative to the plot slab.
    struct Scaffold {
        /// Room for a work landing even on a shell that has only just broken ground.
        static let minimumHeight = 52
        let design: Design
        let height: Int
        let wantsLift: Bool

        var hasLift: Bool { wantsLift && liftWidth >= CityScale.humanShoulderTexels + 2 }

        var width: Int { design.scaffoldFace.alongX ? design.w : design.d }
        var left: Int { width / 9 }
        var middle: Int { width / 2 }
        var right: Int { width * 8 / 9 }
        let outer = 12
        let footingHeight = 4
        var span: Int { max(Self.minimumHeight, height) - footingHeight }
        var levels: Int { min(5, max(1, span / 58)) }
        var deckX: Int { left - 3 }
        var deckWidth: Int { (hasLift ? middle : right) + 3 - deckX }
        let deckY = 2
        var deckFront: Int { outer + 3 }
        var workDeckTop: Int { deckTop(levels) }
        var workerY: Int { deckY + CityScale.humanShoulderTexels / 2 }
        var lamp: SIMD3<Int> { SIMD3(middle + 1, outer + 3, workDeckTop + 11) }

        var liftWidth: Int { min(18, (right - middle - 3) & ~1) }
        var liftX: Int { (middle + 3 + right - liftWidth) / 2 }
        let liftDepth = CityScale.humanShoulderTexels + 2
        var hoistBeamBottom: Int { workDeckTop + CityVoxelProps.hoistHeadroom }

        func deckTop(_ level: Int) -> Int {
            footingHeight + span * level / levels - 2
        }

        func localPoint(_ u: Int, _ v: Int) -> SIMD2<Int> {
            switch design.scaffoldFace {
            case .front: SIMD2(u, design.d + v)
            case .right: SIMD2(design.w + v, u)
            case .back: SIMD2(u, -v)
            case .left: SIMD2(-v, u)
            }
        }

        func worldPoint(origin: CGPoint, _ u: Int, _ v: Int) -> CGPoint {
            let point = localPoint(u, v)
            return CGPoint(x: origin.x + CityScale.world(point.x), y: origin.y + CityScale.world(point.y))
        }

        func worldRect(origin: CGPoint, _ u: Int, _ v: Int, _ width: Int, _ depth: Int) -> CGRect {
            let a = worldPoint(origin: origin, u, v)
            let b = worldPoint(origin: origin, u + width, v + depth)
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
    }

    static func scaffold(for design: Design, state: State, height: Int, complete: Bool, era: CityRuntimeEra) -> Scaffold? {
        switch state {
        case .building:
            let workingHeight = complete ? (plinth + height) * 2 / 3 : height
            return Scaffold(design: design, height: max(plinth, workingHeight), wantsLift: true)
        case .free, .allocated:
            guard complete, era == .kickoff else { return nil }
            return Scaffold(design: design, height: plinth + (height - plinth) * 55 / 100, wantsLift: false)
        case .drained, .unknown:
            return nil
        }
    }

    static func visualBounds(at origin: CGPoint, design: Design, building: BuildingSpec,
                             height: Int, complete: Bool, scaffold: Bool, drained: Bool,
                             era: CityRuntimeEra = .idle, shellTop: Int? = nil) -> CGRect {
        let front = scaffold || era == .kickoff ? 41 : drained ? 36 : design.arcade ? 33 : 23
        let margin = scaffold ? 18 : 12
        let pallet = era == .kickoff ? design.kickoffPallet : nil
        let left = max(margin, pallet.map { 1 - $0.x } ?? 0)
        let rear = max(margin, pallet.map { 1 - $0.y } ?? 0)
        let right = max(margin + 4, pallet.map { $0.x + 15 - design.w } ?? 0)
        let bodyTop = shellTop ?? (complete
            ? design.maximumZ(on: design.top(building: building), fixtures: building.fixtures, era: era)
            : slab + height + 18)
        let crewTop = scaffold ? slab + max(Scaffold.minimumHeight, height) + CityScale.humanHeightTexels + 7 : 0
        let top = max(bodyTop, crewTop)
        return CityWorldBox(
            x: origin.x - CGFloat(left) / texels, y: origin.y - CGFloat(rear) / texels,
            w: CGFloat(design.w + left + right) / texels, d: CGFloat(design.d + rear + front) / texels,
            z0: foundationZ, z1: CGFloat(top) / texels
        ).projectedBounds
    }

    static func lights(_ design: Design, building: BuildingSpec, activity: Activity, night: Double,
                       era: CityRuntimeEra = .idle, layout planned: RoofLayout? = nil,
                       plan: BuildingPlan? = nil, complete: Bool = true) -> [CityPixelLight] {
        let light = CityWindowLight(darkness: night)
        guard light.isOn, activity.decay == .maintained, activity.ruin?.dark != true,
              activity.state != .drained, activity.state != .unknown else { return [] }
        let night = Float(light.amount)
        if activity.ruin == .quarantined {
            return activity.warning == 0 ? [] : [
                CityPixelLight(position: design.doorLamp, color: gold, radius: 68,
                               intensity: night * Float(activity.warning) * 0.07)
            ]
        }
        var lights = [CityPixelLight(position: design.doorLamp, color: activity.isStalled ? 0x91aab8 : gold, radius: 116,
                                     intensity: night * (activity.isStalled ? 0.12 : activity.state == .allocated ? 0.60 : 0.40))]
        plan?.appendLights(to: &lights, emission: activity.emission)
        if complete && (activity.owner || era == .citadel) {
            let layout = planned ?? roofLayout(design: design, building: building, activity: activity, era: era, telemetry: false)
            if activity.owner, let point = layout.point(for: .ownerLamp) {
                lights.append(CityPixelLight(position: SIMD3(Float(point.x), Float(point.y), Float(point.z)), color: 0xffb43b,
                                             radius: 110, intensity: night * 0.78))
            }
            if era == .citadel, let crown = layout.crown {
                let top = design.spireTop(on: design.top(building: building), crown: crown)
                lights.append(CityPixelLight(position: SIMD3(Float(crown.x), Float(crown.y), Float(top - 8)), color: beaconGold,
                                             radius: 170, intensity: night * 0.95))
            }
        }
        return lights
    }

    static func collapseTop(height: Int, stage: AbandonmentStage) -> Int {
        CityVoxelRuins.shellTop(bottom: slab + plinth, eave: slab + height, stage: stage)
    }

    static func collapse(design: Design, height: Int) -> CityVoxelRuins.Collapse {
        let wing = design.wing
        let frontage = RoofSpan(x: wing.x, y: wing.y, w: design.crossWing ? wing.frontWidth : wing.w,
                                d: wing.d, z: slab + height)
        return CityVoxelRuins.Collapse(span: frontage, bottom: slab + plinth, seed: design.seed,
                                     entrance: design.doorX, entranceWidth: design.doorW)
    }

    static func warningVent(design: Design, building: BuildingSpec, height: Int, complete: Bool,
                            layout: RoofLayout?) -> SIMD3<Int> {
        let roof = complete ? design.top(building: building) : stalledRoof(design, building: building, height: height)
        let vent = design.chimney(on: roof)
        if complete { return layout?.point(for: .chimney) ?? vent }
        return SIMD3(vent.x, vent.y, roof.z + design.roofSlope(atX: vent.x, y: vent.y, on: roof) + 13)
    }

    static func stalledRoof(_ design: Design, building: BuildingSpec, height: Int) -> RoofSpan {
        let inset = building.tiers.last {
            Int((CGFloat(design.height) * $0.f1).rounded()) <= height
        }?.inset ?? 0
        return design.tier(inset: inset, z: slab + max(plinth + 4, height))
    }

    enum Layer { case combined, shell, fittings }

    static func stack(design: Design, building: BuildingSpec, activity: Activity, height: Int, complete: Bool,
                      era: CityRuntimeEra = .idle, layout planned: RoofLayout? = nil,
                      masonry: Masonry? = nil, layer: Layer = .combined) -> CityVoxelStack {
        let ruin = activity.ruin, decay = activity.decay
        let healthy = ruin == nil && decay == .maintained
        let scaffold = healthy
            ? scaffold(for: design, state: activity.state, height: height, complete: complete, era: era) : nil
        var painter = Painter(design: design, activity: activity, era: complete && healthy && layer != .shell ? era : .idle,
                              scaffoldFace: layer == .shell ? nil : scaffold?.design.scaffoldFace)
        if decay == .reclaimed {
            if layer != .fittings {
                CityVoxelRuins.footings(&painter.stack, x: 0, y: 0, w: design.w, d: design.d,
                                      z: slab, unit: 3, seed: design.seed)
            }
            return painter.stack
        }
        if layer != .fittings { painter.foundation() }
        if ruin == .collapsed || decay == .derelict {
            let main = collapse(design: design, height: height)
            main.dress(&painter.stack, stage: decay)
            if design.crossWing {
                let wing = design.wing
                let rear = RoofSpan(x: wing.frontWidth, y: wing.y, w: wing.w - wing.frontWidth,
                                    d: wing.rearDepth, z: slab + height * 3 / 4)
                CityVoxelRuins.Collapse(span: rear, bottom: slab + plinth, seed: design.seed ^ 0x9E37_79B9)
                    .dress(&painter.stack, details: false, stage: decay)
            }
            return painter.stack
        }
        if !complete && activity.state == .building && healthy {
            painter.risingShell(height: height)
            if let scaffold { painter.scaffold(scaffold) }
            return painter.stack
        }

        let roof = design.top(building: building)
        var rootWall: RoofSpan?
        if layer != .fittings {
            let model = masonry ?? Masonry(design: design, building: building, height: height, complete: complete)
            if decay != .maintained { rootWall = model.tiers.first?.halls.first?.span }
            for (index, tier) in model.tiers.enumerated() {
                painter.storey(tier, inventory: model.inventory)
                if index + 1 < model.tiers.count { painter.terrace(tier.span, depth: 4 + index) }
            }
            if !complete {
                let cap = stalledRoof(design, building: building, height: height)
                painter.entry()
                painter.temporaryRoof(cap)
                if let ruin { painter.finishRuin(ruin, roof: cap) }
                else if decay != .maintained { painter.silentChimney(cap) }
                painter.weather(cap, rootWall: rootWall)
                return painter.stack
            }
            painter.roof(roof)
            if layer == .shell {
                painter.weather(roof, rootWall: rootWall)
                return painter.stack
            }
        }
        let layout = planned ?? roofLayout(design: design, building: building, activity: activity, era: era, telemetry: false)
        painter.entry()
        painter.secondaryRoofs(roof, layout: layout)
        if let ruin, ruin.dark {
            painter.finishRuin(ruin, roof: roof)
        } else if decay != .maintained {
            painter.silentChimney(roof)
        } else {
            painter.equipment(roof, layout: layout)
            painter.eraLayers(roof, crown: layout.crown)
            if activity.state == .building { painter.barrier() }
        }
        if let scaffold { painter.scaffold(scaffold) }
        painter.weather(roof, rootWall: rootWall)
        return painter.stack
    }

    static func units(_ world: CGFloat) -> Int { CityScale.texels(world) }

    private static func mix(_ a: UInt32, _ b: UInt32, _ n: Int, _ d: Int = 100) -> UInt32 {
        func channel(_ shift: Int) -> UInt32 {
            let x = Int((a >> shift) & 255), y = Int((b >> shift) & 255)
            return UInt32(clamping: x + (y - x) * n / d)
        }
        return channel(16) << 16 | channel(8) << 8 | channel(0)
    }

    private struct Painter {
        let design: Design
        let activity: Activity
        /// Runtime era layers this pavilion paints (see `layerEra`).
        let era: CityRuntimeEra
        let scaffoldFace: ScaffoldFace?
        var stack = CityVoxelStack(baseZ: slab)

        /// Thriving plots dress every window box and centre balcony in planters.
        private var lush: Bool { era >= .thriving && !drained && !unknown }

        private var w: Int { design.w }
        private var d: Int { design.d }
        private var variant: Int { design.variants }
        private var drained: Bool { activity.ruin?.dark == true }
        private var unknown: Bool { activity.state == .unknown }
        private var wall: UInt32 {
            if unknown { return mix(design.facade, 0xa5afb7, 76) }
            if drained { return mix(design.facade, 0x64666a, 56) }
            if activity.ruin == .quarantined { return mix(design.facade, 0xB6A490, 22) }
            return mix(design.facade, 0xf4b76f, 4)
        }
        private static let roofPigments: [UInt32] = [0x40516b, 0x40516b, 0x647862, 0x46756f, 0xa35740, 0x715762, 0x985e44, 0x495460]
        private var slate: UInt32 {
            let pigment = Self.roofPigments[Int((design.seed >> 16) % 8)]
            if drained { return mix(pigment, 0x353641, 53) }
            return unknown ? mix(pigment, 0x8d9ba6, 52) : pigment
        }

        private func hash(_ index: Int) -> Double { CityRandom.hashFraction(Int(design.seed), index) }

        private mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
                                  _ color: UInt32, _ material: CityVoxelMaterial = .matte,
                                  emission: UInt8 = 0, group: UInt16 = 0, normal: SIMD3<Float>? = nil, ao: UInt8 = 0) {
            stack.box(x, y, z, w, d, h, color, material: material,
                      emission: drained || activity.decay != .maintained ? 0 : emission,
                      emissionGroup: group, normal: normal, ao: ao)
        }

        /// Paints a small solid on one of the two street-facing façades.
        private mutating func face(_ span: RoofSpan, side: Bool, along: Int, at z: Int, width: Int, height: Int,
                                   offset: Int = 0, depth: Int = 2, _ color: UInt32,
                                   _ material: CityVoxelMaterial = .wood, emission: UInt8 = 0, group: UInt16 = 0, ao: UInt8 = 0) {
            let p = span.facade(side, along: along, out: offset, width: width, depth: depth)
            box(p.x, p.y, z, p.w, p.d, height, color, material, emission: emission, group: group, ao: ao)
        }

        mutating func foundation() {
            let block = drained ? 0x807976 : stone
            box(-4, -4, slab, w + 8, d + 8, 4, 0x666168, .stone, ao: 70)
            box(-2, -2, slab + 4, w + 4, d + 4, plinth - 4, block, .stone)
            let span = RoofSpan(x: -2, y: -2, w: w + 4, d: d + 4, z: slab + plinth)
            for side in [false, true] {
                let length = side ? span.d : span.w
                for course in 0..<2 {
                    face(span, side: side, along: 2, at: slab + 5 + course * 5, width: length - 4, height: 1, 0x6f6c66, .stone)
                    for start in stride(from: 10 + course * 8, to: length - 5, by: 21) {
                        let brightness = Int(hash(start + course * 177) * 27)
                        face(span, side: side, along: start, at: slab + 6 + course * 5,
                             width: 13, height: 3, mix(block, paper, brightness), .stone)
                    }
                }
            }
            box(-4, -4, span.z - 2, w + 8, d + 8, 4, mix(block, paper, 30), .stone)
        }

        mutating func finishRuin(_ tier: RuinTier, roof: RoofSpan) {
            silentChimney(roof)
            guard tier == .abandoned else { return }
            let frontWidth = design.crossWing ? design.wing.frontWidth : w
            for index in 0..<3 {
                let x = max(0, frontWidth - 24 - index * min(24, frontWidth / 3))
                let y = d + 4 + index % 2 * 7
                let seed = design.seed &+ UInt32(index) &* 0x9e37_79b9
                CityVoxelRuins.rubbleChip(&stack, x: x, y: y, z: slab, seed: seed)
            }
        }

        mutating func weather(_ roof: RoofSpan, rootWall: RoofSpan?) {
            guard activity.decay == .weathered || activity.decay == .overgrown else { return }
            CityVoxelRuins.weather(&stack, span: roof, roofTop: design.roofPeak(on: roof).z + 35,
                                  bottom: slab, stage: activity.decay, seed: design.seed, rootWall: rootWall)
        }

        mutating func silentChimney(_ roof: RoofSpan) {
            let vent = design.chimney(on: roof)
            let base = roof.z + design.roofSlope(atX: vent.x, y: vent.y, on: roof) - 3
            box(vent.x - 7, vent.y - 7, base, 14, 14, 11, 0x79574e, .stone)
            box(vent.x - 7, vent.y - 7, base + 11, 14, 4, 5, 0x85685d, .stone)
            box(vent.x - 7, vent.y - 3, base + 11, 4, 8, 3, 0x58505a, .stone)
            if activity.decay != .maintained {
                CityVoxelRuins.crackChimney(&stack, x: vent.x - 7, y: vent.y - 7, w: 14, d: 14, top: base + 16)
            }
        }

        mutating func storey(_ tier: Masonry.FloorPlan, inventory: MasonryInventory) {
            for hall in tier.halls { self.hall(hall, inventory: inventory) }
            if design.arcade, tier.halls.count == 2 {
                let span = tier.span, deck = tier.halls[1].bottom
                colonnade(span, side: true, start: 5, length: span.d - 10, floor: tier.bottom, deck: deck, offset: -8)
                box(span.w - 31, 0, deck - 4, 33, span.d, 5, mix(stone, paper, 47), .stone)
            }
        }

        private mutating func hall(_ hall: Masonry.Hall, inventory: MasonryInventory) {
            let shape = hall.shape, span = hall.span, bottom = hall.bottom, index = hall.shape.index
            let height = span.z - bottom
            guard height > 3 else { return }
            let upper = index > 0
            let plaster = mix(wall, paper, index * (drained ? 4 : 11))
            box(span.x, span.y, bottom, span.w, span.d, height, plaster, .stone)
            let lightBeam = mix(timber, 0xb98960, 21 + variant * 4)
            let frameWidth = design.district == .hamlet ? 7 : 5
            let rows = shape.rows
            let masonry = design.masonry
            for side in [false, true] {
                let start = side ? shape.sideStart : 0
                let span = RoofSpan(x: span.x, y: span.y + start, w: span.w, d: span.d - start, z: span.z)
                let length = side ? span.d : span.w
                let bays = side ? shape.side.count : shape.front.count
                for rail in 0...rows.count {
                    let level = min(span.z - 4, bottom + rows.bay * rail)
                    let railTone = masonry ? mix(plaster, stone, 45) : lightBeam
                    face(span, side: side, along: 0, at: level, width: length, height: 4, depth: 4, railTone, masonry ? .stone : .wood)
                    face(span, side: side, along: 0, at: level + 3, width: length, height: 1, depth: 5,
                         mix(railTone, paper, 30), masonry ? .stone : .wood)
                }
                for bay in 0...bays {
                    let pos = min(length - frameWidth, length * bay / bays)
                    let post = masonry && bay != 0 && bay != bays ? mix(plaster, stone, 38) : lightBeam
                    face(span, side: side, along: pos, at: bottom, width: frameWidth, height: height,
                         depth: 5, post, masonry && bay != 0 && bay != bays ? .stone : .wood)
                    if design.district == .hamlet || design.district == .town {
                        for z in stride(from: bottom + 5, to: span.z - 3, by: 19) {
                            if hash(z &+ pos &+ index * 133) < 0.52 {
                                face(span, side: side, along: pos + 1, at: z, width: 1, height: 8, offset: 5, depth: 1, timber)
                            }
                        }
                    }
                }
                for i in (side ? hall.side : hall.front) {
                    let opening = inventory.openings[i]
                    let p = opening.position, width = opening.width
                    let center = side ? p.y - span.y : p.x - span.x
                    let sill = p.z - opening.height / 2
                    let seq = 1013 * index + (side ? 397 : 0) + i
                    glazing(span, side: side, along: center - width / 2, at: sill, width: width, height: opening.height,
                            sequence: seq, plaster: plaster, group: opening.group)
                    if !side && scaffoldFace != .front && (upper || p.z > bottom + rows.center(0))
                        && width >= 22 && !design.arcade && !drained && bays - 1 - opening.bay.x == bays / 2
                        && (lush || hash(seq + 42) < 0.50) {
                        balcony(x: span.x + center - width / 2 - 5, y: span.y + span.d,
                                z: sill - 5, width: width + 10, depth: 21)
                    }
                }
                if let tier = activity.ruin {
                    CityVoxelRuins.wall(&stack, span: span, bottom: bottom, side: side,
                                       seed: design.seed &+ UInt32(index * 43 + (side ? 13 : 0)), tier: tier)
                }
                let fleckCount = min(48, height * length / (masonry ? 550 : 850))
                for index in 0..<fleckCount {
                    let position = Int(hash(index * 7 + (side ? 159 : 0)) * Double(max(1, length - 12)))
                    let z = bottom + Int(hash(index * 13 + 401) * Double(max(1, height - 5)))
                    let shade = hash(index * 23 + 835) < 0.5 ? mix(plaster, ink, 8) : mix(plaster, paper, 34)
                    face(span, side: side, along: position, at: z, width: 3 + index % 8, height: 1 + index % 2,
                         depth: 1, shade, .stone)
                }
            }
        }

        private mutating func glazing(_ span: RoofSpan, side: Bool, along x: Int, at z: Int, width: Int, height: Int,
                                      sequence: Int, plaster: UInt32, dormer: Bool = false, group: UInt16 = 0) {
            if drained || activity.decay == .overgrown && sequence % 5 != 0 {
                CityVoxelRuins.window(&stack, span: span, side: side, x: x, z: z, width: width,
                                      height: height, sequence: sequence)
                return
            }
            let casing = mix(timber, paper, unknown ? 39 : 15)
            let reflective: UInt32 = unknown ? 0x99a8ae : side ? 0x4d697e : 0x607f91
            face(span, side: side, along: x - 2, at: z - 2, width: width + 4, height: height + 5, depth: 2, ink, ao: 75)
            face(span, side: side, along: x + 1, at: z + 1, width: width - 2, height: height - 2, offset: 2, depth: 1,
                 reflective, .glass, emission: group == 0 ? 0 : 150, group: group, ao: 34)
            if group != 0 {
                face(span, side: side, along: x + 1, at: z + height * 2 / 3, width: width - 2,
                     height: height / 3 - 1, offset: 3, depth: 1, reflective, .glass, emission: 128, group: group)
                face(span, side: side, along: x + 2, at: z + 2, width: width - 4,
                     height: max(2, height / 6), offset: 3, depth: 1, reflective, .glass, emission: 179, group: group)
            }
            let lintel = mix(plaster, paper, 30)
            face(span, side: side, along: x - 4, at: z + height, width: width + 8, height: 4, depth: 6, lintel, .stone)
            face(span, side: side, along: x - 5, at: z - 3, width: width + 10, height: 4, depth: 8, lintel, .stone)
            for jamb in [x, x + width - 2, x + width / 2 - 1] {
                face(span, side: side, along: jamb, at: z, width: 2, height: height, depth: 5, casing)
            }
            face(span, side: side, along: x + 2, at: z + height * 63 / 100, width: width - 4, height: 2, depth: 5, casing)
            if !unknown && width > 14 {
                face(span, side: side, along: x + 4, at: z + height / 2 + 1, width: 3, height: max(2, height / 5 - 1),
                     offset: 3, depth: 1, 0x89a5ae, .glass)
            }
            if !dormer && scaffoldFace != (side ? .right : .front) && !unknown
                && width > 19 && (lush || hash(sequence + 131) < 0.31) {
                face(span, side: side, along: x - 2, at: z - 6, width: width + 4, height: 6,
                     offset: 7, depth: 7, 0x9b583c)
                face(span, side: side, along: x - 3, at: z - 2, width: width + 6, height: 2,
                     offset: 7, depth: 8, 0xdd9960)
                for branch in stride(from: 0, to: width - 2, by: 5) {
                    let leaf = Int(hash(sequence + branch + 46) * 5)
                    face(span, side: side, along: x + branch - 1, at: z - 2, width: 6, height: 4 + leaf,
                         offset: 8, depth: 6, leaf < 2 ? 0x487354 : 0x77984e, .foliage)
                    if leaf > 1 {
                        face(span, side: side, along: x + branch, at: z + leaf, width: 3, height: 3,
                             offset: 13, depth: 2, variant % 2 == 0 ? 0xf68461 : 0xffce62, .foliage)
                    }
                }
            }
            if !dormer && design.district == .hamlet && width > 15 && sequence.isMultiple(of: 2) {
                for shutter in [x - 8, x + width + 3] {
                    face(span, side: side, along: shutter, at: z + 1, width: 5, height: height - 1, depth: 4, 0x507464)
                }
            }
        }

        mutating func terrace(_ span: RoofSpan, depth: Int) {
            if design.crossWing {
                ledge(RoofSpan(x: span.x, y: span.y, w: span.w, d: span.rearDepth, z: span.z), depth: depth)
                ledge(RoofSpan(x: span.x, y: span.y + span.rearDepth, w: span.frontWidth,
                               d: span.d - span.rearDepth, z: span.z), depth: depth)
            } else {
                ledge(span, depth: depth)
            }
            if variant == 6 || variant == 9 {
                railing(x: span.x + 3, y: span.y + span.d - 3, z: span.z + 2, width: span.w - 6)
            }
        }

        private mutating func railing(x: Int, y: Int, z: Int, width: Int) {
            let wrought = variant.isMultiple(of: 2)
            let frame = wrought ? ink : timber
            let material: CityVoxelMaterial = wrought ? .metal : .wood
            let spacing = wrought ? 7 : 10
            for u in stride(from: 2, to: width - 3, by: spacing) {
                box(x + u, y, z, wrought ? 2 : 3, 3, 13, frame, material)
                if !wrought { box(x + u - 1, y - 1, z + 5, 5, 5, 4, mix(timber, brass, 40), .wood) }
            }
            box(x, y - 1, z + 12, width, 5, 3, wrought ? brass : 0xae7248, material)
            for u in [0, width - 4] {
                box(x + u, y - 1, z, 4, 5, 16, frame, material)
                box(x + u - 1, y - 2, z + 16, 6, 7, 2, brass, .metal)
            }
        }

        private mutating func balcony(x: Int, y: Int, z: Int, width: Int, depth: Int) {
            box(x - 2, y, z - 3, width + 4, depth, 5, mix(stone, paper, 54), .stone)
            box(x, y, z + 2, width, depth, 2, 0x986046, .wood)
            railing(x: x, y: y + depth - 4, z: z + 4, width: width)
            for u in [x, x + width - 4] {
                box(u, y, z + 16, 4, depth - 3, 3, brass, .metal)
                for v in stride(from: 4, to: depth - 5, by: 7) {
                    box(u, y + v, z + 4, 3, 3, 12, timber, .wood)
                }
            }
            guard lush else { return }
            // Terracotta planters peek over the rail, each with a bloom.
            for (n, u) in stride(from: x + 6, to: x + width - 10, by: 12).enumerated() {
                box(u, y + depth - 11, z + 4, 9, 6, 8, 0x9b583c)
                box(u - 1, y + depth - 12, z + 11, 11, 8, 2, 0xc77a4c)
                box(u, y + depth - 11, z + 13, 9, 6, 5, n % 2 == 0 ? 0x487354 : 0x5f8a4e, .foliage)
                box(u + 3, y + depth - 7, z + 17, 3, 3, 2, n % 2 == 0 ? 0xf68461 : 0xffce62, .foliage)
            }
        }

        /// A run of open arches, with stepped voussoirs and a proud keystone.
        private mutating func colonnade(_ span: RoofSpan, side: Bool, start: Int, length: Int,
                                         floor: Int, deck: Int, offset: Int) {
            let count = side ? max(1, length / 48) : 3
            let limestone = mix(stone, paper, 68)
            let spring = deck - 19
            for i in 0...count {
                let p = start + length * i / count
                face(span, side: side, along: p - 4, at: floor, width: 8, height: spring - floor,
                     offset: offset, depth: 9, limestone, .stone)
                for level in [floor, spring - 5] {
                    face(span, side: side, along: p - 6, at: level, width: 12, height: 6,
                         offset: offset - 2, depth: 13, mix(stone, paper, 42), .stone)
                }
                guard i < count else { break }
                let width = start + length * (i + 1) / count - p
                for step in 0..<6 {
                    let open = Int(Double(width / 2 - 4) * (1 - Double(step * step) / 36).squareRoot())
                    let lip = width / 2 - open
                    for edge in [p, p + width - lip] {
                        face(span, side: side, along: edge, at: spring + step * 3, width: lip, height: 3,
                             offset: offset, depth: 9, step == 3 ? mix(stone, paper, 50) : limestone, .stone)
                    }
                }
                face(span, side: side, along: p, at: deck - 5, width: width, height: 5,
                     offset: offset, depth: 9, limestone, .stone)
                face(span, side: side, along: p + width / 2 - 4, at: deck - 8, width: 8, height: 8,
                     offset: offset - 1, depth: 12, paper, .stone)
            }
        }

        mutating func ledge(_ roof: RoofSpan, depth: Int) {
            box(roof.x - depth, roof.y - depth, roof.z - 4, roof.w + 2 * depth, roof.d + 2 * depth, 6,
                mix(slate, paper, 28), .stone, ao: 24)
            box(roof.x - depth - 2, roof.y - depth - 2, roof.z, roof.w + 2 * depth + 4, roof.d + 2 * depth + 4, 2,
                mix(slate, paper, 50), .stone)
        }

        mutating func entry() {
            let x = design.doorX - design.doorW / 2, width = design.doorW
            let z = slab + plinth, h = design.doorH
            if !unknown && !drained {
                box(design.diodeX - 4, d, design.diodeZ - 4, 9, 8, 8, iron, .metal)
                box(design.diodeX - 3, d + 8, design.diodeZ - 2, 6, 1, 4, ink, .glass)
            }
            if drained {
                glazing(design.wing, side: false, along: x, at: z, width: width, height: h, sequence: 993, plaster: wall)
                return
            }
            box(x - 4, d, z - 1, width + 8, 5, h + 8, timber, .wood)
            let door: UInt32 = unknown ? 0x899798 : activity.state == .building ? 0x78634a : 0x3d5e54
            box(x + doorLeafInset, d + 5, z + 1, design.doorClearWidth, 3, h, door, .wood,
                group: RoomEmissionMask.door, ao: 44)
            for u in stride(from: 6, to: width - doorLeafInset, by: 6) {
                box(x + u, d + 8, z + 3, 1, 1, h - 5, mix(door, ink, 40), .wood)
            }
            box(x + width / 2 - 1, d + 8, z + h / 2 - 2, 3, 4, 3, brass, .metal)
            box(x - 7, d, slab, width + 14, 16, 3, stone, .stone)
            box(x - 5, d, slab + 3, width + 10, 11, 4, mix(stone, paper, 24), .stone)
            box(x - 4, d, slab + 7, width + 8, 7, 5, mix(stone, paper, 36), .stone)

            if !unknown {
                let p = design.doorLamp
                lantern(x: Int(p.x), y: Int(p.y), z: Int(p.z), wide: false)
            }
            guard scaffoldFace != .front else { return }
            if design.arcade {
                let deck = z + h + 11
                let radius = min(69, design.doorX - 8, w - design.doorX - 8)
                let left = design.doorX - radius
                colonnade(design.wing, side: false, start: left, length: radius * 2,
                           floor: slab, deck: deck, offset: 20)
                balcony(x: left - 5, y: d, z: deck + 2, width: radius * 2 + 10, depth: 32)
                return
            }
            awning(x: x - 7, z: z + h + 7, width: width + 14)
            if design.district == .hamlet || design.district == .town {
                // Carved diagonal braces on either side of the porch.
                for step in 0..<6 {
                    box(x - 7 - step * 2, d + 2, z + h - step * 2, 3, 4, 3, timber, .wood)
                    box(x + width + 4 + step * 2, d + 2, z + h - step * 2, 3, 4, 3, timber, .wood)
                }
            }
        }

        private mutating func awning(x: Int, z: Int, width: Int) {
            let accent: UInt32 = [0xb14d39, 0x40776c, 0x526e93][variant % 3]
            let neutral: UInt32 = unknown ? 0xb5b9ad : 0xe8d2aa
            let span = design.district == .metropolis ? 14 : 19
            box(x, d, z - 2, width, span, 2, timber, .wood)
            for stripe in stride(from: 0, to: width, by: 7) {
                let pigment = stripe % 14 == 0 && !unknown ? accent : neutral
                let strip = min(7, width - stripe)
                for run in stride(from: 0, to: span, by: 4) {
                    box(x + stripe, d + run, z + (span - run) / 3, strip, min(4, span - run), 2, pigment)
                }
                box(x + stripe, d + span, z - stripe % 2, strip, 1, 4, mix(pigment, ink, 12))
            }
        }

        private mutating func lantern(x: Int, y: Int, z: Int, wide: Bool) {
            let glass: UInt32 = 0x8395a2
            if wide {
                square(x, y, z - 12, radius: 11, height: 4, timber, .wood)
                square(x, y, z - 8, radius: 10, height: 2, 0xe8a644, .metal)
                box(x - 7, y - 7, z - 6, 14, 14, 15, glass, .glass, emission: 242, group: RoomEmissionMask.ownerLamp)
                cornerPosts(x, y, z - 6, inset: 9, size: 3, height: 15, brass, .metal)
                for step in 0..<4 {
                    square(x, y, z + 9 + step * 2, radius: 12 - step * 3, height: 2, step == 0 ? 0x805133 : 0xe3a241, .metal)
                }
            } else {
                square(x, y, z - 6, radius: 4, height: 3, iron, .metal)
                box(x - 3, y - 3, z - 3, 6, 6, 8, glass, .glass, emission: 215, group: RoomEmissionMask.lantern)
                square(x, y, z + 5, radius: 5, height: 3, timber, .wood)
                for u in [-4, 3] { box(x + u, y + 3, z - 3, 1, 1, 8, iron, .metal) }
                square(x, y, z + 8, radius: 1, height: 3, brass, .metal)
            }
        }

        private mutating func cornerPosts(_ x: Int, _ y: Int, _ z: Int, inset: Int, size: Int, height: Int,
                                          _ color: UInt32, _ material: CityVoxelMaterial) {
            for u in [-inset, inset - size] {
                for v in [-inset, inset - size] { box(x + u, y + v, z, size, size, height, color, material) }
            }
        }

        private mutating func square(_ x: Int, _ y: Int, _ z: Int, radius: Int, height: Int,
                                     _ color: UInt32, _ material: CityVoxelMaterial) {
            box(x - radius, y - radius, z, radius * 2, radius * 2, height, color, material)
        }

        mutating func roof(_ span: RoofSpan) {
            let rise = design.rise(of: span)
            if !design.pitched {
                ledge(span, depth: 8)
                box(span.x + 4, span.y + 4, span.z + 2, span.w - 8, span.d - 8, 4, slate, .slate)
                for n in stride(from: 5, to: span.w - 4, by: 14) {
                    box(span.x + n, span.y + 5, span.z + 6, 1, span.d - 10, 1, mix(slate, paper, 19), .slate)
                }
                box(span.x - 1, span.y + span.d - 5, span.z + 2, span.w + 2, 5, rise, mix(slate, paper, 24), .stone)
                box(span.x + span.w - 5, span.y - 1, span.z + 2, 5, span.d + 2, rise, mix(slate, paper, 19), .stone)
                // A small offset monitor roof breaks the parapet's flat skyline.
                let monitor = design.monitor(on: span)
                box(monitor.x, monitor.y, span.z + 4, monitor.w, monitor.d, 15, wall, .stone)
                glazing(monitor, side: false, along: 7, at: span.z + 6, width: monitor.w - 14, height: 10,
                        sequence: 732, plaster: wall, dormer: true)
                gable(monitor, alongX: true, rise: 15, overhang: 4, textured: false)
                return
            }
            if design.crossWing {
                let rear = RoofSpan(x: span.x, y: span.y, w: span.w, d: span.rearDepth, z: span.z)
                let front = RoofSpan(x: span.x, y: span.y + rear.d / 2, w: span.frontWidth,
                                     d: span.d - rear.d / 2, z: span.z)
                gable(rear, alongX: true, rise: rise, overhang: 9, textured: true)
                gable(front, alongX: false, rise: rise, overhang: 9, textured: true)
                if front.w > 80 && rise >= 29 {
                    glazing(front, side: false, along: front.w / 2 - 11, at: front.z + 2, width: 22, height: 17,
                            sequence: 610, plaster: wall, dormer: true)
                }
                return
            }
            if design.mansard {
                mansard(span, rise: rise)
            } else {
                gable(span, alongX: design.ridgeAlongX, rise: rise, overhang: 10, textured: true)
            }
            if design.clock { dial(span, rise: rise) }
            if design.cupola || design.turret { tower(span, rise: rise) }
        }

        mutating func secondaryRoofs(_ span: RoofSpan, layout: RoofLayout) {
            let rise = design.rise(of: span)
            for mount in layout.mounts {
                switch mount.kind {
                case let .dormer(secondary, sequence): dormer(secondary, eave: span.z, sequence: sequence)
                case let .crossGable(secondary): crossGable(secondary, rise: rise)
                default: break
                }
            }
        }

        /// A street-facing gable wing crossing the main ridge, with its own
        /// slate courses, verge boards and a gable window.
        private mutating func crossGable(_ span: RoofSpan, rise: Int) {
            let width = design.ridgeAlongX ? span.w : span.d
            let peak = min(rise, max(14, width * 55 / 100))
            gable(span, alongX: !design.ridgeAlongX, rise: peak, overhang: 6, textured: true)
            let windowHeight = min(18, peak - 6)
            guard windowHeight >= 8 else { return }
            glazing(span, side: !design.ridgeAlongX, along: width / 2 - 7, at: span.z + 3, width: 14,
                    height: windowHeight, sequence: 0, plaster: wall, dormer: true)
        }

        /// Each course is an open rectangular ring. The narrow steep skirt
        /// folds at the copper belt into a shallow, four-sided upper roof.
        private mutating func mansard(_ roof: RoofSpan, rise: Int) {
            let run = min(roof.w, roof.d)
            let half = run / 2
            let knee = half / 3
            let flashing = mix(slate, 0x99c4ac, 61)
            ledge(roof, depth: 7)
            var edge = 0
            while edge < half {
                let next = min(half, edge + (edge < knee ? 4 : 7))
                let low = design.profile(edge, run: run, peak: rise)
                let high = design.profile(next, run: run, peak: rise)
                let band = next - edge
                let x = roof.x + edge, y = roof.y + edge
                let w = roof.w - 2 * edge, d = roof.d - 2 * edge
                let h = high - low + 6, z = roof.z + low
                let belt = edge < knee && next >= knee
                let shade = belt ? flashing : mix(slate, paper, edge.isMultiple(of: 8) ? 12 : 3)
                let slope = Float(high - low) / Float(band)
                for sign in [-1, 1] {
                    let u = sign < 0 ? x : x + w - band
                    let v = sign < 0 ? y : y + d - band
                    let bend = Float(sign) * slope
                    box(x, v, z, w, band, h, shade, .slate, normal: SIMD3(0, bend, 1))
                    box(u, y + band, z, band, d - 2 * band, h, shade, .slate, normal: SIMD3(bend, 0, 1))
                    box(u, v, z + h - 1, band, band, 3, flashing, .metal)
                }
                if !belt {
                    for u in stride(from: x + band + edge % 11, to: x + w - band, by: 15) {
                        box(u, y + d - band, z + h, min(8, x + w - u), 2, 1, mix(shade, paper, 16), .slate)
                    }
                }
                edge = next
            }
            box(roof.x + half - 2, roof.y + half - 2, roof.z + rise + 4,
                roof.w - 2 * half + 4, roof.d - 2 * half + 4, 5, flashing, .metal)
        }

        private mutating func dial(_ span: RoofSpan, rise: Int) {
            let x = span.x + span.w / 2, y = span.y + span.d
            let z = span.z + rise * 40 / 100
            let r = min(22, rise / 3, span.w / 5)
            for v in -r...r {
                let half = Int(Double(r * r - v * v).squareRoot())
                box(x - half, y, z + v, half * 2 + 1, 6, 1, brass, .metal)
                if abs(v) <= r - 3 {
                    let inside = Int(Double((r - 3) * (r - 3) - v * v).squareRoot())
                    box(x - inside, y + 6, z + v, inside * 2 + 1, 1, 1, paper, .glass)
                }
            }
            for sign in [-1, 1] {
                box(x - 1, y + 7, z + sign * (r - 5) - 1, 3, 1, 3, timber)
                box(x + sign * (r - 5) - 1, y + 7, z - 1, 3, 1, 3, timber)
            }
            for step in 0...r / 2 {
                box(x + step, y + 7, z + step, 2, 2, 2, ink, .metal)
                box(x - step, y + 7, z + step / 2, 2, 2, 2, ink, .metal)
            }
            box(x - 2, y + 8, z - 2, 5, 2, 5, brass, .metal)
        }

        private mutating func tower(_ span: RoofSpan, rise: Int) {
            let bell = design.cupola
            let r = min(bell ? 18 : 25, min(span.w, span.d) / 5)
            let x = span.x + (bell ? span.w * 40 / 100 : r)
            let y = span.y + (bell ? span.d / 2 : span.d - r)
            let base = span.z + rise + 6
            let trim = mix(stone, paper, 60)
            let foot = bell ? span.z + rise / 2 : span.z - 31
            octagon(x: x, y: y, z: foot, r: r, h: base - foot, color: mix(wall, stone, 20), material: .stone)
            octagon(x: x, y: y, z: base - 5, r: r + 3, h: 6, color: trim, material: .stone)
            if bell {
                cornerPosts(x, y, base, inset: r - 3, size: 5, height: 26, timber, .wood)
                box(x - 2, y - 2, base + 16, 4, 4, 10, iron, .metal)
                octagon(x: x, y: y, z: base + 11, r: 7, h: 10, color: brass, material: .metal)
                octagon(x: x, y: y, z: base + 7, r: 10, h: 5, color: 0xe8ac54, material: .metal)
                box(x - 2, y - 2, base + 4, 5, 5, 4, ink, .metal)
            } else {
                octagon(x: x, y: y, z: base, r: r, h: 26, color: wall, material: .stone)
                let drum = RoofSpan(x: x - r, y: y - r, w: 2 * r, d: 2 * r, z: base + 26)
                for side in [false, true] {
                    glazing(drum, side: side, along: r - 7, at: base + 4, width: 14, height: 18,
                            sequence: 615, plaster: wall, dormer: true)
                }
            }
            octagon(x: x, y: y, z: base + 25, r: r + 4, h: 4, color: trim, material: .stone)
            let tint = mix(slate, 0x81b79f, bell ? 60 : 18)
            for n in 0..<10 {
                let radius = 2 + (r + 4) * (10 - n) / 10
                octagon(x: x, y: y, z: base + 29 + n * 3, r: radius, h: 3,
                        color: n.isMultiple(of: 3) ? mix(tint, paper, 14) : tint, material: .slate)
            }
            box(x - 1, y - 1, base + 59, 3, 3, 13, brass, .metal)
            box(x - 3, y - 3, base + 63, 7, 7, 6, 0xe7ac55, .metal)
        }

        private mutating func octagon(x: Int, y: Int, z: Int, r: Int, h: Int, color: UInt32, material: CityVoxelMaterial) {
            let bevel = r / 2
            box(x - r, y - r + bevel, z, r * 2, (r - bevel) * 2, h, color, material)
            for offset in stride(from: 0, to: bevel, by: 2) {
                let width = r - offset - 1, band = min(2, bevel - offset)
                box(x - width, y + r - bevel + offset, z, width * 2, band, h, color, material)
                box(x - width, y - r + bevel - offset - band, z, width * 2, band, h, color, material)
            }
        }

        /// Stepped slate courses hug a solid plaster gable; each course has
        /// staggered tile joints and a rounded ridge flashing.
        private mutating func gable(_ span: RoofSpan, alongX: Bool, rise: Int, overhang: Int, textured: Bool) {
            let run = alongX ? span.d : span.w, length = alongX ? span.w : span.d
            let broken = textured && design.gambrel
            let row = textured && !broken ? 7 : 5
            let ridgeStep = design.gableRidgeStep(run: run, rise: rise, textured: textured)
            func strip(_ u: Int, _ v: Int, _ z: Int, _ l: Int, _ b: Int, _ h: Int, _ color: UInt32,
                       _ material: CityVoxelMaterial, normal: SIMD3<Float>? = nil) {
                box(span.x + (alongX ? u : v), span.y + (alongX ? v : u), z, alongX ? l : b, alongX ? b : l,
                    h, color, material, normal: normal)
            }
            let verge = mix(timber, paper, 24)
            for cross in stride(from: -overhang, to: run + overhang, by: row) {
                let band = min(row, run + overhang - cross), center = cross + band / 2
                let h = broken ? design.profile(center, run: run, peak: rise)
                    : max(0, rise - abs(2 * center - run) * rise / run)
                let step = broken && min(center, run - center) <= run / 6 ? max(2, rise * row * 9 / (run * 2)) : ridgeStep
                let core = max(0, cross), z = span.z + h
                let tilt = Float(center > run / 2 ? step : -step) / Float(row)
                let normal = alongX ? SIMD3<Float>(0, tilt, 1) : SIMD3<Float>(tilt, 0, 1)
                let even = ((cross + overhang) / row).isMultiple(of: 2)
                let tone = mix(slate, paper, even ? 13 : 3)
                strip(0, core, span.z - 2, length, min(run, cross + band) - core, h + 3, wall, .stone)
                strip(-overhang, cross, z, length + 2 * overhang, band, step + 4, tone, .slate, normal: normal)
                guard textured else { continue }
                strip(length + overhang, cross, z - 3, 2, band, step + 7, verge, .wood)
                strip(length + overhang, cross, z + step + 3, 3, band, 2, brass, .metal)
                for p in stride(from: -overhang + (even ? 3 : 9), to: length + overhang - 2, by: 14) {
                    let tint = Int(hash(p + cross * 29 + 763) * 22)
                    strip(p, cross + 1, z + step + 4, min(5 + tint % 5, length + overhang - p),
                          min(3, band - 1), 1, mix(tone, paper, tint), .slate, normal: normal)
                }
            }
            let ridge = mix(slate, design.district == .metropolis ? 0x8fb6a5 : paper, 27)
            strip(-overhang - 1, run / 2 - 3, span.z + rise + ridgeStep + 2, length + 2 * overhang + 2, 7, 4, ridge, .slate)
            for side in [-overhang, run + overhang - 4] {
                strip(-overhang, side, span.z - 2, length + 2 * overhang, 4, 5, timber, .wood)
            }
        }

        private mutating func dormer(_ dormer: RoofSpan, eave: Int, sequence: Int) {
            let width = design.ridgeAlongX ? dormer.w : dormer.d
            box(dormer.x, dormer.y, eave, dormer.w, dormer.d, dormer.z - eave, mix(wall, paper, 21), .stone)
            glazing(dormer, side: !design.ridgeAlongX, along: 6, at: dormer.z - 23, width: width - 12, height: 19,
                    sequence: sequence, plaster: wall, dormer: true)
            if design.gambrel || variant == 3 {
                ledge(dormer, depth: 3)
                box(dormer.x - 4, dormer.y - 4, dormer.z + 2, dormer.w + 8, dormer.d + 8, 4, slate, .slate)
            } else {
                gable(dormer, alongX: !design.ridgeAlongX, rise: 13, overhang: 5, textured: false)
            }
        }

        mutating func equipment(_ roof: RoofSpan, layout: RoofLayout) {
            let rise = design.rise(of: roof)
            for mount in layout.mounts {
                let p = mount.point
                switch mount.kind {
                case .chimney:
                    let foot = min(roof.z + rise / 2, roof.z + design.roofSlope(atX: p.x, y: p.y, on: roof) - 4)
                    chimney(x: p.x, y: p.y, from: foot, to: p.z)
                case .cooler:
                    cooler(x: p.x, y: p.y, z: p.z)
                case let .mast(height):
                    mast(x: p.x, y: p.y, z: p.z, height: height)
                case .cistern:
                    cistern(x: p.x, y: p.y, z: p.z)
                case .smokestack:
                    chimney(x: p.x, y: p.y, from: p.z - 5, to: p.z + 24)
                case .radar:
                    box(p.x - 3, p.y - 3, p.z, 6, 6, radarPedestalHeight, iron, .metal)
                case .ownerLamp:
                    let foot = roof.z + design.roofSlope(atX: p.x, y: p.y, on: roof) - 3
                    box(p.x - 2, p.y - 2, foot, 4, 4, p.z - foot - 3, brass, .metal)
                    lantern(x: p.x, y: p.y, z: p.z, wide: true)
                case .monitor, .tower, .crown, .dormer, .crossGable, .tank, .pennant, .beacon:
                    break
                }
            }
        }


        private mutating func chimney(x: Int, y: Int, from: Int, to: Int) {
            box(x - 8, y - 8, from, 16, 16, to - from - 4, 0x9c6252, .stone)
            for z in stride(from: from + 3, to: to - 5, by: 6) {
                box(x - 8, y + 8, z, 16, 1, 1, 0xbd8b73, .stone)
                box(x + 8, y - 8, z, 1, 16, 1, 0xbd8b73, .stone)
                box(x - 5 + z % 7, y + 8, z - 3, 1, 1, 3, 0x754f4c, .stone)
            }
            box(x - 10, y - 10, to - 5, 20, 20, 2, slate, .slate)
            for off in [-10, 7] {
                box(x + off, y - 10, to - 3, 3, 20, 3, 0xa0a09b, .stone)
                box(x - 7, y + off, to - 3, 14, 3, 3, 0xa0a09b, .stone)
            }
        }

        private mutating func cooler(x: Int, y: Int, z: Int) {
            box(x - 10, y - 7, z - 4, 20, 14, 17, iron, .metal)
            box(x - 11, y - 8, z + 11, 22, 16, 3, 0x9aaab0, .metal)
            let fins: UInt32 = 0x75969b
            for u in [-5, 5] {
                octagon(x: x + u, y: y, z: z + 14, r: 5, h: 1, color: ink, material: .metal)
                box(x + u - 4, y - 1, z + 15, 8, 2, 1, fins, .metal, group: RoomEmissionMask.fins)
                box(x + u - 1, y - 4, z + 15, 2, 8, 1, fins, .metal, group: RoomEmissionMask.fins)
                box(x + u - 1, y - 1, z + 16, 3, 3, 1, iron, .metal)
            }
            for slat in 0..<3 {
                box(x - 7, y + 7, z + 3 + slat * 3, 12, 1, 1, ink, .metal)
                box(x + 10, y - 5, z + 3 + slat * 3, 1, 10, 1, fins, .metal, group: RoomEmissionMask.fins)
            }
            box(x + 6, y + 8, z + 4, 3, 2, 2, 0x75827b, .metal, emission: 70, group: RoomEmissionMask.indicator)
        }

        private mutating func mast(x: Int, y: Int, z: Int, height: Int) {
            box(x - 6, y - 6, z - 5, 12, 12, 9, iron, .metal)
            box(x - 1, y - 1, z, 3, 3, height - 3, 0x8b9ba3, .metal)
            for e in [height / 2, height * 3 / 4] {
                let radius = e == height / 2 ? 13 : 9
                box(x - radius, y, z + e, radius * 2 + 1, 2, 2, iron, .metal)
                box(x + 1, y - 7, z + e, 2, 15, 2, iron, .metal)
                for sign in [-1, 1] {
                    box(x + sign * radius - 1, y - 1, z + e - 2, 3, 4, 6, brass, .metal)
                }
            }
            box(x - 2, y - 2, z + height - 3, 5, 5, 4, 0x8395a2, .glass, emission: 105, group: RoomEmissionMask.beacon)
        }

        /// Runtime-era dressing not emitted by the regular roof fixtures.
        mutating func eraLayers(_ roof: RoofSpan, crown: Design.Crown?) {
            guard era > .idle, !unknown, activity.state != .building else { return }
            if era == .kickoff {
                guard !drained else { return }
                crates()
                return
            }
            courtyard()
            guard let crown else { return }
            if !crown.tower { cupola(crown) }
            if era == .citadel { spire(crown, top: design.spireTop(on: roof, crown: crown)) }
        }

        /// Stacked supply crates on a pallet beside the new scaffold.
        private mutating func crates() {
            guard let pallet = design.kickoffPallet else { return }
            let x = pallet.x, y = pallet.y
            box(x - 1, y - 1, slab, 16, 30, 2, timber, .wood, ao: 40)
            for (dy, z, size) in [(0, slab + 2, 13), (15, slab + 2, 12), (2, slab + 15, 10)] {
                let tone: UInt32 = z > slab + 2 ? 0xc79a5d : 0xb08250
                box(x, y + dy, z, size, size, size, tone, .wood, ao: 22)
                box(x, y + dy + size, z + 2, size, 1, 1, mix(tone, ink, 30), .wood)
                box(x, y + dy + size, z + size - 3, size, 1, 1, mix(tone, ink, 30), .wood)
                box(x + size, y + dy, z + size / 2, 1, size, 1, mix(tone, ink, 30), .wood)
                box(x + size / 2 - 1, y + dy + size, z, 2, 1, size, mix(tone, ink, 18), .wood)
            }
        }

        /// A low stone courtyard wall along the right façade and street edge,
        /// a gate pier, a potted shrub, and a second striped awning.
        private mutating func courtyard() {
            let wallTone = mix(stone, paper, 22)
            let cap = mix(stone, paper, 52)
            let sx = w + 6, y0 = d * 40 / 100, y1 = d + 23
            box(sx, y0, slab, 6, y1 - y0, 9, wallTone, .stone, ao: 30)
            box(sx - 1, y0 - 1, slab + 9, 8, y1 - y0 + 2, 2, cap, .stone)
            for v in stride(from: y0 + 4, to: y1 - 8, by: 13) {
                box(sx + 6, v, slab + 3, 1, 7, 3, mix(wallTone, ink, 10), .stone)
            }
            if !design.arcade {
                let x0 = max(w * 76 / 100, design.doorX + design.doorW / 2 + 15)
                if sx + 6 - x0 >= 12 {
                    box(x0, d + 17, slab, sx + 6 - x0, 6, 9, wallTone, .stone, ao: 30)
                    box(x0 - 1, d + 16, slab + 9, sx + 8 - x0, 8, 2, cap, .stone)
                    box(x0 - 4, d + 15, slab, 8, 10, 15, cap, .stone)
                    box(x0 - 5, d + 14, slab + 15, 10, 12, 2, mix(stone, paper, 66), .stone)
                }
            }
            box(sx - 1, d + 15, slab + 11, 9, 9, 7, 0x4f7a50, .foliage)
            box(sx + 1, d + 17, slab + 17, 5, 5, 3, 0x7fa25a, .foliage)
            guard !design.arcade, scaffoldFace != .front else { return }
            let doorLeft = design.doorX - design.doorW / 2, doorRight = design.doorX + design.doorW / 2
            let frontRight = design.crossWing ? design.wing.frontWidth : w
            let left = doorLeft - 14 - 8, right = frontRight - 8 - (doorRight + 14)
            let width = min(46, max(left, right))
            guard width >= 26 else { return }
            let x = left >= right ? doorLeft - 14 - width : doorRight + 14
            awning(x: x, z: slab + plinth + design.doorH + 4, width: width)
        }

        /// A thriving plot's copper or slate cupola on the ridge: pedestal,
        /// glazed octagonal drum, cornice, stepped dome and brass finial.
        private mutating func cupola(_ crown: Design.Crown) {
            let x = crown.x, y = crown.y, foot = crown.foot
            let copper = design.seed.isMultiple(of: 2)
            let dome: UInt32 = copper ? 0x5f9f8a : mix(slate, paper, 8)
            let trim = mix(stone, paper, 60)
            let drum = foot + 10
            box(x - 10, y - 10, foot, 20, 20, 10, mix(wall, stone, 25), .stone, ao: 30)
            box(x - 11, y - 11, drum - 2, 22, 22, 2, trim, .stone)
            octagon(x: x, y: y, z: drum, r: 8, h: 14, color: mix(wall, paper, 18), material: .stone)
            box(x - 3, y + 7, drum + 3, 6, 2, 8, 0x607f91, .glass)
            box(x + 7, y - 3, drum + 3, 2, 6, 8, 0x607f91, .glass)
            cornerPosts(x, y, drum, inset: 8, size: 2, height: 14, timber, .wood)
            octagon(x: x, y: y, z: drum + 14, r: 11, h: 3, color: trim, material: .stone)
            for n in 0..<5 {
                octagon(x: x, y: y, z: drum + 17 + n * 3, r: 10 - n * 2, h: 3,
                        color: n.isMultiple(of: 2) ? dome : mix(dome, paper, 16), material: copper ? .metal : .slate)
            }
            box(x - 1, y - 1, drum + 32, 3, 3, 4, brass, .metal)
            box(x - 2, y - 2, drum + 34, 5, 5, 2, 0xe7ac55, .metal)
        }

        /// The citadel's spire: a tapering brass-collared needle carrying an
        /// emissive beacon lantern under a flared cap.
        private mutating func spire(_ crown: Design.Crown, top: Int) {
            let x = crown.x, y = crown.y, base = crown.top - 2
            let lantern = top - 15
            octagon(x: x, y: y, z: base, r: 6, h: 4, color: brass, material: .metal)
            let shaft = max(0, lantern - (base + 4))
            for (n, half) in [3, 2, 1].enumerated() {
                let z = base + 4 + shaft * n / 3
                let h = base + 4 + shaft * (n + 1) / 3 - z
                box(x - half, y - half, z, half * 2 + 1, half * 2 + 1, h, n == 1 ? mix(slate, paper, 20) : slate, .slate)
            }
            box(x - 6, y - 6, lantern, 12, 12, 2, 0xe8a644, .metal)
            box(x - 4, y - 4, lantern + 2, 8, 8, 8, 0x8395a2, .glass, emission: 252, group: RoomEmissionMask.beacon)
            cornerPosts(x, y, lantern + 2, inset: 5, size: 2, height: 8, brass, .metal)
            box(x - 6, y - 6, lantern + 10, 12, 12, 2, 0x805133, .metal)
            box(x - 4, y - 4, lantern + 12, 8, 8, 2, 0xe3a241, .metal)
            box(x - 1, y - 1, lantern + 14, 3, 3, top - lantern - 14, brass, .metal)
        }

        private mutating func cistern(x: Int, y: Int, z: Int) {
            cornerPosts(x, y, z - 5, inset: 7, size: 3, height: 15, timber, .wood)
            box(x - 9, y - 8, z + 8, 18, 16, 17, 0xa98459, .wood)
            for band in [12, 21] { box(x - 10, y - 9, z + band, 20, 18, 2, iron, .metal) }
            box(x - 10, y - 9, z + 25, 20, 18, 2, slate, .slate)
            box(x - 7, y - 6, z + 27, 14, 12, 3, mix(slate, paper, 23), .slate)
        }

        /// A landed density tier is an occupied building, not a permanent skin
        /// of construction wrap. Finish the visible storeys and cap their roof
        /// without placing the final tower's rooftop equipment too early.
        mutating func temporaryRoof(_ roof: RoofSpan) {
            if design.pitched {
                gable(roof, alongX: design.ridgeAlongX, rise: min(12, design.rise(of: roof)), overhang: 6, textured: false)
            } else {
                ledge(roof, depth: 5)
                box(roof.x, roof.y, roof.z + 2, roof.w, roof.d, 3, slate, .slate)
            }
        }

        mutating func risingShell(height: Int) {
            let h = max(plinth, height)
            let top = slab + h
            let core = slab + plinth + (h - plinth) * 55 / 100
            let span = RoofSpan(x: 0, y: 0, w: w, d: d, z: core)
            let sheeting = mix(wall, 0xbc9c6f, 58)
            box(0, 0, slab + plinth, w, d, core - slab - plinth, sheeting, .stone)
            for side in [false, true] {
                let length = side ? d : w
                for u in stride(from: 6, to: length, by: 15) {
                    face(span, side: side, along: u, at: slab + plinth, width: 2, height: core - slab - plinth,
                         depth: 2, mix(sheeting, paper, 31), .wood)
                }
            }
            for a in [4, w / 2, w - 9] {
                for b in [5, d - 9] { box(a, b, core, 5, 5, top - core, timber, .wood) }
            }
            for z in stride(from: top - 3, through: core, by: -40) {
                for b in [5, d - 9] { box(4, b, z, w - 8, 5, 4, 0xa58051, .wood) }
                for a in [4, w / 2, w - 9] { box(a, 5, z, 5, d - 9, 4, 0xa58051, .wood) }
            }
            barrier()
        }

        mutating func scaffold(_ site: Scaffold) {
            let z0 = slab + site.footingHeight, h = site.span
            let color: UInt32 = 0x8b8c82
            let deck: UInt32 = 0xb49b74
            let a = site.left, b = site.right, outer = site.outer
            func member(_ u: Int, _ v: Int, _ z: Int, _ width: Int, _ depth: Int, _ height: Int,
                        _ color: UInt32, _ material: CityVoxelMaterial) {
                let p = site.localPoint(u, v)
                let q = site.localPoint(u + width, v + depth)
                box(min(p.x, q.x), min(p.y, q.y), z, abs(q.x - p.x), abs(q.y - p.y), height, color, material)
            }
            for x in [a, site.middle, b] {
                let towerTop = site.hasLift && x != a ? site.hoistBeamBottom + 4 : site.footingHeight + h + 10
                let column = towerTop - site.footingHeight
                member(x - 2, outer - 2, slab, 6, 6, site.footingHeight, stone, .stone)
                member(x, outer, z0, 3, 3, column, color, .metal)
                member(x, 0, z0, 3, 2, column, mix(color, ink, 24), .metal)
            }
            if site.hasLift {
                let cap = slab + site.hoistBeamBottom
                for v in [0, outer] {
                    member(site.middle, v, cap, b - site.middle + 3, 3, 4, color, .metal)
                }
                for u in [site.liftX, site.liftX + site.liftWidth - 2] {
                    member(u - 1, 0, cap, 4, outer + 3, 4, color, .metal)
                    member(u - 1, site.deckY + site.liftDepth / 2 - 2, cap - 2, 4, 4, 3, 0x4C5359, .metal)
                }
            }
            for level in 1...site.levels {
                let top = slab + site.deckTop(level)
                let deckZ = top - 3
                let below = z0 + h * (level - 1) / site.levels
                // An active scaffold gives its right bay to the lift shaft
                // instead of running stationary decks through the car.
                member(site.deckX, site.deckY, deckZ, site.deckWidth, site.deckFront - site.deckY, 3, deck, .wood)
                member(site.deckX, outer, top, site.deckWidth, 1, 1, timber, .wood)
                member(a, outer, top + 10, site.deckWidth - 3, 3, 3, color, .metal)
                // Brace the fixed landing, never the open travel path of the cab.
                let leftBay = site.hasLift || level.isMultiple(of: 2)
                let lo = leftBay ? a : site.middle
                let hi = leftBay ? site.middle : b
                for step in 0..<max(1, (hi - lo) / 5) {
                    let x = lo + step * 5
                    let z = below + max(0, deckZ - below) * (x - lo) / max(1, hi - lo)
                    member(x, outer + 1, z, 6, 2, 3, color, .metal)
                }
            }
            let ladderX = a
            for x in [ladderX, ladderX + 11] { member(x, outer, slab, 2, 3, h + 6, deck, .wood) }
            for z in stride(from: z0 + 6, to: z0 + h, by: 8) { member(ladderX, outer, z, 13, 3, 2, deck, .wood) }
        }

        mutating func barrier() {
            let width = min(62, max(18, w / 2))
            // Footings span y-3...y+7 texels, so y = d + 2 keeps the whole
            // barrier inside `CityNavGraph.buildingFrontDepth` (0.3 u = 10.8
            // texels), short of the doorway stand-off walkers use.
            let x = design.doorX - width / 2, y = d + 2
            for dx in [2, width - 5] {
                box(x + dx - 3, y - 3, slab, 9, 10, 3, 0x68616b, .stone)
                box(x + dx, y, slab + 3, 3, 5, 24, timber, .wood)
            }
            box(x, y, slab + 13, width, 4, 10, 0xe5ad50, .wood)
            for row in 0..<5 {
                for strip in stride(from: row + 3, to: width, by: 11) {
                    box(x + strip, y + 4, slab + 13 + row * 2, min(4, width - strip), 1, 2, ink)
                }
            }
        }
    }
}

struct BuildingID: Hashable, Comparable, Sendable {
    let plotID: String
    let slot: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.plotID == rhs.plotID ? lhs.slot < rhs.slot : lhs.plotID < rhs.plotID
    }
}

struct RoomID: Hashable, Comparable, Sendable {
    let building: BuildingID
    let index: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.building == rhs.building ? lhs.index < rhs.index : lhs.building < rhs.building
    }
}

struct Room: Equatable, Sendable {
    let id: RoomID
    let floor: Int
    let mass: Int
    let bay: SIMD2<Int>
    /// Inline storage: a corner room has two faces, others have one.
    struct Windows: RandomAccessCollection, Equatable, Sendable {
        let firstIndex: Int
        var secondIndex: Int?
        var startIndex: Int { 0 }
        var endIndex: Int { secondIndex == nil ? 1 : 2 }
        subscript(index: Int) -> Int {
            precondition(indices.contains(index))
            return index == 0 ? firstIndex : secondIndex!
        }
    }
    var windows: Windows
}

struct WindowSocket: Equatable, Sendable {
    let room: RoomID
    let side: Bool
    /// Native model texels, at the outer surface of the glazing.
    let position: SIMD3<Int>
    let width, height: Int
    let anchor: CityWorldAnchor
}

struct EntranceSocket: Equatable, Sendable {
    let anchor: CityWorldAnchor
    let width, height: Int
}

struct RoofSocket: Equatable, Sendable {
    let anchor: CityWorldAnchor
}

/// The two axes count bays inwards from the exposed corner. A missing
/// opening (for instance at a door) never consumes a room index.
struct MasonryInventory: Sendable {
    struct Opening: Sendable {
        let mass, floor: Int
        let bay: SIMD2<Int>
        let side: Bool
        let position: SIMD3<Int>
        let width, height: Int
        let group: UInt16
    }

    private(set) var openings: [Opening] = []
    private(set) var count = 0

    mutating func add(mass: Int, floor: Int, side: Bool, distanceFromCorner: Int,
                      position: SIMD3<Int>, width: Int, height: Int) {
        let bay = side ? SIMD2(0, distanceFromCorner) : SIMD2(distanceFromCorner, 0)
        let group: UInt16
        if side, distanceFromCorner == 0, let front = openings.last(where: {
            $0.mass == mass && $0.floor == floor && !$0.side && $0.bay == .zero
        }) {
            group = front.group
        } else {
            count += 1
            group = UInt16(count)
        }
        openings.append(Opening(mass: mass, floor: floor, bay: bay, side: side, position: position,
                                width: width, height: height, group: group))
    }
}

struct BuildingPlan: Sendable {
    struct PavilionIndex: Sendable {
        let stage: Int
        let slots: [SIMD2<Double>: Int]
        private let bounds: CGRect
        private let district: CityDistrict
        private let buildings: [BuildingSpec]

        func matches(_ plot: CityPlot) -> Bool {
            bounds == CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
                && district == CityAtlasLayout.kind(for: plot.node) && buildings == plot.buildings
        }
        let eraHost, chimney: Int?

        init(plot: CityPlot, stage: Int, previous: PavilionIndex? = nil) {
            self.stage = stage
            bounds = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            district = CityAtlasLayout.kind(for: plot.node)
            buildings = plot.buildings
            var slots = previous?.slots ?? Dictionary<SIMD2<Double>, Int>(minimumCapacity: plot.buildings.count)
            var tallest: Int?, host: Int?
            for (slot, building) in plot.buildings.enumerated() {
                if previous == nil { slots[SIMD2(Double(building.ox), Double(building.oy))] = slot }
                guard CityDensity.isRevealed(building.revealStage, at: stage) else { continue }
                if tallest.map({ plot.buildings[$0].h < building.h }) ?? true { tallest = slot }
                let count = max(1, building.tiers.count)
                guard CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: count, stage: stage) >= count else { continue }
                if host.map({ plot.buildings[$0].h < building.h }) ?? true { host = slot }
            }
            self.slots = slots
            eraHost = host
            chimney = tallest == host ? host : nil
        }

        func slot(for building: BuildingSpec) -> Int? { slots[SIMD2(Double(building.ox), Double(building.oy))] }
    }

    private(set) var index: PavilionIndex?
    let id: BuildingID
    let rooms: [Room]
    private(set) var operational: Bool
    let apertures: [WindowSocket]
    let entrances: [EntranceSocket]
    let roofSockets: [RoofSocket]
    let physicalBounds: CityWorldBox
    private(set) var pavilion: CityVoxelBuildings.Masonry?

    mutating func update(state: CityVoxelBuildings.State, operational: Bool) {
        self.operational = operational
        pavilion?.state = state
    }
    var operationalRooms: [Room] { operational ? rooms : [] }
    var roomCapacity: Int { operational ? rooms.count : 0 }

    init(id: BuildingID, inventory: MasonryInventory, origin: CityWorldAnchor,
         operational: Bool, entrances: [EntranceSocket], roofSockets: [RoofSocket],
         physicalBounds: CityWorldBox, pavilion: CityVoxelBuildings.Masonry? = nil) {
        self.id = id
        self.operational = operational
        self.entrances = entrances
        self.roofSockets = roofSockets
        self.physicalBounds = physicalBounds
        self.pavilion = pavilion
        var rooms = [Room](), apertures = [WindowSocket]()
        rooms.reserveCapacity(inventory.count)
        apertures.reserveCapacity(inventory.openings.count)
        for opening in inventory.openings {
            let index = Int(opening.group) - 1
            let room = RoomID(building: id, index: index)
            if index == rooms.count {
                rooms.append(Room(id: room, floor: opening.floor, mass: opening.mass,
                                  bay: opening.bay, windows: .init(firstIndex: apertures.count)))
            } else {
                rooms[index].windows.secondIndex = apertures.count
            }
            apertures.append(WindowSocket(room: room, side: opening.side, position: opening.position,
                                          width: opening.width, height: opening.height,
                                          anchor: origin.offset(texels: opening.position)))
        }
        self.rooms = rooms
        self.apertures = apertures
    }

    static func completedRoomCount(for plot: CityPlot, visible: [BuildingPlan]) -> Int {
        if plot.isCivic { return CityVoxelCivic.inventory(plot.civicArchetype).count }
        var count = 0, next = 0
        for (slot, building) in plot.buildings.enumerated() {
            let current = next < visible.count && visible[next].id.slot == slot ? visible[next] : nil
            if current != nil { next += 1 }
            if let current, current.pavilion?.complete == true {
                count += current.rooms.count
            } else {
                let design = current?.pavilion?.design ?? CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
                count += CityVoxelBuildings.Masonry.completedRoomCount(design: design, building: building)
            }
        }
        return count
    }

    static func plans(for plot: CityPlot, stage: Int, ruin: RuinTier?, reusing previous: [BuildingPlan] = []) -> [BuildingPlan] {
        if plot.isCivic { return [CityVoxelCivic.plan(for: plot, ruin: ruin)] }
        let old = previous.first
        let reuse = old?.id.plotID == plot.id && old?.index?.matches(plot) == true
        let index = PavilionIndex(plot: plot, stage: stage, previous: reuse ? old?.index : nil)
        var plans: [BuildingPlan] = []
        plans.reserveCapacity(plot.buildings.count)
        var next = 0
        for (slot, building) in plot.buildings.enumerated() where CityDensity.isRevealed(building.revealStage, at: stage) {
            while reuse && next < previous.count && previous[next].id.slot < slot { next += 1 }
            let existing = reuse && next < previous.count && previous[next].id.slot == slot ? previous[next] : nil
            var plan = CityVoxelBuildings.plan(for: plot, building: building, slot: slot, stage: stage, ruin: ruin,
                                               previous: existing)
            plan.index = index
            plans.append(plan)
        }
        return plans
    }

    func appendLights(to lights: inout [CityPixelLight], emission: RoomEmissionMask) {
        guard emission.hasRooms else { return }
        for socket in apertures where emission.contains(socket.room.index + 1) {
            let p = socket.position
            lights.append(CityPixelLight(position: SIMD3(Float(p.x), Float(p.y), Float(p.z)),
                                         color: emission.material.warm, radius: 56,
                                         intensity: Float(emission.light.amount) * (emission.material.stalled ? 0.045 : 0.13)))
        }
    }
}

extension CityWorldAnchor {
    func offset(texels p: SIMD3<Int>) -> Self {
        Self(x: x + CityScale.world(p.x), y: y + CityScale.world(p.y), z: z + CityScale.world(p.z))
    }
}

/// Group zero is unmodified. Positive groups are one-based room indices;
/// fixed hardware occupies the other end of the UInt16 range.
struct RoomEmissionMask: Hashable, Sendable {
    struct Material: Hashable, Sendable {
        var heat = 0
        var stalled = false
        var owner = false
        var running = false
        var warning = 0
        var memory = 0
        var warm: UInt32 {
            if stalled { return 0xa3bac4 }
            return CityWindowLight(darkness: Double(heat) / 4).color(reflective: 0xffcf8a, warm: 0xffa851)
        }
    }
    static let lantern = UInt16.max
    static let ownerLamp = lantern - 1
    static let indicator = lantern - 2
    static let fins = lantern - 3
    static let door = lantern - 4
    static let beacon = lantern - 5
    static let transom = lantern - 6
    static let gauge = lantern - 10
    private static let gaugeColors: [UInt32] = [0x5fe3e0, 0x7ee3b0, 0xffc65a, 0xff9e3d]
    static let empty = Self(plan: nil, occupied: [], powered: false, light: .init(darkness: 0))

    let light: CityWindowLight
    private(set) var material: Material
    private let words: [UInt64]
    var hasRooms: Bool { !words.isEmpty }
    var roomCount: Int { words.reduce(0) { $0 + $1.nonzeroBitCount } }
    var hardwareOnly: Self { Self(plan: nil, occupied: [], powered: true, light: light, material: material) }

    /// Wall stamps contain glazing only. Changing a rooftop beacon or an
    /// empty plot's telemetry must not invalidate the much larger facade.
    var glazingOnly: Self {
        guard hasRooms else { return .empty }
        var mask = self
        mask.material = Material(heat: material.heat, stalled: material.stalled)
        return mask
    }

    init(plan: BuildingPlan?, occupied: Set<RoomID>, powered: Bool, light: CityWindowLight,
         material: Material = Material()) {
        self.light = powered ? light : .init(darkness: 0)
        self.material = powered ? material : Material()
        guard powered, light.isOn, let plan, plan.operational, !occupied.isEmpty else { words = []; return }
        var bits: [UInt64] = []
        for room in plan.rooms where occupied.contains(room.id) {
            let index = room.id.index
            if bits.isEmpty { bits = Array(repeating: 0, count: (plan.rooms.count + 63) / 64) }
            bits[index >> 6] |= 1 << (index & 63)
        }
        words = bits
    }

    func contains(_ group: Int) -> Bool {
        let i = group - 1
        return i >= 0 && i >> 6 < words.count && words[i >> 6] & (1 << (i & 63)) != 0
    }

    func color(_ group: Int, reflective: UInt32) -> UInt32 {
        switch UInt16(group) {
        case Self.gauge..<Self.transom:
            guard group - Int(Self.gauge) < material.memory else { return reflective }
            return Self.gaugeColors[material.memory - 1]
        case Self.fins: return CityWindowLight(darkness: Double(material.heat) / 4).color(reflective: reflective, warm: 0xdd864b)
        case Self.indicator: return material.running && !material.stalled ? 0x7bc7a7 : reflective
        case Self.door: return material.running ? 0x944f3c : reflective
        case Self.ownerLamp: return material.owner ? light.color(reflective: reflective, warm: 0xffb43b) : reflective
        case Self.lantern: return light.color(reflective: reflective, warm: material.stalled ? 0x91aab8 : 0xffbe63)
        case Self.beacon: return light.color(reflective: reflective, warm: material.stalled ? 0x91aab8 : 0xffd27a)
        case Self.transom: return material.running ? light.color(reflective: reflective, warm: 0xe4aa46) : reflective
        default: return contains(group) ? light.color(reflective: reflective, warm: material.warm) : reflective
        }
    }

    func emission(_ group: Int, maximum: UInt8) -> UInt8 {
        let intensity: Int
        switch UInt16(group) {
        case 0: return maximum
        case Self.gauge..<Self.transom: intensity = group - Int(Self.gauge) < material.memory ? Int(maximum) : 0
        case Self.fins, Self.door: return 0
        case Self.indicator: return material.running && !material.stalled ? maximum : 0
        case Self.ownerLamp: intensity = material.owner ? Int(maximum) : 0
        case Self.transom: intensity = material.running ? Int(maximum) : 0
        case Self.beacon, Self.lantern: intensity = material.stalled ? 35 : Int(maximum)
        default:
            guard contains(group) else { return 0 }
            intensity = material.stalled ? 45 : min(255, Int(maximum) + material.heat * 12)
        }
        return light.emission(material.warning > 0 ? intensity * material.warning / 8 : intensity)
    }
}
