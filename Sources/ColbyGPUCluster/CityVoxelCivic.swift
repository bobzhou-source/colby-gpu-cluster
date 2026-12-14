import CoreGraphics
import Foundation
import SwiftUI
import simd

/// Civic halls and memory silos as scale-1 stacks (36 texels per world unit),
/// built on the `CivicArchetype` masses so stamps, hit boxes and machinery
/// anchors agree. A hall stack pivots on the centre of its hall union; the
/// silo on its own footprint centre. Camera faces are +x and +y.
enum CityVoxelCivic {
    /// Workshop server rack, lot-local: on the forecourt between the front
    /// trees and the silo, clear of the sheds.
    static let workshopRackSpot = CGPoint(x: 16.2, y: 14.3)

    /// Walls stand this many texels inside their footprint; plinths, cornices,
    /// eaves and sills reach the footprint edge.
    static let inset = 3

    static let lanternRadius: Float = 2.4 * Float(CityScale.groundTexelsPerWorldUnit)
    static let lanternPower: Float = 1.3

    // MARK: Looks

    struct HallLook {
        enum Entrance: String { case shut, open, lit }

        let state: CalmCityStyle.BuildingState
        /// Quarters (0...4) of the glazing that glow: the CPU bucket while allocated.
        let lit: Int
        let entrance: Entrance
        let windowLight: CityWindowLight
        let ruin: RuinTier?
        let warning: Int

        init(state: CalmCityStyle.BuildingState, lit: Int, entrance: Entrance,
             ruin: RuinTier? = nil, warning: Int = 0, windowLight: CityWindowLight = .night) {
            self.state = state
            let dark = state == .drained || ruin?.dark == true
            self.lit = !windowLight.isOn || dark ? 0 : ruin == .quarantined ? min(1, warning) : lit
            self.entrance = ruin != nil || state == .drained || (entrance == .lit && !windowLight.isOn) ? .shut : entrance
            self.windowLight = windowLight
            self.ruin = ruin
            self.warning = warning
        }

        init(plot: CityPlot, ruin: RuinTier?, warning: Int, windowLight: CityWindowLight) {
            let state = CalmCityStyle.buildingState(for: plot)
            self.init(state: state,
                      lit: state == .allocated ? min(4, max(0, plot.cpuBucket ?? 0)) : 0,
                      entrance: plot.mode == .lit ? .lit : plot.mode == .vacant ? .open : .shut,
                      ruin: ruin, warning: warning, windowLight: windowLight)
        }

        func key(_ type: CivicArchetype) -> String {
            let glow = lit > 0 || entrance == .lit ? windowLight.bucket : 0
            return "civic.hall.\(type.rawValue).\(state.rawValue).l\(lit).\(entrance.rawValue).g\(glow).r\(ruin?.rawValue ?? -1).\(warning)"
        }
    }

    struct SiloLook {
        let state: CalmCityStyle.BuildingState
        /// Memory gauge fill in quarters (0...4).
        let memory: Int
        /// Lantern glow step (0...8), quantized from twilight/night.
        let lantern: Int
        let windowLight: CityWindowLight
        let ruin: RuinTier?
        let warning: Int

        init(state: CalmCityStyle.BuildingState, memory: Int, lantern: Int,
             ruin: RuinTier? = nil, warning: Int = 0, windowLight: CityWindowLight = .night) {
            self.state = state
            self.memory = state == .drained || ruin != nil ? 0 : memory
            self.lantern = !windowLight.isOn || state == .drained || ruin?.dark == true ? 0
                : ruin == .quarantined ? min(lantern, warning) : lantern
            self.windowLight = windowLight
            self.ruin = ruin
            self.warning = warning
        }

        init(plot: CityPlot, ruin: RuinTier?, warning: Int, windowLight: CityWindowLight) {
            self.init(state: CalmCityStyle.buildingState(for: plot),
                      memory: min(4, max(0, plot.memoryBucket ?? 0)), lantern: windowLight.bucket * 2,
                      ruin: ruin, warning: warning, windowLight: windowLight)
        }

        func key(_ type: CivicArchetype) -> String {
            let glass = (state == .allocated && ruin == nil) || memory > 0 || lantern > 0 ? windowLight.bucket : 0
            return "civic.silo.\(type.rawValue).\(state.rawValue).m\(memory).g\(lantern).l\(glass).r\(ruin?.rawValue ?? -1).\(warning)"
        }
    }

    // MARK: Layout

    static func hallFootprint(_ type: CivicArchetype) -> CGRect {
        type.halls.reduce(CGRect.null) { $0.union($1.footprint) }
    }

    static func hallPivot(_ type: CivicArchetype) -> CGPoint {
        let union = hallFootprint(type)
        return CGPoint(x: union.midX, y: union.midY)
    }

    static func siloPivot(_ type: CivicArchetype) -> CGPoint {
        CGPoint(x: type.silo.footprint.midX, y: type.silo.footprint.midY)
    }

    static func siloRadius(_ type: CivicArchetype) -> Int { CityScale.texels(type.silo.w / 2) }

    /// A doorway in the camera-facing +y wall of `type.halls[mass]`.
    struct Door {
        enum Style { case panel, roller, arch }

        let mass: Int
        /// Lot-local x of the doorway centre.
        let centerX: CGFloat
        /// Clear opening in texels; the transom and surround sit above it.
        let width: Int
        let height: Int
        let style: Style
    }

    static func doors(_ type: CivicArchetype) -> [Door] {
        switch type {
        case .assembly:
            [Door(mass: 0, centerX: 14, width: 40, height: 52, style: .panel),
             Door(mass: 1, centerX: 6, width: 26, height: 40, style: .panel)]
        case .workshop:
            [Door(mass: 0, centerX: 6.25, width: 72, height: 56, style: .roller),
             Door(mass: 1, centerX: 15.75, width: 72, height: 56, style: .roller)]
        case .courtyard:
            [Door(mass: 0, centerX: 11, width: 30, height: 46, style: .arch),
             Door(mass: 1, centerX: 4.3, width: 28, height: 44, style: .arch),
             Door(mass: 2, centerX: 17.7, width: 28, height: 44, style: .arch)]
        }
    }

    /// Silo doorway on its +y side, centred on the pivot.
    static let siloDoor = (width: 18, height: 34)

    /// Lantern mounts beside the silo door: lantern-glass centre x, back y and
    /// bottom z, texels about the silo pivot.
    static func siloLanternMounts(_ type: CivicArchetype) -> [(x: Int, y: Int, z: Int)] {
        let radius = siloRadius(type), body = radius - inset
        let x = siloDoor.width / 2 + 8
        let y = min(radius - 6, chord(body, x) - 1)
        let z = 5 + siloDoor.height - 6
        return [(-x, y, z), (x, y, z)]
    }

    /// Silo lanterns as lights in texels about `pivot` (lot-local).
    static func siloLanternLights(_ type: CivicArchetype, from pivot: CGPoint, power: Float = lanternPower) -> [CityPixelLight] {
        guard power > 0 else { return [] }
        let silo = siloPivot(type)
        let density = CityScale.groundTexelsPerWorldUnit
        let shift = SIMD3(Float((silo.x - pivot.x) * density), Float((silo.y - pivot.y) * density), 0)
        return siloLanternMounts(type).map { mount in
            CityPixelLight(position: shift + SIMD3(Float(mount.x) + 0.5, Float(mount.y) + 2.5, Float(mount.z) + 4),
                           color: CityVoxelProps.lanternLightColor, radius: lanternRadius, intensity: power)
        }
    }

    // MARK: Models

    static func hall(_ type: CivicArchetype, look: HallLook, courtyardWing: Int? = nil) -> CityVoxelStack {
        let pivot = hallPivot(type)
        let parts = type.halls.map { Part($0, pivot: pivot) }
        if look.ruin == .collapsed {
            var stack = CityVoxelStack()
            let source = ruinHallIndex(type)
            for (index, part) in parts.enumerated() where courtyardWing == nil || courtyardWing == index {
                collapse(part, type: type, index: index).dress(&stack, details: index == source)
            }
            return stack
        }
        var mason = Mason(state: look.state, lit: look.lit, seed: seed(type), ruin: look.ruin,
                          warning: look.warning, windowLight: look.windowLight)
        let doorways = doors(type).map { door in
            (door: door, along: CityScale.texels(door.centerX - pivot.x) - parts[door.mass].s.x)
        }
        switch type {
        case .assembly:
            let chimney = type.chimney.map { Part($0, pivot: pivot) }
            mason.assembly(hall: parts[0], annex: parts[1], chimney: chimney, teeth: type.paneCount,
                           doors: doorways, entrance: look.entrance, pivot: pivot)
        case .workshop:
            let chimney = type.chimney.map { Part($0, pivot: pivot) }
            mason.workshop(sheds: [parts[0], parts[1]], link: parts[2], chimney: chimney,
                           doors: doorways, entrance: look.entrance)
        case .courtyard:
            for index in parts.indices where courtyardWing == nil || index == courtyardWing {
                mason.courtyardWing(index, parts: parts, doors: doorways, entrance: look.entrance,
                                    pivot: pivot, top: CityScale.texels(type.maxHeight))
            }
        }
        return mason.stack
    }

    static func ruinHallIndex(_ type: CivicArchetype) -> Int {
        switch type {
        case .assembly: 0
        case .workshop: 1
        case .courtyard: 2
        }
    }

    private static func collapse(_ part: Part, type: CivicArchetype, index: Int) -> CityVoxelRuins.Collapse {
        CityVoxelRuins.Collapse(span: part.ruinSpan, bottom: 0,
                               seed: UInt32(truncatingIfNeeded: seed(type) + index * 829))
    }

    static func ruinAshAnchor(_ type: CivicArchetype, tier: RuinTier) -> CityWorldAnchor {
        let pivot = hallPivot(type)
        let index = ruinHallIndex(type)
        let part = Part(type.halls[index], pivot: pivot)
        let mouth: SIMD3<Int>
        switch tier {
        case .collapsed: mouth = collapse(part, type: type, index: index).ashMouth
        case .abandoned: mouth = SIMD3(part.s.x + part.s.w / 4, part.s.maxY + 2, part.eave - 6)
        case .quarantined:
            if let chimney = type.chimney {
                mouth = SIMD3(CityScale.texels(chimney.x + chimney.w / 2 - pivot.x),
                              CityScale.texels(chimney.y + chimney.d / 2 - pivot.y), CityScale.texels(chimney.roofH))
            } else {
                mouth = SIMD3(part.s.x + part.s.w / 2, part.s.y + part.s.d / 2, part.eave)
            }
        }
        return CityWorldAnchor(x: pivot.x + CityScale.world(mouth.x), y: pivot.y + CityScale.world(mouth.y),
                               z: CityScale.world(mouth.z))
    }

    static func silo(_ type: CivicArchetype, look: SiloLook) -> CityVoxelStack {
        var mason = Mason(state: look.state, lit: 0, seed: seed(type) + 1, ruin: look.ruin,
                          warning: look.warning, windowLight: look.windowLight)
        mason.silo(type.silo, radius: siloRadius(type), look: look, lanterns: siloLanternMounts(type))
        return mason.stack
    }

    // MARK: Placement audit

    static let trunkClearance: CGFloat = 0.5
    static let propClearance: CGFloat = 0.25

    /// Hall and silo footprints that overlap a tree trunk (plus clearance),
    /// the courtyard fountain or the workshop rack.
    @MainActor
    static func placementViolations(for plot: CityPlot) -> [String] {
        let type = plot.civicArchetype
        let masses = type.halls.map(\.footprint) + [type.silo.footprint]
        var obstacles: [(label: String, rect: CGRect)] = plot.trees.map { tree in
            let local = Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size)
            let radius = CityVoxelTree.model(for: local, lollipop: tree.y >= plot.y + 12).trunkRadius(local) + trunkClearance
            return ("tree@\(local.x),\(local.y)",
                    CGRect(x: local.x - radius, y: local.y - radius, width: 2 * radius, height: 2 * radius))
        }
        if type == .workshop {
            let half = CityScale.Prop.serverRack.length / 2 + propClearance
            obstacles.append(("rack", CGRect(x: workshopRackSpot.x - half, y: workshopRackSpot.y - half,
                                             width: 2 * half, height: 2 * half)))
        }
        if type == .courtyard {
            let center = CityRenderer.civicFountainCenter
            let half = CityScale.Prop.fountain.length / 2 + propClearance
            obstacles.append(("fountain", CGRect(x: center.x - half, y: center.y - half, width: 2 * half, height: 2 * half)))
        }
        return obstacles.flatMap { obstacle in
            masses.enumerated().compactMap { index, mass in
                mass.intersects(obstacle.rect)
                    ? "\(plot.id) \(type.rawValue) mass \(index) overlaps \(obstacle.label)" : nil
            }
        }
    }

    @MainActor
    static func auditPlacement(scape: CityScape) -> Int {
        let civic = scape.sortedPlots.filter(\.isCivic)
        let violations = civic.flatMap(placementViolations(for:))
        for violation in violations { print("placement-audit VIOLATION: civic \(violation)") }
        print("placement-audit: \(civic.count) civic plots, violations=\(violations.count)")
        return violations.count
    }

    // MARK: Helpers

    fileprivate static func seed(_ type: CivicArchetype) -> Int {
        switch type {
        case .assembly: 11
        case .workshop: 23
        case .courtyard: 37
        }
    }

    /// Half chord of a texel circle `radius` at offset `x` from its centre.
    fileprivate static func chord(_ radius: Int, _ x: Int) -> Int {
        Int(Float(max(0, radius * radius - x * x)).squareRoot().rounded())
    }

    fileprivate static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
            return UInt32((x + (y - x) * t).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    fileprivate static func hex(_ color: RGB) -> UInt32 {
        UInt32(color.r.rounded()) << 16 | UInt32(color.g.rounded()) << 8 | UInt32(color.b.rounded())
    }
}

private enum Palette {
    static let ink: UInt32 = 0x2B2E3F
    static let paper: UInt32 = 0xF4ECDB
    static let trim: UInt32 = 0xE9DEC8
    static let trimLight: UInt32 = 0xF4EBD8
    static let cornice: UInt32 = 0xD3C5AB
    static let plinth: UInt32 = 0x7A726B
    static let plinthCap: UInt32 = 0x988E84
    static let slate: UInt32 = 0x46546C
    static let slateLight: UInt32 = 0x53637B
    static let zinc: UInt32 = 0x98A2A6
    static let zincDark: UInt32 = 0x6E787E
    static let coolGlass: UInt32 = 0x557587
    static let skyGlass: UInt32 = 0x6F8C99
    static let glint: UInt32 = 0x93AEB5
    static let lampGlass: UInt32 = 0xFFBE62
    static let lampCore: UInt32 = 0xFFDC92
    static let marigold: UInt32 = 0xE4AA46
    static let leaf: UInt32 = 0x7B4E35
    static let leafDark: UInt32 = 0x64402C
    static let slat: UInt32 = 0x868D93
    static let slatDark: UInt32 = 0x737A80
    static let shutterGreen: UInt32 = 0x557A68
    static let board: UInt32 = 0xA27A52
    static let interior: UInt32 = 0x302E3A
    static let soot: UInt32 = 0x1F2028
    static let hoop: UInt32 = 0x5C5F69
    static let fog: UInt32 = 0x8D9BA6
    static let gaugeEmpty: UInt32 = 0x24303A
    /// Gauge fill per memory bucket 1...4: cyan, sea green, amber-yellow, amber.
    static let gauge: [UInt32] = [0x5FE3E0, 0x7EE3B0, 0xFFC65A, 0xFF9E3D]
}

/// A mass in texels about the stack pivot.
private struct Span {
    let x: Int, y: Int, w: Int, d: Int
    var maxX: Int { x + w }
    var maxY: Int { y + d }

    func ruinFace(side: Bool, inset: Int, z: Int) -> CityVoxelBuildings.RoofSpan {
        .init(x: x, y: y, w: w - (side ? inset : 0), d: d - (side ? 0 : inset), z: z)
    }
}

private struct Part {
    let s: Span
    let eave: Int
    let top: Int
    let facade: UInt32
    var ruinSpan: CityVoxelBuildings.RoofSpan { .init(x: s.x, y: s.y, w: s.w, d: s.d, z: eave) }

    init(_ mass: CivicMass, pivot: CGPoint) {
        let x0 = CityScale.texels(mass.x - pivot.x), y0 = CityScale.texels(mass.y - pivot.y)
        s = Span(x: x0, y: y0,
                 w: CityScale.texels(mass.x + mass.w - pivot.x) - x0,
                 d: CityScale.texels(mass.y + mass.d - pivot.y) - y0)
        eave = CityScale.texels(mass.h)
        top = CityScale.texels(mass.roofH)
        facade = CityVoxelCivic.hex(mass.facade)
    }
}

private struct Mason {
    typealias Doorway = (door: CityVoxelCivic.Door, along: Int)

    var stack = CityVoxelStack()
    let state: CalmCityStyle.BuildingState
    let lit: Int
    let seed: Int
    var pane = 0

    private let inset = CityVoxelCivic.inset

    let ruin: RuinTier?
    let warning: Int

    let windowLight: CityWindowLight

    init(state: CalmCityStyle.BuildingState, lit: Int, seed: Int, ruin: RuinTier?, warning: Int,
         windowLight: CityWindowLight) {
        self.state = state
        self.lit = lit
        self.seed = seed
        self.ruin = ruin
        self.warning = warning
        self.windowLight = windowLight
    }

    private func glass(_ lit: Bool, reflective: UInt32 = Palette.coolGlass, warm: UInt32 = Palette.lampGlass) -> UInt32 {
        lit ? windowLight.color(reflective: reflective, warm: warm) : reflective
    }

    private var shut: Bool { ruin?.dark == true }

    mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                      _ material: CityVoxelMaterial = .stone, emission: UInt8 = 0,
                      normal: SIMD3<Float>? = nil, ao: UInt8 = 0) {
        guard w > 0, d > 0, h > 0 else { return }
        let tone: UInt32
        let glow: UInt8
        if shut {
            tone = CityVoxelCivic.mix(color, CityVoxelRuins.cavity, material == .glass ? 0.65 : 0.32)
            glow = 0
        } else if ruin == .quarantined {
            tone = CityVoxelCivic.mix(color, Palette.fog, 0.17)
            glow = UInt8(Int(emission) * warning / 8)
        } else {
            tone = state == .unknown ? CityVoxelCivic.mix(color, Palette.fog, 0.5) : color
            glow = state == .drained ? 0 : emission
        }
        stack.box(x, y, z, w, d, h, tone, material: material, emission: glow, normal: normal, ao: ao)
    }

    /// The next glazing pane; `lit` quarters of all panes glow, picked by a
    /// stable hash so more load only ever adds lit panes.
    mutating func nextPaneLit() -> Bool {
        defer { pane += 1 }
        return lit > 0 && CityRandom.hashFraction(seed, pane) < Double(lit) / 4
    }

    /// A box against a camera wall (`side`: the +x wall, else +y). `along`
    /// runs from the mass's low corner; `out` counts texels proud of the wall.
    mutating func face(_ s: Span, _ side: Bool, _ along: Int, _ z: Int, _ width: Int, _ height: Int,
                       out: Int = 0, depth: Int = 1, _ color: UInt32, _ material: CityVoxelMaterial = .stone,
                       emission: UInt8 = 0, ao: UInt8 = 0) {
        let plane = (side ? s.maxX : s.maxY) - inset + out
        if side {
            box(plane, s.y + along, z, depth, width, height, color, material, emission: emission, ao: ao)
        } else {
            box(s.x + along, plane, z, width, depth, height, color, material, emission: emission, ao: ao)
        }
    }

    // MARK: Walls

    mutating func shell(_ part: Part, quoins: Bool) {
        let s = part.s, eave = part.eave
        box(s.x, s.y, 0, s.w, s.d, 5, Palette.plinth, ao: 70)
        box(s.x + 1, s.y + 1, 5, s.w - 2, s.d - 2, 1, Palette.plinthCap)
        box(s.x + inset, s.y + inset, 6, s.w - 2 * inset, s.d - 2 * inset, eave - 6, part.facade)
        masonry(part, side: false)
        masonry(part, side: true)
        if quoins { self.quoins(s, eave: eave, color: CityVoxelCivic.mix(part.facade, Palette.paper, 0.55)) }
        box(s.x + 1, s.y + 1, eave - 6, s.w - 2, s.d - 2, 3, CityVoxelCivic.mix(part.facade, Palette.paper, 0.3))
        box(s.x, s.y, eave - 3, s.w, s.d, 3, Palette.cornice)
        if let ruin {
            for side in [false, true] {
                CityVoxelRuins.wall(&stack, span: s.ruinFace(side: side, inset: inset, z: eave), bottom: 6,
                                    side: side, seed: UInt32(truncatingIfNeeded: seed + s.x), tier: ruin, relief: inset)
            }
        }
    }

    /// Course lines and weathered blocks on one camera wall.
    private mutating func masonry(_ part: Part, side: Bool) {
        let s = part.s
        let length = (side ? s.d : s.w) - 2 * inset
        let brick = part.facade == CityVoxelCivic.hex(DistrictStyle.Civic.clayBrick)
        let course = CityVoxelCivic.mix(part.facade, brick ? Palette.paper : Palette.ink, brick ? 0.22 : 0.1)
        for z in stride(from: 12, to: part.eave - 8, by: brick ? 6 : 9) {
            face(s, side, inset, z, length, 1, course)
        }
        let flecks = length * part.eave / 700
        let stream = seed &+ s.x &* 7 &+ s.y &* 13 &+ (side ? 1 : 0)
        for index in 0..<flecks {
            let roll = { (k: Int) in CityRandom.hashFraction(stream, index * 4 + k) }
            let width = 4 + Int(roll(0) * 7)
            let along = inset + Int(roll(1) * Double(max(1, length - width)))
            let z = 8 + Int(roll(2) * Double(max(1, part.eave - 18)))
            let shade = CityVoxelCivic.mix(part.facade, roll(3) < 0.5 ? Palette.ink : Palette.paper, 0.1)
            face(s, side, along, z, width, 2, shade)
        }
    }

    private mutating func quoins(_ s: Span, eave: Int, color: UInt32) {
        var z = 6, long = true
        while z + 6 <= eave - 6 {
            let a = long ? 10 : 6, b = long ? 6 : 10
            face(s, false, s.w - inset - a, z, a, 6, color)
            face(s, true, s.d - inset - b, z, b, 6, color)
            face(s, true, inset, z, a, 6, color)
            face(s, false, inset, z, b, 6, color)
            z += 7
            long.toggle()
        }
    }

    /// Glazed opening with ink reveal, casing and sill, or broken glazing and boards.
    mutating func window(_ s: Span, _ side: Bool, center: Int, z: Int, width: Int, height: Int, arched: Bool) {
        let a = center - width / 2
        if shut {
            CityVoxelRuins.window(&stack, span: s.ruinFace(side: side, inset: inset, z: z + height),
                                  side: side, x: a, z: z, width: width, height: height,
                                  sequence: center + z, relief: inset)
            return
        }
        let on = nextPaneLit()
        var openings = [(a, z, width, height)]
        if arched { openings += [(a + 2, z + height, width - 4, 3), (a + 5, z + height + 3, width - 10, 2)] }
        for (x, y, w, h) in openings { face(s, side, x - 1, y - 1, w + 2, h + 2, Palette.ink, ao: 80) }
        for (x, y, w, h) in openings {
            face(s, side, x, y, w, h, glass(on), .glass, emission: on ? windowLight.emission(170) : 0)
        }
        if on {
            face(s, side, a + 1, z + 1, width - 2, max(2, height / 4), out: 1,
                 glass(true, warm: Palette.lampCore), .glass, emission: windowLight.emission(225))
        } else {
            face(s, side, a + 2, z + height / 2, 2, height / 3, out: 1, Palette.glint, .glass)
        }
        if width >= 16 {
            face(s, side, center - 1, z, 2, height + (arched ? 5 : 0), depth: 2, Palette.trim, .wood)
        }
        face(s, side, a, z + height * 2 / 3, width, 2, depth: 2, Palette.trim, .wood)
        if arched {
            face(s, side, center - 2, z + height + 5, 4, 4, depth: 2, Palette.trimLight)
        } else {
            face(s, side, a - 2, z + height + 1, width + 4, 3, depth: 2, Palette.trimLight)
        }
        face(s, side, a - 2, z - 3, width + 4, 2, depth: 3, Palette.trimLight)
    }

    /// Doorway in the +y wall: leaf by style and state, transom (marigold when
    /// the hall is lit), stone surround and keystone.
    mutating func door(_ s: Span, _ doorway: Doorway, entrance: CityVoxelCivic.HallLook.Entrance) {
        let door = doorway.door, center = doorway.along
        let w = door.width, h = door.height, a = center - w / 2, z = 5
        var transoms = [(a, z + h + 1, w, 6)]
        if door.style == .arch { transoms += [(a + 3, z + h + 7, w - 6, 3), (a + 7, z + h + 10, w - 14, 2)] }
        face(s, false, a - 1, z, w + 2, h + 2, Palette.ink, ao: 80)
        for (x, y, tw, th) in transoms { face(s, false, x - 1, y - 1, tw + 2, th + 2, Palette.ink, ao: 80) }
        let glow = entrance == .lit && !shut
        for (x, y, tw, th) in transoms {
            face(s, false, x, y, tw, th, glass(glow, reflective: Palette.skyGlass, warm: Palette.marigold),
                 .glass, emission: glow ? windowLight.emission(210) : 0)
        }
        if entrance == .open && !shut {
            face(s, false, a, z, w, h, Palette.interior, .matte, ao: 90)
            if door.style == .roller {
                rollerSlats(s, a: a, z: z + h * 2 / 3, width: w, height: h - h * 2 / 3)
            } else {
                face(s, false, a, z, 3, h, out: 1, Palette.leaf, .wood)
                face(s, false, a + w - 3, z, 3, h, out: 1, Palette.leaf, .wood)
            }
        } else if door.style == .roller {
            rollerSlats(s, a: a, z: z, width: w, height: h)
            face(s, false, center - 4, z + 6, 8, 2, out: 1, Palette.ink, .metal)
        } else {
            face(s, false, a, z, w, h, Palette.leaf, .wood)
            for k in stride(from: 4, to: w - 2, by: 5) { face(s, false, a + k, z, 1, h, Palette.leafDark, .wood) }
            face(s, false, center, z, 1, h, Palette.ink, .wood)
            face(s, false, center - 3, z + h * 45 / 100, 2, 4, out: 1, CityVoxelProps.brass, .metal)
            face(s, false, center + 2, z + h * 45 / 100, 2, 4, out: 1, CityVoxelProps.brass, .metal)
        }
        if shut {
            face(s, false, a - 2, z + h / 3, w + 4, 4, out: 1, Palette.board, .wood)
            face(s, false, a - 2, z + h * 2 / 3, w + 4, 4, out: 1, Palette.board, .wood)
        }
        face(s, false, a, z + h, w, 1, depth: 2, Palette.trim)
        let jamb = door.style == .arch ? h + 8 : h + 11
        face(s, false, a - 4, z, 3, jamb, depth: 2, Palette.trim)
        face(s, false, a + w + 1, z, 3, jamb, depth: 2, Palette.trim)
        if door.style == .arch {
            face(s, false, a - 1, z + h + 7, 4, 3, depth: 2, Palette.trim)
            face(s, false, a + w - 3, z + h + 7, 4, 3, depth: 2, Palette.trim)
            face(s, false, center - 3, z + h + 12, 6, 4, depth: 3, Palette.trimLight)
        } else {
            face(s, false, a - 4, z + h + 7, w + 8, 4, depth: 2, Palette.trim)
            face(s, false, center - 3, z + h + 7, 6, 6, depth: 3, Palette.trimLight)
        }
        face(s, false, a - 2, 4, w + 4, 2, depth: 3, Palette.plinthCap)
    }

    private mutating func rollerSlats(_ s: Span, a: Int, z: Int, width: Int, height: Int) {
        for k in stride(from: 0, to: height, by: 4) {
            face(s, false, a, z + k, width, min(4, height - k),
                 (k / 4).isMultiple(of: 2) ? Palette.slat : Palette.slatDark, .metal)
        }
    }

    /// Round window on a +y gable: trim ring, ink reveal, glass and cross bars.
    mutating func oculus(_ s: Span, center: Int, z: Int, radius: Int) {
        let on = nextPaneLit()
        disk(s, center: center, z: z, radius: radius, depth: 2, Palette.trim, .stone)
        disk(s, center: center, z: z, radius: radius - 3, depth: 2, Palette.ink, .stone)
        disk(s, center: center, z: z, radius: radius - 4, depth: 2, glass(on),
             .glass, emission: on ? windowLight.emission(170) : 0)
        let inner = radius - 4
        face(s, false, center - 1, z - inner, 2, 2 * inner, depth: 3, Palette.trim, .wood)
        face(s, false, center - inner, z - 1, 2 * inner, 2, depth: 3, Palette.trim, .wood)
    }

    private mutating func disk(_ s: Span, center: Int, z: Int, radius: Int, depth: Int, _ color: UInt32,
                               _ material: CityVoxelMaterial, emission: UInt8 = 0) {
        for dz in stride(from: -radius, to: radius, by: 2) {
            let c = CityVoxelCivic.chord(radius, dz + 1)
            face(s, false, center - c, z + dz, 2 * c, 2, depth: depth, color, material, emission: emission)
        }
    }

    // MARK: Roofs

    /// Gabled roof with the ridge along y, built in 6-texel bands across x,
    /// with skylight strips beside the ridge and a zinc verge on the +y gable.
    mutating func gable(_ part: Part, skylights: Int) {
        let s = part.s, eave = part.eave, rise = part.top - eave, run = s.w, band = 6
        let step = max(1, rise * band * 2 / run)
        let tilt = Float(rise * 2) / Float(run)
        let lights = (0..<skylights).map { _ in nextPaneLit() }
        let gap = 8, segment = (s.d - 20 - gap * (skylights - 1)) / max(1, skylights)
        var c = 0
        while c < run {
            let bw = min(band, run - c), mid = 2 * c + bw
            let h = max(0, rise - abs(mid - run) * rise / run)
            let x = s.x + c
            let lo = max(x, s.x + inset), hi = min(x + bw, s.maxX - inset)
            box(lo, s.y + inset, eave - 2, hi - lo, s.d - 2 * inset, h + 2, part.facade)
            let normal = SIMD3<Float>(mid < run ? -tilt : tilt, 0, 1)
            let shade = (c / band).isMultiple(of: 2) ? Palette.slate : Palette.slateLight
            box(x, s.y, eave + h - 2, bw, s.d, step + 2, shade, .slate, normal: normal)
            if abs(mid - run) < 28 {
                for (k, on) in lights.enumerated() {
                    box(x, s.y + 10 + k * (segment + gap), eave + h - 1, bw, segment, step + 2,
                        glass(on, reflective: Palette.skyGlass), .glass,
                        emission: on ? windowLight.emission(160) : 0, normal: normal)
                }
            }
            box(x, s.maxY - 2, eave + h - 3, bw, 2, step + 4, Palette.zinc, .metal, normal: normal)
            c += bw
        }
        box(s.x + run / 2 - 4, s.y, part.top - 1, 8, s.d, 3, Palette.zincDark, .metal)
    }

    /// Sawtooth roof: teeth step along y; each slate slope rises toward +y
    /// and ends in a vertical north light facing the camera.
    mutating func sawtooth(_ part: Part, teeth: Int) {
        let s = part.s, eave = part.eave, rise = part.top - eave, band = 6
        for k in 0..<teeth {
            let y0 = s.y + s.d * k / teeth, y1 = s.y + s.d * (k + 1) / teeth
            let slope = y1 - y0 - 4
            let tilt = Float(rise) / Float(slope)
            var c = 0
            while c < slope {
                let bw = min(band, slope - c)
                let h = rise * (2 * c + bw) / (2 * slope)
                let step = max(1, rise * bw / slope)
                box(s.x + inset, y0 + c, eave - 2, s.w - 2 * inset, bw, h + 2, part.facade)
                box(s.x, y0 + c, eave + h - 2, s.w, bw, step + 2,
                    (c / band).isMultiple(of: 2) ? Palette.slate : Palette.slateLight, .slate,
                    normal: SIMD3(0, -tilt, 1))
                box(s.maxX - 2, y0 + c, eave + h - 3, 2, bw, step + 4, Palette.zinc, .metal)
                c += bw
            }
            let gy = y1 - 4
            box(s.x + inset, gy, eave - 2, s.w - 2 * inset, 4, rise, Palette.zincDark, .metal)
            let segments = 4, width = (s.w - 2 * inset) / segments
            for j in 0..<segments {
                let x0 = s.x + inset + j * width
                let on = nextPaneLit()
                box(x0 + 3, gy + 1, eave + 1, width - 6, 3, rise - 5,
                    glass(on), .glass, emission: on ? windowLight.emission(175) : 0)
                if on {
                    box(x0 + 3, gy + 3, eave + 1, width - 6, 1, (rise - 5) / 3,
                        glass(true, warm: Palette.lampCore), .glass, emission: windowLight.emission(225))
                } else {
                    box(x0 + 8, gy + 3, eave + rise / 2, 3, 1, rise / 3, Palette.glint, .glass)
                }
                for m in stride(from: x0 + 17, to: x0 + width - 8, by: 14) {
                    box(m, gy + 2, eave + 1, 2, 2, rise - 5, Palette.zinc, .metal)
                }
            }
            box(s.x, gy - 1, part.top - 3, s.w, 5, 3, Palette.zinc, .metal)
            box(s.x, y1 - 3, eave - 3, s.w, 3, 3, Palette.zincDark, .metal)
        }
    }

    /// Flat slate lid inside a coping ring that reaches the footprint edge,
    /// with standing seams across its long run.
    mutating func flatLid(_ part: Part, coping: UInt32) {
        let s = part.s, z = part.eave - 3, h = part.top - z
        box(s.x + inset, s.y + inset, z, s.w - 2 * inset, s.d - 2 * inset, h - 2, Palette.slate, .slate)
        if s.w >= s.d {
            for x in stride(from: s.x + 16, to: s.maxX - 8, by: 16) {
                box(x, s.y + inset, part.top - 2, 1, s.d - 2 * inset, 1, Palette.slateLight, .slate)
            }
        } else {
            for y in stride(from: s.y + 16, to: s.maxY - 8, by: 16) {
                box(s.x + inset, y, part.top - 2, s.w - 2 * inset, 1, 1, Palette.slateLight, .slate)
            }
        }
        box(s.x, s.y, z, s.w, inset, h, coping)
        box(s.x, s.maxY - inset, z, s.w, inset, h, coping)
        box(s.x, s.y, z, inset, s.d, h, coping)
        box(s.maxX - inset, s.y, z, inset, s.d, h, coping)
    }

    mutating func chimney(_ part: Part, from: Int) {
        let c = part.s, top = part.top
        let brick = CityVoxelCivic.mix(part.facade, Palette.ink, 0.2)
        box(c.x + 1, c.y + 1, from, c.w - 2, c.d - 2, top - 5 - from, brick)
        for z in stride(from: from + 4, to: top - 14, by: 6) {
            box(c.x + 1, c.maxY - 1, z, c.w - 2, 1, 1, CityVoxelCivic.mix(brick, Palette.paper, 0.2))
            box(c.maxX - 1, c.y + 1, z, 1, c.d - 2, 1, CityVoxelCivic.mix(brick, Palette.paper, 0.2))
        }
        box(c.x, c.y, top - 12, c.w, c.d, 2, CityVoxelCivic.mix(part.facade, Palette.paper, 0.15))
        box(c.x, c.y, top - 5, c.w, c.d, 5, CityVoxelCivic.mix(Palette.ink, Palette.paper, 0.3))
        box(c.x + 6, c.y + 6, top - 1, c.w - 12, c.d - 12, 1, Palette.soot, .matte)
    }

    // MARK: Archetypes

    mutating func assembly(hall: Part, annex: Part, chimney: Part?, teeth: Int, doors: [Doorway],
                           entrance: CityVoxelCivic.HallLook.Entrance, pivot: CGPoint) {
        let s = hall.s
        shell(hall, quoins: true)
        let pier = CityVoxelCivic.mix(hall.facade, Palette.ink, 0.12)
        // Front bays right of the annex: arched windows round the main door.
        let open = annex.s.maxX - s.x, pitch = (s.w - open) / 5
        let main = doors[0]
        for bay in 0..<5 {
            let center = open + pitch * bay + pitch / 2
            if bay > 0 { face(s, false, open + pitch * bay - 4, 6, 8, hall.eave - 12, depth: 2, pier) }
            if abs(center - main.along) >= pitch / 2 {
                window(s, false, center: center, z: 16, width: 28, height: 46, arched: true)
            }
        }
        door(s, main, entrance: entrance)
        let plaqueZ = 5 + main.door.height + 14
        face(s, false, main.along - 18, plaqueZ, 36, 7, depth: 2, Palette.trimLight)
        face(s, false, main.along - 12, plaqueZ + 3, 24, 1, out: 2, Palette.ink)
        let sidePitch = (s.d - 2 * inset) / 4
        for bay in 0..<4 {
            let center = inset + sidePitch * bay + sidePitch / 2
            if bay > 0 { face(s, true, inset + sidePitch * bay - 4, 6, 8, hall.eave - 12, depth: 2, pier) }
            window(s, true, center: center, z: 16, width: 28, height: 46, arched: true)
        }
        sawtooth(hall, teeth: teeth)
        if let chimney { self.chimney(chimney, from: hall.eave) }

        shell(annex, quoins: false)
        flatLid(annex, coping: Palette.cornice)
        door(annex.s, doors[1], entrance: entrance)
        for center in [doors[1].along - 68, doors[1].along + 68] {
            window(annex.s, false, center: center, z: 16, width: 22, height: 30, arched: false)
        }
        window(annex.s, true, center: annex.s.d / 2, z: 16, width: 22, height: 30, arched: false)
        for vent in CityRenderer.annexVents {
            let x = CityScale.texels(vent.x - pivot.x), y = CityScale.texels(vent.y - pivot.y)
            let z = annex.top - 2, h = CityScale.texels(2.5) - z
            box(x - 12, y - 12, z, 25, 25, h, Palette.zinc, .metal)
            for louvre in stride(from: z + 4, to: z + h - 3, by: 4) {
                box(x + 13, y - 10, louvre, 1, 21, 1, Palette.zincDark, .metal)
                box(x - 10, y + 13, louvre, 21, 1, 1, Palette.zincDark, .metal)
            }
            box(x - 9, y - 9, z + h - 1, 18, 18, 1, Palette.ink, .metal)
        }
    }

    mutating func workshop(sheds: [Part], link: Part, chimney: Part?, doors: [Doorway],
                           entrance: CityVoxelCivic.HallLook.Entrance) {
        for (index, shed) in sheds.enumerated() {
            let s = shed.s
            shell(shed, quoins: index == 1)
            gable(shed, skylights: 3)
            door(s, doors[index], entrance: entrance)
            oculus(s, center: s.w / 2, z: CityScale.texels(2.7), radius: 16)
            // Side windows; shed one skips the bays behind the link block.
            let linkLow = link.s.y - s.y - inset, linkHigh = link.s.maxY - s.y + inset
            for bay in 0..<4 {
                let center = s.d * (2 * bay + 1) / 8
                if index == 0, center + 13 > linkLow, center - 13 < linkHigh { continue }
                window(s, true, center: center, z: 18, width: 26, height: 40, arched: false)
            }
        }
        let s = link.s
        box(s.x, s.maxY - inset, 0, s.w, inset, 5, Palette.plinth, ao: 70)
        box(s.x - inset, s.y + inset, 5, s.w + 2 * inset, s.d - 2 * inset, link.eave - 5, link.facade)
        masonry(link, side: false)
        window(s, false, center: s.w / 2, z: 16, width: 20, height: 26, arched: false)
        box(s.x, s.y, link.eave - 3, s.w, s.d, link.top - link.eave + 1, Palette.slate, .slate)
        box(s.x, s.maxY - inset, link.eave - 3, s.w, inset, link.top - link.eave + 3, Palette.cornice)
        box(s.x, s.y, link.eave - 3, s.w, inset, link.top - link.eave + 3, Palette.cornice)
        if let chimney { self.chimney(chimney, from: sheds[1].eave) }
    }

    mutating func courtyardWing(_ index: Int, parts: [Part], doors: [Doorway],
                                entrance: CityVoxelCivic.HallLook.Entrance, pivot: CGPoint, top: Int) {
        let wing = parts[index], s = wing.s
        // A wing keeps its glazing pattern whether stamped alone or together.
        pane = index * 16
        shell(wing, quoins: false)
        flatLid(wing, coping: Palette.cornice)
        door(s, doors[index], entrance: entrance)
        if index != 0 {
            let x = s.x + s.w / 2 - 10
            for y in [s.maxY - 92, s.maxY - 44] {
                let on = nextPaneLit()
                box(x, y, wing.top - 2, 20, 16, 3, Palette.zincDark, .metal)
                box(x + 2, y + 2, wing.top - 1, 16, 12, 3, glass(on, reflective: Palette.skyGlass), .glass,
                    emission: on ? windowLight.emission(160) : 0, normal: SIMD3(0, 0.35, 1))
            }
        }
        switch index {
        case 0:
            let low = parts[1].s.maxX - s.x, high = parts[2].s.x - s.x
            let pitch = (high - low) / 7
            for k in 0..<7 {
                let center = low + pitch * k + pitch / 2
                if abs(center - doors[0].along) >= pitch / 2 {
                    archway(s, false, center: center, width: 28, height: 40)
                }
            }
        case 1:
            let start = parts[0].s.maxY - s.y, end = s.d - inset
            let pitch = (end - start) / 4
            for k in 0..<4 {
                archway(s, true, center: start + pitch * k + pitch / 2, width: 28, height: 40)
            }
            return
        default:
            // Shuttered windows on the outer east wall.
            for k in 0..<5 {
                let center = s.d * (2 * k + 1) / 10
                if !shut {
                    face(s, true, center - 20, 17, 7, 34, depth: 2, Palette.shutterGreen, .wood)
                    face(s, true, center + 13, 17, 7, 34, depth: 2, Palette.shutterGreen, .wood)
                }
                window(s, true, center: center, z: 18, width: 22, height: 32, arched: false)
            }
            return
        }
        // Clerestory on the back wing.
        let x0 = CityScale.texels(7 - pivot.x), x1 = CityScale.texels(15 - pivot.x)
        let y0 = CityScale.texels(3.4 - pivot.y), y1 = CityScale.texels(5.2 - pivot.y)
        let base = wing.top - 2
        box(x0 + 2, y0 + 2, base, x1 - x0 - 4, y1 - y0 - 4, top - 4 - base, wing.facade)
        let panes = 3, width = (x1 - x0 - 4) / panes
        for j in 0..<panes {
            let px = x0 + 2 + j * width
            let on = nextPaneLit()
            box(px + 2, y1 - 2, base + 3, width - 4, 1, top - 9 - base, Palette.ink, ao: 80)
            box(px + 3, y1 - 2, base + 4, width - 6, 1, top - 11 - base,
                glass(on), .glass, emission: on ? windowLight.emission(170) : 0)
            box(px + width / 2 - 1, y1 - 2, base + 4, 2, 2, top - 11 - base, Palette.trim, .wood)
        }
        box(x0, y0, top - 4, x1 - x0, y1 - y0, 4, Palette.slate, .slate)
        box(x0, y1 - 1, top - 5, x1 - x0, 1, 2, Palette.zinc, .metal)
    }

    /// Open arch of an arcade: piers, capitals, keystone; the bay glows when
    /// its pane is lit.
    private mutating func archway(_ s: Span, _ side: Bool, center: Int, width: Int, height: Int) {
        let a = center - width / 2, z = 6
        let on = nextPaneLit()
        let openings = [(a, z, width, height), (a + 2, z + height, width - 4, 3), (a + 5, z + height + 3, width - 10, 2)]
        for (x, y, w, h) in openings { face(s, side, x - 1, y, w + 2, h + 1, Palette.ink, ao: 80) }
        for (x, y, w, h) in openings {
            face(s, side, x, y, w, h, glass(on, reflective: Palette.interior), on ? .glass : .matte,
                 emission: on ? windowLight.emission(140) : 0, ao: on ? 0 : 90)
        }
        let column = Palette.trimLight
        face(s, side, a - 6, z, 5, height, depth: 2, column)
        face(s, side, a + width + 1, z, 5, height, depth: 2, column)
        face(s, side, a - 7, z + height - 2, 7, 3, depth: 3, Palette.trim)
        face(s, side, a + width, z + height - 2, 7, 3, depth: 3, Palette.trim)
        face(s, side, center - 2, z + height + 5, 4, 4, depth: 2, Palette.trim)
    }

    // MARK: Silo

    mutating func silo(_ mass: CivicMass, radius: Int, look: CityVoxelCivic.SiloLook,
                       lanterns: [(x: Int, y: Int, z: Int)]) {
        let body = radius - inset
        let eave = CityScale.texels(mass.h), top = CityScale.texels(mass.roofH)
        if ruin == .collapsed {
            cylinder(radius, z: 0, h: 4, lift: 0.5, ao: 64) { _ in CityVoxelRuins.char }
            CityVoxelRuins.siloRing(&stack, radius: body, eave: eave, seed: UInt32(truncatingIfNeeded: seed))
            return
        }
        let facade = CityVoxelCivic.hex(mass.facade)
        let stave = CityVoxelCivic.mix(facade, Palette.ink, 0.07)
        cylinder(radius, z: 0, h: 5, lift: 0.6, ao: 70) { _ in Palette.plinth }
        cylinder(body, z: 5, h: eave - 9) { y in (y / 2).isMultiple(of: 2) ? facade : stave }
        for z in stride(from: 22, to: eave - 12, by: 24) {
            cylinder(body + 1, z: z, h: 2, material: .metal) { _ in Palette.hoop }
        }
        cylinder(radius - 1, z: eave - 4, h: 4, lift: 0.5) { _ in Palette.cornice }
        let domeTop = top - 4, dome = domeTop - eave, crown = radius - 2
        var level = 0
        while level < dome {
            let h = min(3, dome - level)
            let f = Float(level + h) / Float(dome + 2)
            let r = max(5, Int((Float(crown) * (1 - f * f).squareRoot()).rounded()))
            let shade = level / 3 % 2 == 0 ? Palette.slate : Palette.slateLight
            cylinder(r, z: eave + level, h: h, material: .slate, lift: 0.4 + 2 * f) { _ in shade }
            level += h
        }
        cylinder(4, z: domeTop, h: 4, material: .metal, lift: 1) { _ in CityVoxelProps.brass }

        // Service ladder on the +x flank.
        let ly = -body * 2 / 5
        let lx = CityVoxelCivic.chord(body, abs(ly) + 5)
        box(lx, ly - 5, 8, 2, 1, eave - 12, CityVoxelProps.iron, .metal)
        box(lx, ly + 4, 8, 2, 1, eave - 12, CityVoxelProps.iron, .metal)
        for z in stride(from: 12, to: eave - 6, by: 6) {
            box(lx + 1, ly - 4, z, 1, 8, 1, CityVoxelProps.ironEdge, .metal)
        }

        // The occupied slit windows pick up the interior only after dusk.
        let warm = look.state == .allocated && look.ruin == nil
        let slitGlass = glass(warm, reflective: shut ? CityVoxelRuins.cavity : Palette.coolGlass)
        let slitGlow = warm ? windowLight.emission(190) : 0
        let ax = body * 93 / 100, ay = body * 37 / 100, az = eave * 55 / 100
        box(ax - 1, ay - 2, az - 1, 3, 5, 13, Palette.trim)
        box(ax, ay - 1, az, 3, 3, 11, slitGlass, .glass, emission: slitGlow)
        let bx = body * 47 / 100, by = body * 88 / 100, bz = eave * 72 / 100
        box(bx - 2, by - 1, bz - 1, 5, 3, 13, Palette.trim)
        box(bx - 1, by, bz, 3, 3, 11, slitGlass, .glass, emission: slitGlow)

        // Memory gauge at the 45° flank: glass tube filled by bucket, brass caps and ticks.
        let g = Int(Float(body) * 0.7071) - 1, z0 = 14, span = eave - 34
        box(g - 2, g - 2, z0, 5, 5, span, Palette.gaugeEmpty, .glass)
        if look.memory > 0 {
            let fill = span * look.memory / 4
            let color = Palette.gauge[look.memory - 1]
            box(g - 2, g - 2, z0, 5, 5, fill, color, .glass, emission: windowLight.emission(225))
            let core = CityVoxelCivic.mix(color, 0xFFFFFF, 0.45)
            box(g - 1, g + 2, z0, 1, 1, fill, core, .glass, emission: windowLight.emission(255))
            box(g + 2, g - 1, z0, 1, 1, fill, core, .glass, emission: windowLight.emission(255))
        }
        box(g - 3, g - 3, z0 - 3, 7, 7, 3, CityVoxelProps.brass, .metal)
        box(g - 3, g - 3, z0 + span, 7, 7, 3, CityVoxelProps.brass, .metal)
        box(g - 1, g - 1, z0 + span + 3, 3, 3, 2, CityVoxelProps.brass, .metal)
        for q in 1..<4 {
            let z = z0 + span * q / 4
            box(g + 3, g - 2, z, 1, 2, 1, CityVoxelProps.brass, .metal)
            box(g - 2, g + 3, z, 2, 1, 1, CityVoxelProps.brass, .metal)
        }

        // Arched door on the +y side.
        let dw = CityVoxelCivic.siloDoor.width, dh = CityVoxelCivic.siloDoor.height
        let portal = CityVoxelCivic.chord(body, dw / 2 + 4) - 2
        box(-dw / 2 - 4, portal, 5, dw + 8, body + 2 - portal, dh + 10, Palette.trim)
        box(-dw / 2, body + 1, 5, dw, 1, dh, Palette.leaf, .wood)
        for k in stride(from: 4, to: dw - 2, by: 5) { box(-dw / 2 + k, body + 1, 5, 1, 1, dh, Palette.leafDark, .wood) }
        box(0, body + 1, 5, 1, 1, dh, Palette.ink, .wood)
        box(-3, body + 2, 5 + dh * 45 / 100, 2, 1, 4, CityVoxelProps.brass, .metal)
        box(2, body + 2, 5 + dh * 45 / 100, 2, 1, 4, CityVoxelProps.brass, .metal)
        let transom = glass(warm, reflective: Palette.skyGlass, warm: Palette.marigold)
        let transomGlow = warm ? windowLight.emission(200) : 0
        box(-dw / 2, body + 1, 6 + dh, dw, 1, 5, transom, .glass, emission: transomGlow)
        box(-dw / 2 + 3, body + 1, 11 + dh, dw - 6, 1, 2, transom, .glass, emission: transomGlow)
        if shut {
            box(-dw / 2 - 2, body + 2, 5 + dh / 3, dw + 4, 1, 3, Palette.board, .wood)
            box(-dw / 2 - 2, body + 2, 5 + dh * 2 / 3, dw + 4, 1, 3, Palette.board, .wood)
        }
        box(-dw / 2 - 4, body + 2, 5, 3, 1, dh + 10, Palette.trimLight)
        box(dw / 2 + 1, body + 2, 5, 3, 1, dh + 10, Palette.trimLight)
        box(-dw / 2 - 4, body + 2, 5 + dh + 7, dw + 8, 1, 3, Palette.trimLight)
        box(-2, body + 2, 5 + dh + 6, 4, 1, 5, Palette.trim)

        // Brass lanterns flanking the door.
        let glow = UInt8(look.lantern == 0 ? 0 : 80 + look.lantern * 21)
        for mount in lanterns {
            let x = mount.x, y = mount.y, z = mount.z
            box(x - 1, y - 3, z + 6, 2, 3, 2, CityVoxelProps.iron, .metal)
            box(x - 2, y, z - 1, 5, 5, 1, CityVoxelProps.iron, .metal)
            box(x - 2, y, z, 5, 5, 7, glass(glow > 0, warm: 0xD28E50), .glass, emission: glow / 2)
            box(x - 1, y + 1, z + 1, 3, 4, 5, glass(glow > 0, reflective: Palette.glint, warm: CityVoxelProps.lanternLightColor),
                .glass, emission: glow)
            box(x - 3, y - 1, z + 7, 7, 7, 2, CityVoxelProps.brass, .metal)
            box(x - 1, y + 1, z + 9, 2, 2, 1, CityVoxelProps.brass, .metal)
        }
    }

    /// Upright cylinder in 2-texel rows with outward normals so it shades
    /// round; `lift` tips the normals up (for domes and ledges).
    private mutating func cylinder(_ radius: Int, z: Int, h: Int, material: CityVoxelMaterial = .stone,
                                   lift: Float = 0, ao: UInt8 = 0, color: (Int) -> UInt32) {
        guard radius > 0, h > 0 else { return }
        for y in stride(from: -radius, to: radius, by: 2) {
            let c = CityVoxelCivic.chord(radius, y + 1)
            guard c > 0 else { continue }
            box(-c, y, z, 2 * c, 2, h, color(y), material,
                normal: SIMD3(Float(c), Float(y + 1), lift * Float(radius)), ao: ao)
        }
    }
}

extension CityRenderer {
    /// Sprite halls sit 0.8wu toward the back of the island art; voxel halls
    /// stand on their layout footprint.
    var civicIslandHallNudge: CGFloat { renderStyle == .voxel ? 0 : -0.8 }

    /// Draws the voxel hall stack in lot-local plinth space, or with `shadow`
    /// casts it onto `context`.
    func drawVoxelCivicHalls(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample, shadow: Bool,
                             courtyardWing: Int? = nil) {
        let type = plot.civicArchetype
        let tier = ruinTier(for: plot)
        let light = CityWindowLight(darkness: sample.night)
        let look = CityVoxelCivic.HallLook(plot: plot, ruin: tier, warning: tier == .quarantined ? ruinWarning(for: plot) : 0,
                                          windowLight: light)
        let pivot = CityVoxelCivic.hallPivot(type)
        let at = IsoProjection.project(pivot.x, pivot.y)
        let key = look.key(type) + (courtyardWing.map { ".wing.\($0)" } ?? "")
        let build = { CityVoxelCivic.hall(type, look: look, courtyardWing: courtyardWing) }
        if shadow {
            drawVoxelShadow(context: &context, key: key, at: at, build: build)
        } else if renderStyle == .sprites, tier != nil {
            drawRuinStamp(context: &context, key: key, at: at, sample: sample, build: build)
        } else {
            let lights = CityVoxelCivic.siloLanternLights(type, from: pivot, power: civicLanternPower(for: plot, light: light))
            drawVoxel(context: &context, key: key, at: at, extraLights: lights, build: build)
        }
    }

    /// Draws the voxel memory silo in lot-local plinth space, lit by its own
    /// lanterns, or with `shadow` casts it onto `context`.
    func drawVoxelCivicSilo(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample, shadow: Bool) {
        let type = plot.civicArchetype
        let light = CityWindowLight(darkness: sample.night)
        let tier = ruinTier(for: plot)
        let look = CityVoxelCivic.SiloLook(plot: plot, ruin: tier, warning: tier == .quarantined ? ruinWarning(for: plot) : 0,
                                          windowLight: light)
        let pivot = CityVoxelCivic.siloPivot(type)
        let at = IsoProjection.project(pivot.x, pivot.y)
        let build = { CityVoxelCivic.silo(type, look: look) }
        if shadow {
            drawVoxelShadow(context: &context, key: look.key(type), at: at, build: build)
        } else if renderStyle == .sprites, tier != nil {
            drawRuinStamp(context: &context, key: look.key(type), at: at, sample: sample, build: build)
        } else {
            let lights = CityVoxelCivic.siloLanternLights(type, from: pivot, power: civicLanternPower(for: plot, light: light))
            drawVoxel(context: &context, key: look.key(type), at: at, extraLights: lights, nearbyLights: false, build: build)
        }
    }

    private func civicLanternPower(for plot: CityPlot, light: CityWindowLight) -> Float {
        let power = CityVoxelCivic.lanternPower * Float(light.amount)
        return switch ruinTier(for: plot) {
        case .abandoned, .collapsed: 0
        case .quarantined: power * Float(ruinWarning(for: plot)) / 8
        case nil: CalmCityStyle.buildingState(for: plot) == .drained ? 0 : power
        }
    }

    /// Silo lanterns for the world light field, at the plinth's live lift.
    func gatherCivicLights(into field: CityVoxelFrame, plan: CityRenderPlan, date: Date) {
        let light = CityWindowLight(darkness: field.sample.night)
        guard light.isOn else { return }
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        for plot in plan.lightPlots where plot.isCivic {
            let power = civicLanternPower(for: plot, light: light)
            guard power > 0 else { continue }
            let lift = civicIslandKey(for: plot) != nil
                ? liveCivicIslandFloatZ(for: plot, time: date.timeIntervalSinceReferenceDate) : 0
            let pivot = CityVoxelCivic.siloPivot(plot.civicArchetype)
            let base = SIMD3(Float(plot.x + pivot.x), Float(plot.y + pivot.y),
                             Float(CivicArchetype.slabHeight + lift)) * density
            for light in CityVoxelCivic.siloLanternLights(plot.civicArchetype, from: pivot, power: power) {
                field.add(CityPixelLight(position: base + light.position, color: light.color,
                                         radius: light.radius, intensity: light.intensity))
            }
        }
    }
}
