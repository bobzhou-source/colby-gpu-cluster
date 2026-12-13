import CoreGraphics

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
    private static let windowGold: UInt32 = 0xffcf8a
    private static let beaconGold: UInt32 = 0xffd27a
    /// Texels above the top tier that `worldBounds` reserves for roofs.
    private static let crownHeadroom = 151

    enum State: String {
        case free, allocated, drained, unknown, building
    }

    struct Activity {
        let state: State
        /// Discrete so an updated reading does not churn the geometry cache.
        let heat: Int
        let occupancy: Int
        let owner: Bool
        var ruin: RuinTier? = nil
        var warning: Int = 0
        var isStalled = false
    }

    enum ScaffoldFace: CaseIterable {
        case front, right, back, left

        var alongX: Bool { self == .front || self == .back }
    }

    struct Design {
        let district: CityDistrict
        let slot: Int
        let seed: UInt32
        let w: Int
        let d: Int
        let height: Int
        let facade: UInt32
        let variants: Int
        let scaffoldFace: ScaffoldFace

        init(plot: CityPlot, building: BuildingSpec, slot: Int) {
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
            scaffoldFace = Self.clearScaffoldFace(plot: plot, building: building)
        }

        private static func clearScaffoldFace(plot: CityPlot, building: BuildingSpec) -> ScaffoldFace {
            let x0 = building.ox, x1 = x0 + building.bw
            let y0 = building.oy, y1 = y0 + building.bd
            let need = CityScale.world(17)
            var best = ScaffoldFace.front
            var bestClearance: CGFloat = -.infinity
            for face in ScaffoldFace.allCases {
                let edge: CGFloat
                var clearance: CGFloat
                switch face {
                case .front: edge = y1; clearance = plot.d - edge
                case .right: edge = x1; clearance = plot.w - edge
                case .back: edge = y0; clearance = edge
                case .left: edge = x0; clearance = edge
                }
                for neighbor in plot.buildings where neighbor.ox != x0 || neighbor.oy != y0 {
                    let a = neighbor.ox, b = a + neighbor.bw
                    let c = neighbor.oy, d = c + neighbor.bd
                    switch face {
                    case .front where a < x1 && b > x0 && d > edge:
                        clearance = min(clearance, c - edge)
                    case .right where c < y1 && d > y0 && b > edge:
                        clearance = min(clearance, a - edge)
                    case .back where a < x1 && b > x0 && c < edge:
                        clearance = min(clearance, edge - d)
                    case .left where c < y1 && d > y0 && a < edge:
                        clearance = min(clearance, edge - b)
                    default: break
                    }
                }
                if clearance >= need { return face }
                if clearance > bestClearance {
                    best = face
                    bestClearance = clearance
                }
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
            let x: Int
            let y: Int
            let foot: Int
            let top: Int
            let tower: Bool
        }

        func crown(on roof: RoofSpan) -> Crown {
            let rise = rise(of: roof)
            if cupola || turret {
                let r = min(cupola ? 18 : 25, min(roof.w, roof.d) / 5)
                let x = roof.x + (cupola ? roof.w * 40 / 100 : r)
                let y = roof.y + (cupola ? roof.d / 2 : roof.d - r)
                let top = roof.z + rise + 75
                return Crown(x: x, y: y, foot: top, top: top, tower: true)
            }
            let x: Int, y: Int
            if !pitched {
                x = roof.x + roof.w * 35 / 100
                y = roof.y + roof.d * 78 / 100
            } else if crossWing {
                x = roof.x + roof.frontWidth / 2
                y = roof.y + roof.d * 84 / 100
            } else if mansard {
                // Clear of the owner lamp on the ridge's midpoint.
                x = roof.x + roof.w * (ridgeAlongX ? 44 : 50) / 100
                y = roof.y + roof.d * (ridgeAlongX ? 50 : 78) / 100
            } else if ridgeAlongX {
                x = roof.x + max(16, roof.w * 13 / 100)
                y = roof.y + roof.d / 2
            } else {
                x = roof.x + roof.w / 2
                y = roof.y + roof.d * 82 / 100
            }
            let foot = roof.z + roofSlope(atX: x, y: y, on: roof) - 4
            return Crown(x: x, y: y, foot: foot, top: foot + 46, tower: false)
        }

        /// Ridge point of the antenna mast.
        func mastPoint(on roof: RoofSpan) -> (x: Int, y: Int) {
            (roof.x + roof.w * (ridgeAlongX ? 79 : 50) / 100,
             roof.y + (crossWing ? roof.rearDepth / 2 : roof.d * (ridgeAlongX ? 50 : 76) / 100))
        }

        /// A thriving crown standing where the antenna mast would: the crown
        /// replaces the mast instead of sharing its footing.
        func crownDisplacesMast(on roof: RoofSpan) -> Bool {
            let crown = crown(on: roof), mast = mastPoint(on: roof)
            return abs(crown.x - mast.x) + abs(crown.y - mast.y) < 40
        }

        /// The citadel spire sits on the crown and stays inside the headroom
        /// `worldBounds` reserves, so depth sorting and culling still hold.
        func spireTop(on roof: RoofSpan) -> Int {
            let base = crown(on: roof).top
            let available = slab + height + crownHeadroom - 2 - base
            return base + max(18, min(64, available))
        }

        func beacon(on roof: RoofSpan) -> SIMD3<Float> {
            let crown = crown(on: roof)
            return SIMD3(Float(crown.x), Float(crown.y), Float(spireTop(on: roof) - 8))
        }

        func ownerLamp(on roof: RoofSpan) -> SIMD3<Int> {
            let fraction = !pitched ? 72 : cupola ? 65 : ridgeAlongX ? 59 : 50
            let x = roof.x + roof.w * fraction / 100
            let y = roof.y + (crossWing ? roof.rearDepth / 2 : roof.d / 2)
            return SIMD3(x, y, roof.z + rise(of: roof) + 28)
        }

        func representativeWindow(building: BuildingSpec) -> SIMD3<Float> {
            let baseHeight = min(height, Int((CGFloat(height) * (building.tiers.first?.f1 ?? 1)).rounded())) - plinth
            let recessed = arcade && baseHeight >= 86
            let ground = recessed ? min(78, baseHeight * 2 / 3) : baseHeight
            let rowCenter = rowLayout(ground, ground: true).center(0) + slab + plinth
            let width = crossWing ? wing.frontWidth : recessed ? w - 31 : w
            let bays = bayCount(width, base: true)
            return SIMD3(Float(width / (2 * bays)), Float(d + 9), Float(rowCenter))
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

    struct RoofSpan {
        let x: Int
        let y: Int
        let w: Int
        let d: Int
        let z: Int
        var frontWidth: Int { w * 65 / 100 }
        var rearDepth: Int { d * 63 / 100 }
    }

    struct Rows {
        let count: Int
        let bay: Int
        let head: Int
        func center(_ row: Int) -> Int { bay * row + bay * 54 / 100 }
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

    /// Put instruments on street-facing roof shoulders, not on the occupied
    /// ridge. The mount's feet bury into the same pitch profile as the roof.
    static func telemetryMounts(plot: CityPlot, building: BuildingSpec, design: Design)
        -> (tank: CityWorldAnchor, pennant: CityWorldAnchor, beacon: CityWorldAnchor) {
        let origin = origin(plot: plot, building: building)
        let roof = design.top(building: building)
        func mount(_ across: Int, _ depth: Int, border: Int) -> CityWorldAnchor {
            let clearWidth = design.crossWing ? roof.frontWidth : roof.w
            let x = roof.x + min(clearWidth - border, max(border, clearWidth * across / 100))
            let y = roof.y + min(roof.d - border, max(border, roof.d * depth / 100))
            let z = roof.z + design.roofSlope(atX: x, y: y, on: roof)
            return CityWorldAnchor(x: origin.x + CityScale.world(x), y: origin.y + CityScale.world(y),
                                   z: CityScale.world(z))
        }
        return (mount(28, 77, border: 20), mount(84, 84, border: 10), mount(76, 23, border: 12))
    }

    /// Shared attachment point for the baked fixture pedestal and live dish.
    static func roofFixturePoint(_ roof: RoofSpan, design: Design, dx: CGFloat, dy: CGFloat) -> SIMD3<Int> {
        let x = min(roof.x + roof.w - 12, max(roof.x + 12, roof.x + roof.w / 2 + units(dx)))
        let depth = design.crossWing && x > roof.x + roof.frontWidth - 12 ? roof.rearDepth : roof.d
        let y = min(roof.y + depth - 12, max(roof.y + 12, roof.y + roof.d / 2 + units(dy)))
        return SIMD3(x, y, roof.z + design.roofSlope(atX: x, y: y, on: roof) - 3)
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
        var hoistBeamBottom: Int { workDeckTop + CityScale.humanHeightTexels + 5 }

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
                             era: CityRuntimeEra = .idle) -> CGRect {
        let roof = design.top(building: building)
        let front = scaffold || era == .kickoff ? 41 : drained ? 36 : design.arcade ? 33 : 23
        let margin = scaffold ? 18 : 12
        let shellTop = complete ? design.maximumZ(on: roof, fixtures: building.fixtures, era: era) : slab + height + 18
        let crewTop = scaffold ? slab + max(Scaffold.minimumHeight, height) + CityScale.humanHeightTexels + 7 : 0
        let top = max(shellTop, crewTop)
        return CityWorldBox(
            x: origin.x - CGFloat(margin) / texels, y: origin.y - CGFloat(margin) / texels,
            w: CGFloat(design.w + margin * 2 + 4) / texels, d: CGFloat(design.d + margin + front) / texels,
            z0: foundationZ, z1: CGFloat(top) / texels
        ).projectedBounds
    }

    static func lights(_ design: Design, building: BuildingSpec, activity: Activity, night: Double,
                       era: CityRuntimeEra = .idle) -> [CityPixelLight] {
        guard night > 0.02, activity.ruin?.dark != true, activity.state != .drained, activity.state != .unknown else { return [] }
        if activity.ruin == .quarantined {
            return activity.warning == 0 ? [] : [
                CityPixelLight(position: design.representativeWindow(building: building), color: gold, radius: 68,
                               intensity: Float(night) * Float(activity.warning) * 0.07)
            ]
        }
        if activity.isStalled {
            return [CityPixelLight(position: design.representativeWindow(building: building), color: 0xB9CFDA,
                                   radius: 60, intensity: Float(night) * 0.12)]
        }
        var lights = [CityPixelLight(position: design.doorLamp, color: gold, radius: 116,
                                     intensity: Float(night) * (activity.state == .allocated ? 0.60 : 0.40))]
        if activity.occupancy > 0 {
            let warm = mix(windowGold, 0xffa851, activity.heat, 4)
            lights.append(CityPixelLight(position: design.representativeWindow(building: building), color: warm,
                                         radius: 105, intensity: Float(night) * (0.18 + 0.06 * Float(activity.heat))))
        }
        if activity.owner {
            let point = design.ownerLamp(on: design.top(building: building))
            lights.append(CityPixelLight(position: SIMD3(Float(point.x), Float(point.y), Float(point.z)), color: 0xffb43b,
                                         radius: 110, intensity: Float(night) * 0.78))
        }
        if era == .citadel {
            lights.append(CityPixelLight(position: design.beacon(on: design.top(building: building)), color: beaconGold,
                                         radius: 170, intensity: Float(night) * 0.95))
        }
        return lights
    }

    static func ruinBreach(design: Design, building: BuildingSpec, height: Int, complete: Bool) -> CityVoxelRuins.Breach {
        let roof = complete ? design.top(building: building) : stalledRoof(design, building: building, height: height)
        let lower = complete ? max(plinth, Int((CGFloat(height) * (building.tiers.last?.f0 ?? 0)).rounded())) : plinth
        return CityVoxelRuins.Breach(design: design, roof: roof, wallHeight: roof.z - slab - lower)
    }

    static func warningVent(design: Design, building: BuildingSpec, height: Int, complete: Bool) -> SIMD3<Int> {
        let roof = complete ? design.top(building: building) : stalledRoof(design, building: building, height: height)
        let vent = design.chimney(on: roof)
        return complete ? vent : SIMD3(vent.x, vent.y, roof.z + design.roofSlope(atX: vent.x, y: vent.y, on: roof) + 13)
    }

    static func stalledRoof(_ design: Design, building: BuildingSpec, height: Int) -> RoofSpan {
        let inset = building.tiers.last {
            Int((CGFloat(design.height) * $0.f1).rounded()) <= height
        }?.inset ?? 0
        return design.tier(inset: inset, z: slab + max(plinth + 4, height))
    }

    static func stack(design: Design, building: BuildingSpec, activity: Activity, height: Int, complete: Bool,
                      era: CityRuntimeEra = .idle) -> CityVoxelStack {
        let ruin = activity.ruin
        var painter = Painter(design: design, activity: activity, era: complete && ruin == nil ? era : .idle)
        let scaffold = ruin == nil
            ? scaffold(for: design, state: activity.state, height: height, complete: complete, era: era) : nil
        painter.foundation()
        if !complete {
            if let ruin {
                let roof = stalledRoof(design, building: building, height: height)
                if ruin == .collapsed {
                    painter.breach = ruinBreach(design: design, building: building, height: height, complete: false)
                }
                painter.settledTiers(building, height: height)
                painter.finishRuin(ruin, roof: roof)
            } else {
                if activity.state == .building {
                    painter.risingShell(height: height)
                } else {
                    painter.settledTiers(building, height: height)
                }
                if let scaffold { painter.scaffold(scaffold) }
            }
            return painter.stack
        }

        let roof = design.top(building: building)
        if ruin == .collapsed {
            painter.breach = ruinBreach(design: design, building: building, height: height, complete: true)
        }
        if building.tiers.isEmpty {
            painter.storey(design.wing, bottom: slab + plinth, index: 0)
        } else {
            for (index, tier) in building.tiers.enumerated() {
                let tierTop = slab + Int((CGFloat(height) * tier.f1).rounded())
                let tierBottom = slab + max(plinth, Int((CGFloat(height) * tier.f0).rounded()))
                let span = design.tier(inset: tier.inset, z: tierTop)
                painter.storey(span, bottom: tierBottom, index: index)
                if index + 1 < building.tiers.count { painter.terrace(span, depth: 4 + index) }
            }
        }
        painter.entry()
        painter.roof(roof)
        if let ruin {
            if ruin == .quarantined {
                painter.equipment(roof, fixtures: building.fixtures)
            } else {
                painter.finishRuin(ruin, roof: roof)
            }
        } else {
            painter.equipment(roof, fixtures: building.fixtures)
            painter.eraLayers(roof, fixtures: building.fixtures)
            if activity.state == .building { painter.barrier() }
        }
        if let scaffold { painter.scaffold(scaffold) }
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
        var stack = CityVoxelStack(baseZ: slab)
        var breach: CityVoxelRuins.Breach?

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
            return mix(design.facade, 0xf4b76f, 4 + activity.heat * 4)
        }
        private var slate: UInt32 {
            let pigment: UInt32 = switch (design.seed >> 16) % 8 {
            case 0, 1: 0x40516b
            case 2: 0x647862
            case 3: 0x46756f
            case 4: 0xa35740
            case 5: 0x715762
            case 6: 0x985e44
            default: 0x495460
            }
            if drained { return mix(pigment, 0x353641, 53) }
            return unknown ? mix(pigment, 0x8d9ba6, 52) : pigment
        }

        private func hash(_ index: Int) -> Double { CityRandom.hashFraction(Int(design.seed), index) }

        private mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
                                  _ color: UInt32, _ material: CityVoxelMaterial = .matte,
                                  emission: UInt8 = 0, normal: SIMD3<Float>? = nil, ao: UInt8 = 0) {
            guard w > 0, d > 0, h > 0 else { return }
            let emission = switch activity.ruin {
            case .quarantined: UInt8(Int(emission) * activity.warning / 8)
            case .abandoned, .collapsed: UInt8(0)
            case nil: emission
            }
            if let breach {
                breach.retain(x, y, z, w, d, h) { x, y, z, w, d, h in
                    stack.box(x, y, z, w, d, h, color, material: material, emission: emission, normal: normal, ao: ao)
                }
            } else {
                stack.box(x, y, z, w, d, h, color, material: material, emission: emission, normal: normal, ao: ao)
            }
        }

        /// Paints a small solid on one of the two street-facing façades.
        private mutating func face(_ span: RoofSpan, side: Bool, along: Int, at z: Int, width: Int, height: Int,
                                   offset: Int = 0, depth: Int = 2, _ color: UInt32,
                                   _ material: CityVoxelMaterial = .wood, emission: UInt8 = 0, ao: UInt8 = 0) {
            if side {
                box(span.x + span.w + offset, span.y + along, z, depth, width, height, color, material, emission: emission, ao: ao)
            } else {
                box(span.x + along, span.y + span.d + offset, z, width, depth, height, color, material, emission: emission, ao: ao)
            }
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
            if let breach {
                self.breach = nil
                breach.dress(&stack, roof: roof, seed: design.seed)
            }
            guard tier.dark else { return }
            let frontWidth = design.crossWing ? design.wing.frontWidth : w
            let count = tier == .collapsed ? max(2, frontWidth / 25) : 3
            for index in 0..<count {
                let x = max(0, frontWidth - 24 - index * min(24, frontWidth / 3))
                let y = d + 4 + index % 2 * 7
                let seed = design.seed &+ UInt32(index) &* 0x9e37_79b9
                if tier == .collapsed {
                    CityVoxelRuins.masonry(&stack, x: x, y: y, z: slab, seed: seed)
                } else {
                    CityVoxelRuins.rubbleChip(&stack, x: x, y: y, z: slab, seed: seed)
                }
            }
        }

        mutating func silentChimney(_ roof: RoofSpan) {
            let vent = design.chimney(on: roof)
            let base = roof.z + design.roofSlope(atX: vent.x, y: vent.y, on: roof) - 3
            box(vent.x - 7, vent.y - 7, base, 14, 14, 11, 0x79574e, .stone)
            box(vent.x - 7, vent.y - 7, base + 11, 14, 4, 5, 0x85685d, .stone)
            box(vent.x - 7, vent.y - 3, base + 11, 4, 8, 3, 0x58505a, .stone)
        }

        mutating func storey(_ span: RoofSpan, bottom: Int, index: Int) {
            if design.crossWing {
                let front = RoofSpan(x: span.x, y: span.y, w: span.frontWidth, d: span.d, z: span.z)
                let rear = RoofSpan(x: span.x + front.w, y: span.y, w: span.w - front.w, d: span.rearDepth, z: span.z)
                hall(front, bottom: bottom, index: index, sideStart: rear.d)
                hall(rear, bottom: bottom, index: index)
            } else if design.arcade && index == 0 && span.z - bottom >= 86 {
                // The right-hand bay is open at ground level. The upper floor
                // spans the walkway and the columns actually support its edge.
                let deck = bottom + min(78, (span.z - bottom) * 2 / 3)
                let inset = RoofSpan(x: span.x, y: span.y, w: span.w - 31, d: span.d, z: deck)
                hall(inset, bottom: bottom, index: index)
                hall(span, bottom: deck, index: index + 1)
                colonnade(span, side: true, start: 5, length: span.d - 10, floor: bottom, deck: deck, offset: -8)
                box(span.w - 31, 0, deck - 4, 33, span.d, 5, mix(stone, paper, 47), .stone)
            } else {
                hall(span, bottom: bottom, index: index)
            }
        }

        private mutating func hall(_ span: RoofSpan, bottom: Int, index: Int, sideStart: Int = 0) {
            let height = span.z - bottom
            guard height > 3 else { return }
            let upper = index > 0
            let plaster = mix(wall, paper, index * (drained ? 4 : 11))
            box(span.x, span.y, bottom, span.w, span.d, height, plaster, .stone)
            let lightBeam = mix(timber, 0xb98960, 21 + variant * 4)
            let frameWidth = design.district == .hamlet ? 7 : 5
            let rows = design.rowLayout(height, ground: !upper)
            let masonry = design.masonry
            for side in [false, true] {
                let start = side ? sideStart : 0
                let span = RoofSpan(x: span.x, y: span.y + start, w: span.w, d: span.d - start, z: span.z)
                let length = side ? span.d : span.w
                let bays = design.bayCount(length, base: !upper && length >= 78)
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
                for row in 0..<rows.count {
                    let centerZ = bottom + rows.center(row)
                    let head = rows.head
                    for bay in 0..<bays {
                        let center = length * (2 * bay + 1) / (2 * bays)
                        let width = min(42, max(9, length / bays * (masonry ? 61 : 54) / 100))
                        let sill = centerZ - head / 2
                        if !side && !upper && row == 0 && abs(span.x + center - design.doorX) < (design.doorW + width) / 2 + 2 {
                            continue
                        }
                        let seq = 1013 * index + (side ? 397 : 0) + row * 13 + bay
                        glazing(span, side: side, along: center - width / 2, at: sill, width: width, height: head,
                                sequence: seq, plaster: plaster)
                        if !side && (upper || row > 0) && width >= 22 && !design.arcade && !drained
                            && bay == bays / 2 && (lush || hash(seq + 42) < 0.50) {
                            balcony(x: span.x + center - width / 2 - 5, y: span.y + span.d,
                                    z: sill - 5, width: width + 10, depth: 21)
                        }
                    }
                }
                if let tier = activity.ruin {
                    CityVoxelRuins.wall(&stack, span: span, bottom: bottom, side: side,
                                        seed: design.seed &+ UInt32(index * 43 + (side ? 13 : 0)), tier: tier, breach: breach)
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
                                      sequence: Int, plaster: UInt32, dormer: Bool = false) {
            if drained {
                CityVoxelRuins.window(&stack, span: span, side: side, x: x, z: z, width: width,
                                      height: height, sequence: sequence, breach: breach)
                return
            }
            let casing = mix(timber, paper, unknown ? 39 : 15)
            let lit = !unknown && activity.occupancy > 0
                && (sequence == 0 || hash(sequence + 181) < Double(activity.occupancy) * 0.245)
            let stalled = activity.isStalled
            let glass = lit ? (stalled ? 0xA3BAC4 : mix(windowGold, 0xffa851, activity.heat, 4))
                : (unknown ? 0x99a8ae : 0x496474)
            let emission: UInt8 = lit ? (stalled ? 45 : UInt8(124 + activity.heat * 21 + (sequence % 3) * 9)) : 0
            face(span, side: side, along: x - 2, at: z - 2, width: width + 4, height: height + 5, depth: 2, ink, ao: 75)
            face(span, side: side, along: x + 1, at: z + 1, width: width - 2, height: height - 2, offset: 2, depth: 1,
                 glass, .glass, emission: emission, ao: 34)
            if lit && !stalled {
                // Upper transom in shadow; brighter desk lamps below the rail.
                face(span, side: side, along: x + 1, at: z + height * 2 / 3, width: width - 2,
                     height: height / 3 - 1, offset: 3, depth: 1, 0xf39855, .glass, emission: emission - 22)
                face(span, side: side, along: x + 2, at: z + 2, width: width - 4,
                     height: max(2, height / 6), offset: 3, depth: 1, 0xffdc92, .glass, emission: emission + 24)
            }
            let lintel = mix(plaster, paper, 30)
            face(span, side: side, along: x - 4, at: z + height, width: width + 8, height: 4, depth: 6, lintel, .stone)
            face(span, side: side, along: x - 5, at: z - 3, width: width + 10, height: 4, depth: 8, lintel, .stone)
            face(span, side: side, along: x, at: z, width: 2, height: height, depth: 5, casing)
            face(span, side: side, along: x + width - 2, at: z, width: 2, height: height, depth: 5, casing)
            face(span, side: side, along: x + width / 2 - 1, at: z, width: 2, height: height, depth: 5, casing)
            face(span, side: side, along: x + 2, at: z + height * 63 / 100, width: width - 4, height: 2, depth: 5, casing)
            if !lit && !unknown && width > 14 {
                face(span, side: side, along: x + 4, at: z + height / 2 + 1, width: 3, height: max(2, height / 5 - 1),
                     offset: 3, depth: 1, 0x89a5ae, .glass)
            }
            if !dormer && !unknown && width > 19 && (lush || hash(sequence + 131) < 0.31) {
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
                face(span, side: side, along: x - 8, at: z + 1, width: 5, height: height - 1, depth: 4, 0x507464)
                face(span, side: side, along: x + width + 3, at: z + 1, width: 5, height: height - 1, depth: 4, 0x507464)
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
            let door: UInt32 = switch activity.state {
            case .allocated: 0x944f3c
            case .free: 0x3d5e54
            case .unknown: 0x899798
            default: 0x78634a
            }
            box(x + doorLeafInset, d + 5, z + 1, design.doorClearWidth, 3, h, door, .wood, ao: 44)
            for u in stride(from: 6, to: width - doorLeafInset, by: 6) {
                box(x + u, d + 8, z + 3, 1, 1, h - 5, mix(door, ink, 40), .wood)
            }
            box(x + width / 2 - 1, d + 8, z + h / 2 - 2, 3, 4, 3, brass, .metal)
            box(x - 7, d, slab, width + 14, 16, 3, stone, .stone)
            box(x - 5, d, slab + 3, width + 10, 11, 4, mix(stone, paper, 24), .stone)
            box(x - 4, d, slab + 7, width + 8, 7, 5, mix(stone, paper, 36), .stone)

            if !unknown {
                let p = design.doorLamp
                lantern(x: Int(p.x), y: Int(p.y), z: Int(p.z),
                        color: activity.isStalled ? 0x91AAB8 : gold, wide: false)
            }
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
            let accent: UInt32 = switch variant % 3 {
            case 0: 0xb14d39
            case 1: 0x40776c
            default: 0x526e93
            }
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

        private mutating func lantern(x: Int, y: Int, z: Int, color: UInt32, wide: Bool) {
            if wide {
                // The owner's beacon has its own gilded cage and flared cap.
                box(x - 11, y - 11, z - 12, 22, 22, 4, timber, .wood)
                box(x - 10, y - 10, z - 8, 20, 20, 2, 0xe8a644, .metal)
                box(x - 7, y - 7, z - 6, 14, 14, 15, color, .glass, emission: 242)
                for u in [-9, 6] {
                    for v in [-9, 6] { box(x + u, y + v, z - 6, 3, 3, 15, brass, .metal) }
                }
                for n in 0..<4 {
                    let r = 12 - n * 3
                    box(x - r, y - r, z + 9 + n * 2, r * 2, r * 2, 2,
                        n == 0 ? 0x805133 : 0xe3a241, .metal)
                }
                return
            }
            let size = 8
            box(x - size / 2, y - size / 2, z - 6, size, size, 3, iron, .metal)
            box(x - size / 2 + 1, y - size / 2 + 1, z - 3, size - 2, size - 2, 8, color, .glass,
                emission: activity.isStalled ? 35 : 215)
            box(x - size / 2 - 1, y - size / 2 - 1, z + 5, size + 2, size + 2, 3, timber, .wood)
            for ox in [-size / 2, size / 2 - 1] {
                box(x + ox, y + size / 2 - 1, z - 3, 1, 1, 8, iron, .metal)
            }
            box(x - 1, y - 1, z + 8, 2, 2, 3, brass, .metal)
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
            let minSpan = min(span.w, span.d)
            let primary = design.turret ? 44 : 27
            // A thriving plot's plain gable grows a full cross-gable where its
            // first dormer would sit; a mansard grows a second dormer instead.
            let crossGabled = era >= .thriving && !design.mansard
            if crossGabled { crossGable(span, rise: rise, offset: primary) }
            if minSpan > 82 && (design.district != .hamlet || variant % 2 == 0) {
                if !crossGabled { dormer(span, rise: rise, offset: primary) }
                if !design.masonry && minSpan > 142 && (design.gambrel || design.mansard) {
                    dormer(span, rise: rise, offset: 73)
                } else if era >= .thriving && design.mansard && minSpan > 100 {
                    dormer(span, rise: rise, offset: 73)
                }
            }
        }

        /// A street-facing gable wing crossing the main ridge, with its own
        /// slate courses, verge boards and a gable window.
        private mutating func crossGable(_ roof: RoofSpan, rise: Int, offset: Int) {
            let along = design.ridgeAlongX ? roof.w : roof.d
            let width = min(56, max(26, along * 34 / 100))
            let center = min(along - width / 2 - 4, max(width / 2 + 4, along * offset / 100))
            let span: RoofSpan = design.ridgeAlongX
                ? RoofSpan(x: roof.x + center - width / 2, y: roof.y + roof.d / 2, w: width, d: roof.d - roof.d / 2, z: roof.z)
                : RoofSpan(x: roof.x + roof.w / 2, y: roof.y + center - width / 2, w: roof.w - roof.w / 2, d: width, z: roof.z)
            let peak = min(rise, max(14, width * 55 / 100))
            gable(span, alongX: !design.ridgeAlongX, rise: peak, overhang: 6, textured: true)
            let windowHeight = min(18, peak - 6)
            guard windowHeight >= 8 else { return }
            glazing(span, side: !design.ridgeAlongX, along: width / 2 - 7, at: roof.z + 3, width: 14,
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
            let lit = !unknown && !drained && activity.occupancy > 0
            for v in -r...r {
                let half = Int(Double(r * r - v * v).squareRoot())
                box(x - half, y, z + v, half * 2 + 1, 6, 1, brass, .metal)
                if abs(v) <= r - 3 {
                    let inside = Int(Double((r - 3) * (r - 3) - v * v).squareRoot())
                    box(x - inside, y + 6, z + v, inside * 2 + 1, 1, 1,
                        lit && !activity.isStalled ? windowGold : paper,
                        .glass, emission: lit && !activity.isStalled ? 149 : 0)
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
                for u in [-r + 4, r - 8] {
                    for v in [-r + 4, r - 8] { box(x + u, y + v, base, 5, 5, 26, timber, .wood) }
                }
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
            let run = alongX ? span.d : span.w
            let length = alongX ? span.w : span.d
            let brokenPitch = textured && design.gambrel
            let rowSize = textured && !brokenPitch ? 7 : 5
            let ridgeStep = design.gableRidgeStep(run: run, rise: rise, textured: textured)
            for cross in stride(from: -overhang, to: run + overhang, by: rowSize) {
                let band = min(rowSize, run + overhang - cross)
                let center = cross + band / 2
                let h = brokenPitch ? design.profile(center, run: run, peak: rise)
                    : max(0, rise - abs(2 * center - run) * rise / run)
                let steep = brokenPitch && min(center, run - center) <= run / 6
                let step = steep ? max(2, rise * rowSize * 9 / (run * 2)) : ridgeStep
                let tilt = Float(step) / Float(rowSize)
                let core = max(0, cross)
                let coreWidth = min(run, cross + band) - core
                if alongX {
                    box(span.x, span.y + core, span.z - 2, length, coreWidth, h + 3, wall, .stone)
                } else {
                    box(span.x + core, span.y, span.z - 2, coreWidth, length, h + 3, wall, .stone)
                }
                let bend: Float = center > run / 2 ? tilt : -tilt
                let normal = alongX ? SIMD3<Float>(0, bend, 1) : SIMD3<Float>(bend, 0, 1)
                let base = mix(slate, paper, (cross + overhang).isMultiple(of: rowSize * 2) ? 13 : 3)
                let roofZ = span.z + h
                if alongX {
                    box(span.x - overhang, span.y + cross, roofZ, length + overhang * 2, band, step + 4, base, .slate, normal: normal)
                } else {
                    box(span.x + cross, span.y - overhang, roofZ, band, length + overhang * 2, step + 4, base, .slate, normal: normal)
                }
                guard textured else { continue }
                // Carved verge boards and a narrow copper lip follow the
                // stair-stepped roof edge instead of shading it as a slope.
                let verge = mix(timber, paper, 24)
                if alongX {
                    box(span.x + length + overhang, span.y + cross, roofZ - 3, 2, band, step + 7, verge, .wood)
                    box(span.x + length + overhang, span.y + cross, roofZ + step + 3, 3, band, 2, brass, .metal)
                } else {
                    box(span.x + cross, span.y + length + overhang, roofZ - 3, band, 2, step + 7, verge, .wood)
                    box(span.x + cross, span.y + length + overhang, roofZ + step + 3, band, 3, 2, brass, .metal)
                }
                // Small staggered chips rather than a uniform speckle filter.
                let offset = ((cross + overhang) / rowSize).isMultiple(of: 2) ? -overhang + 3 : -overhang + 9
                for p in stride(from: offset, to: length + overhang - 2, by: 14) {
                    let tint = Int(hash(p + cross * 29 + 763) * 22)
                    let cut = min(5 + tint % 5, length + overhang - p)
                    if alongX {
                        box(span.x + p, span.y + cross + 1, roofZ + step + 4, cut, min(3, band - 1), 1,
                            mix(base, paper, tint), .slate, normal: normal)
                    } else {
                        box(span.x + cross + 1, span.y + p, roofZ + step + 4, min(3, band - 1), cut, 1,
                            mix(base, paper, tint), .slate, normal: normal)
                    }
                }
            }
            let ridge = mix(slate, design.district == .metropolis ? 0x8fb6a5 : paper, 27)
            if alongX {
                box(span.x - overhang - 1, span.y + span.d / 2 - 3, span.z + rise + ridgeStep + 2,
                    span.w + overhang * 2 + 2, 7, 4, ridge, .slate)
                box(span.x - overhang, span.y - overhang, span.z - 2, span.w + overhang * 2, 4, 5, timber, .wood)
                box(span.x - overhang, span.y + span.d + overhang - 4, span.z - 2, span.w + overhang * 2, 4, 5, timber, .wood)
            } else {
                box(span.x + span.w / 2 - 3, span.y - overhang - 1, span.z + rise + ridgeStep + 2,
                    7, span.d + overhang * 2 + 2, 4, ridge, .slate)
                box(span.x - overhang, span.y - overhang, span.z - 2, 4, span.d + overhang * 2, 5, timber, .wood)
                box(span.x + span.w + overhang - 4, span.y - overhang, span.z - 2, 4, span.d + overhang * 2, 5, timber, .wood)
            }
        }

        private mutating func dormer(_ roof: RoofSpan, rise: Int, offset: Int) {
            let width = min(35, (design.ridgeAlongX ? roof.w : roof.d) / 4)
            let steep = design.mansard || design.gambrel
            let foot = roof.z + (steep ? rise / 2 : rise / 3)
            let dormer: RoofSpan
            if design.ridgeAlongX {
                dormer = RoofSpan(x: roof.x + roof.w * offset / 100 - width / 2,
                                  y: roof.y + roof.d * 67 / 100, w: width, d: roof.d * 24 / 100, z: foot + 28)
            } else {
                dormer = RoofSpan(x: roof.x + roof.w * 67 / 100,
                                  y: roof.y + roof.d * offset / 100 - width / 2, w: roof.w * 24 / 100, d: width, z: foot + 28)
            }
            box(dormer.x, dormer.y, roof.z, dormer.w, dormer.d, dormer.z - roof.z, mix(wall, paper, 21), .stone)
            glazing(dormer, side: !design.ridgeAlongX, along: 6, at: foot + 5, width: width - 12, height: 19,
                    sequence: 609 + offset, plaster: wall, dormer: true)
            if design.gambrel || variant == 3 {
                ledge(dormer, depth: 3)
                box(dormer.x - 4, dormer.y - 4, dormer.z + 2, dormer.w + 8, dormer.d + 8, 4, slate, .slate)
            } else {
                gable(dormer, alongX: !design.ridgeAlongX, rise: 13, overhang: 5, textured: false)
            }
        }

        mutating func equipment(_ roof: RoofSpan, fixtures: [RoofFixture]) {
            let vent = design.chimney(on: roof)
            chimney(x: vent.x, y: vent.y, from: roof.z + design.rise(of: roof) / 2, to: vent.z)
            for index in 0..<design.coolerCount {
                let p = design.cooler(on: roof, index: index)
                cooler(x: p.x, y: p.y, z: p.z)
            }
            var hasMast = false
            let mastAllowed = era < .thriving || !design.crownDisplacesMast(on: roof)
            for fixture in fixtures {
                switch fixture {
                case let .antennaMast(height):
                    if mastAllowed { mast(on: roof, height: min(82, max(38, units(height)))) }
                    hasMast = true
                case let .waterTower(dx, dy):
                    let p = roofFixturePoint(roof, design: design, dx: dx, dy: dy)
                    cistern(x: p.x, y: p.y, z: p.z)
                case let .acUnit(dx, dy):
                    let p = roofFixturePoint(roof, design: design, dx: dx, dy: dy)
                    cooler(x: p.x, y: p.y, z: p.z)
                case let .smokestack(dx, dy):
                    let p = roofFixturePoint(roof, design: design, dx: dx, dy: dy)
                    if abs(p.x - vent.x) + abs(p.y - vent.y) > 28 {
                        chimney(x: p.x, y: p.y, from: p.z - 5, to: p.z + 24)
                    }
                case let .radarDish(dx, dy):
                    let p = roofFixturePoint(roof, design: design, dx: dx, dy: dy)
                    box(p.x - 3, p.y - 3, p.z, 6, 6, radarPedestalHeight, iron, .metal)
                }
            }
            if design.district == .metropolis && !hasMast && mastAllowed { mast(on: roof, height: 49 + (variant % 6) * 4) }
            if activity.owner {
                let p = design.ownerLamp(on: roof)
                let foot = roof.z + design.roofSlope(atX: p.x, y: p.y, on: roof) - 3
                box(p.x - 2, p.y - 2, foot, 4, 4, p.z - foot - 3, brass, .metal)
                lantern(x: p.x, y: p.y, z: p.z, color: 0xffb43b, wide: true)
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
            let fins = mix(0x75969b, 0xdd864b, activity.heat, 4)
            for u in [-5, 5] {
                octagon(x: x + u, y: y, z: z + 14, r: 5, h: 1, color: ink, material: .metal)
                box(x + u - 4, y - 1, z + 15, 8, 2, 1, fins, .metal)
                box(x + u - 1, y - 4, z + 15, 2, 8, 1, fins, .metal)
                box(x + u - 1, y - 1, z + 16, 3, 3, 1, iron, .metal)
            }
            for slat in 0..<3 {
                box(x - 7, y + 7, z + 3 + slat * 3, 12, 1, 1, ink, .metal)
                box(x + 10, y - 5, z + 3 + slat * 3, 1, 10, 1, fins, .metal)
            }
            let running = activity.state == .allocated && !activity.isStalled
            box(x + 6, y + 8, z + 4, 3, 2, 2, running ? 0x7bc7a7 : 0x75827b, .metal,
                emission: running ? 70 : 0)
        }

        private mutating func mast(on roof: RoofSpan, height: Int) {
            let (x, y) = design.mastPoint(on: roof)
            let z = roof.z + design.roofSlope(atX: x, y: y, on: roof) - 2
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
            box(x - 2, y - 2, z + height - 3, 5, 5, 4, 0xec7950, .glass, emission: 105)
        }

        /// Runtime-era dressing: kickoff scaffolding and crates, settling
        /// courtyard walls and awnings, campus coolers and antennas, a
        /// thriving cupola and the citadel's lit spire.
        mutating func eraLayers(_ roof: RoofSpan, fixtures: [RoofFixture]) {
            guard era > .idle, !unknown, activity.state != .building else { return }
            if era == .kickoff {
                guard !drained else { return }
                crates()
                return
            }
            courtyard()
            guard era >= .campus else { return }
            let crowned = era >= .thriving
            if design.coolerCount < 2 {
                let p = design.cooler(on: roof, index: design.coolerCount)
                cooler(x: p.x, y: p.y, z: p.z)
            }
            let hasMast = design.district == .metropolis || fixtures.contains {
                if case .antennaMast = $0 { return true }
                return false
            }
            if !hasMast && !crowned { mast(on: roof, height: 40 + (variant % 4) * 3) }
            guard crowned else { return }
            let crown = design.crown(on: roof)
            if !crown.tower { cupola(crown) }
            if era == .citadel { spire(crown, top: design.spireTop(on: roof)) }
        }

        /// Stacked supply crates on a pallet beside the new scaffold.
        private mutating func crates() {
            let x = w + 1, y = d - 9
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
            guard !design.arcade else { return }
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
            let lit = !drained && activity.occupancy > 0
            let glass: UInt32 = lit ? (activity.isStalled ? 0xA3BAC4 : windowGold) : 0x496474
            let emission: UInt8 = lit ? (activity.isStalled ? 40 : 160) : 0
            box(x - 3, y + 7, drum + 3, 6, 2, 8, glass, .glass, emission: emission)
            box(x + 7, y - 3, drum + 3, 2, 6, 8, glass, .glass, emission: emission)
            for u in [-8, 6] {
                for v in [-8, 6] { box(x + u, y + v, drum, 2, 2, 14, timber, .wood) }
            }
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
            box(x - 4, y - 4, lantern + 2, 8, 8, 8, activity.isStalled ? 0x91AAB8 : beaconGold,
                .glass, emission: activity.isStalled ? 35 : 252)
            for u in [-5, 3] {
                for v in [-5, 3] { box(x + u, y + v, lantern + 2, 2, 2, 8, brass, .metal) }
            }
            box(x - 6, y - 6, lantern + 10, 12, 12, 2, 0x805133, .metal)
            box(x - 4, y - 4, lantern + 12, 8, 8, 2, 0xe3a241, .metal)
            box(x - 1, y - 1, lantern + 14, 3, 3, top - lantern - 14, brass, .metal)
        }

        private mutating func cistern(x: Int, y: Int, z: Int) {
            for dx in [-7, 5] {
                for dy in [-7, 5] { box(x + dx, y + dy, z - 5, 3, 3, 15, timber, .wood) }
            }
            box(x - 9, y - 8, z + 8, 18, 16, 17, 0xa98459, .wood)
            box(x - 10, y - 9, z + 12, 20, 18, 2, iron, .metal)
            box(x - 10, y - 9, z + 21, 20, 18, 2, iron, .metal)
            box(x - 10, y - 9, z + 25, 20, 18, 2, slate, .slate)
            box(x - 7, y - 6, z + 27, 14, 12, 3, mix(slate, paper, 23), .slate)
        }

        /// A landed density tier is an occupied building, not a permanent skin
        /// of construction wrap. Finish the visible storeys and cap their roof
        /// without placing the final tower's rooftop equipment too early.
        mutating func settledTiers(_ building: BuildingSpec, height: Int) {
            var roof = design.tier(inset: 0, z: slab + height)
            for (index, tier) in building.tiers.enumerated() {
                let top = Int((CGFloat(design.height) * tier.f1).rounded())
                guard top <= height else { break }
                if index > 0 { terrace(roof, depth: 3 + index) }
                roof = design.tier(inset: tier.inset, z: slab + top)
                let bottom = max(plinth, Int((CGFloat(design.height) * tier.f0).rounded()))
                storey(roof, bottom: slab + bottom, index: index)
            }
            entry()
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
                for u in [site.liftX + 1, site.liftX + site.liftWidth - 5] {
                    member(u, 0, cap, 4, outer + 3, 4, color, .metal)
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
                let lo = level % 2 == 0 ? a : site.middle
                let hi = level % 2 == 0 ? site.middle : b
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
