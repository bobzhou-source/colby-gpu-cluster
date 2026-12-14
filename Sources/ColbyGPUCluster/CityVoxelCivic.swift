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

    typealias HallLook = Look
    typealias SiloLook = Look

    struct Look {
        enum Entrance { case shut, open }

        let state: CalmCityStyle.BuildingState
        let entrance: Entrance
        let ruin: RuinTier?
        let decay: AbandonmentStage

        init(state: CalmCityStyle.BuildingState, entrance: Entrance = .shut, ruin: RuinTier? = nil,
             decay: AbandonmentStage = .maintained) {
            self.state = state
            self.entrance = ruin != nil || state == .drained || decay != .maintained ? .shut : entrance
            self.ruin = ruin
            self.decay = decay
        }

        init(plot: CityPlot, ruin: RuinTier?, decay: AbandonmentStage) {
            let state = CalmCityStyle.buildingState(for: plot)
            self.init(state: state, entrance: state == .allocated || state == .free ? .open : .shut, ruin: ruin, decay: decay)
        }

        func silhouetteKey(_ type: CivicArchetype, silo: Bool = false) -> String {
            let form = silo ? "silo.\(type.rawValue)" : "hall.\(type.rawValue).\(entrance == .open)"
            return "civic.\(form).r\(ruin?.rawValue ?? -1).d\(decay.rawValue)"
        }

        func key(_ type: CivicArchetype, silo: Bool = false) -> String {
            "\(silhouetteKey(type, silo: silo)).fog\(state == .unknown)"
        }
    }

    // MARK: Layout

    static func hallFootprint(_ type: CivicArchetype) -> CGRect { layout(type).footprint }
    static func hallPivot(_ type: CivicArchetype) -> CGPoint { layout(type).pivot }

    static func siloPivot(_ type: CivicArchetype) -> CGPoint {
        CGPoint(x: type.silo.footprint.midX, y: type.silo.footprint.midY)
    }

    static func siloRadius(_ type: CivicArchetype) -> Int { CityScale.texels(type.silo.w / 2) }

    /// A doorway in the camera-facing +y wall of `type.halls[mass]`.
    struct Door: Sendable {
        enum Style: Sendable { case panel, roller, arch }

        let mass: Int
        /// Lot-local x of the doorway centre.
        let centerX: CGFloat
        /// Clear opening in texels; the transom and surround sit above it.
        let width: Int
        let height: Int
        let style: Style
    }

    static func doors(_ type: CivicArchetype) -> [Door] { layout(type).doorways.map(\.door) }

    private static func doorSpecs(_ type: CivicArchetype) -> [Door] {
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

    static func inventory(_ type: CivicArchetype) -> MasonryInventory { layout(type).inventory }

    private struct Layout: Sendable {
        let footprint: CGRect
        let pivot: CGPoint
        let parts: [Part]
        let doorways: [Mason.Doorway]
        let inventory: MasonryInventory

        init(_ type: CivicArchetype) {
            let masses = type.halls
            let rect = masses.reduce(CGRect.null) { $0.union($1.footprint) }
            let pivot = CGPoint(x: rect.midX, y: rect.midY)
            let parts = masses.map { Part($0, pivot: pivot) }
            let doors = CityVoxelCivic.doorSpecs(type).map { door in
                (door: door, along: CityScale.texels(door.centerX - pivot.x) - parts[door.mass].s.x)
            }
            footprint = rect
            self.pivot = pivot
            self.parts = parts
            doorways = doors
            inventory = CityVoxelCivic.windows(type, parts: parts, doors: doors)
        }
    }

    private static let assembly = Layout(.assembly), workshop = Layout(.workshop), courtyard = Layout(.courtyard)
    private static func layout(_ type: CivicArchetype) -> Layout {
        switch type {
        case .assembly: assembly
        case .workshop: workshop
        case .courtyard: courtyard
        }
    }

    /// Transoms, rose windows and open arcades aren't office rooms.
    private static func windows(_ type: CivicArchetype, parts: [Part], doors: [Mason.Doorway]) -> MasonryInventory {
        var inventory = MasonryInventory()
        func window(_ mass: Int, _ side: Bool, _ center: Int, _ z: Int, _ width: Int, _ height: Int, _ distance: Int) {
            let s = parts[mass].s
            let p = side ? SIMD3(s.maxX - inset + 1, s.y + center, z + height / 2)
                         : SIMD3(s.x + center, s.maxY - inset + 1, z + height / 2)
            inventory.add(mass: mass, floor: 0, side: side, distanceFromCorner: distance,
                          position: p, width: width, height: height)
        }
        switch type {
        case .assembly:
            let s = parts[0].s, annex = parts[1].s
            let main = doors[0].along
            let open = annex.maxX - s.x, pitch = (s.w - open) / 5
            for bay in 0..<5 {
                let center = open + pitch * bay + pitch / 2
                if abs(center - main) >= pitch / 2 { window(0, false, center, 16, 28, 46, 4 - bay) }
            }
            let sidePitch = (s.d - 2 * inset) / 4
            for bay in 0..<4 { window(0, true, inset + sidePitch * bay + sidePitch / 2, 16, 28, 46, 3 - bay) }
            let door = doors[1].along
            window(1, false, door - 68, 16, 22, 30, 1)
            window(1, false, door + 68, 16, 22, 30, 0)
            window(1, true, annex.d / 2, 16, 22, 30, 0)
        case .workshop:
            let link = parts[2].s
            for index in 0..<2 {
                let s = parts[index].s
                for bay in 0..<4 {
                    let center = s.d * (2 * bay + 1) / 8
                    if index == 0, center + 13 > link.y - s.y - inset, center - 13 < link.maxY - s.y + inset { continue }
                    window(index, true, center, 18, 26, 40, 3 - bay)
                }
            }
            window(2, false, link.w / 2, 16, 20, 26, 0)
        case .courtyard:
            for k in 0..<5 { window(2, true, parts[2].s.d * (2 * k + 1) / 10, 18, 22, 32, 4 - k) }
        }
        return inventory
    }

    static func plan(for plot: CityPlot, ruin: RuinTier?) -> BuildingPlan {
        let type = plot.civicArchetype, model = layout(type), rect = model.footprint
        let datum = CityWorldAnchor(x: plot.x + model.pivot.x, y: plot.y + model.pivot.y, z: CivicArchetype.slabHeight)
        let entrances = model.doorways.map { door, along in
            let s = model.parts[door.mass].s
            let p = SIMD3(s.x + along, s.maxY - inset + 1, 5)
            return EntranceSocket(anchor: datum.offset(texels: p), width: door.width, height: door.height)
        }
        let roofs = model.parts.map { part in
            RoofSocket(anchor: datum.offset(texels: SIMD3(part.s.x + part.s.w / 2, part.s.y + part.s.d / 2, part.top)))
        }
        let state = CalmCityStyle.buildingState(for: plot)
        return BuildingPlan(id: BuildingID(plotID: plot.id, slot: 0), inventory: model.inventory, origin: datum,
                            operational: ruin == nil && (state == .free || state == .allocated),
                            entrances: entrances, roofSockets: roofs,
                            physicalBounds: CityWorldBox(x: plot.x + rect.minX, y: plot.y + rect.minY,
                                                         w: rect.width, d: rect.height, z0: datum.z, z1: datum.z + type.maxHeight))
    }

    // MARK: Models

    static func hall(_ type: CivicArchetype, look: HallLook, courtyardWing: Int? = nil) -> CityVoxelStack {
        let model = layout(type), parts = model.parts
        let indices = courtyardWing.map { index in parts.indices.contains(index) ? index..<(index + 1) : 0..<0 } ?? parts.indices
        if look.decay.removesBuildings || look.ruin == .collapsed {
            var stack = CityVoxelStack()
            for index in indices {
                let part = parts[index], s = part.s
                if look.decay == .reclaimed {
                    CityVoxelRuins.footings(&stack, x: s.x, y: s.y, w: s.w, d: s.d, z: 0, unit: 3, seed: UInt32(seed(type) + index * 829))
                } else {
                    collapse(part, type: type, index: index)
                        .dress(&stack, details: look.decay == .derelict || index == ruinHallIndex(type), stage: look.decay)
                }
            }
            return stack
        }
        var mason = Mason(state: look.state, seed: seed(type), ruin: look.ruin, decay: look.decay)
        for index in indices {
            mason.hallPart(type, at: index, parts: parts, doors: model.doorways, entrance: look.entrance, pivot: model.pivot)
        }
        if let chimney = type.chimney {
            mason.chimney(Part(chimney, pivot: model.pivot), from: parts[type == .assembly ? 0 : 1].eave)
        }
        for opening in model.inventory.openings where indices.contains(opening.mass) {
            let s = parts[opening.mass].s
            let center = opening.side ? opening.position.y - s.y : opening.position.x - s.x
            if type == .courtyard && look.ruin?.dark != true && look.decay < .overgrown {
                mason.face(s, true, center - 20, 17, 7, 34, depth: 2, Palette.shutterGreen, .wood)
                mason.face(s, true, center + 13, 17, 7, 34, depth: 2, Palette.shutterGreen, .wood)
            }
            mason.window(s, opening.side, center: center, z: opening.position.z - opening.height / 2,
                         width: opening.width, height: opening.height, arched: type == .assembly && opening.mass == 0,
                         group: opening.group)
        }
        if look.decay != .maintained {
            for index in indices {
                let part = parts[index]
                let roofTop = type == .courtyard && index == 0 ? CityScale.texels(type.maxHeight) : part.top
                CityVoxelRuins.weather(&mason.stack, span: part.s, roofTop: roofTop, bottom: 0,
                                      stage: look.decay, seed: UInt32(seed(type) + index * 829))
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
        let door = layout(type).doorways.first { $0.door.mass == index }
        let entrance = door.map { part.s.x + $0.along }
        return CityVoxelRuins.Collapse(span: part.s, bottom: 0,
                                     seed: UInt32(seed(type) + index * 829), entrance: entrance, entranceWidth: door?.door.width)
    }

    static func ruinAshAnchor(_ type: CivicArchetype, tier: RuinTier) -> CityWorldAnchor {
        let model = layout(type), pivot = model.pivot
        let index = ruinHallIndex(type), part = model.parts[index]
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
        var mason = Mason(state: look.state, seed: seed(type) + 1, ruin: look.ruin, decay: look.decay)
        mason.silo(type.silo, radius: siloRadius(type), lanterns: siloLanternMounts(type))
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
}

/// A mass in texels about the stack pivot.
private typealias Span = CityVoxelBuildings.RoofSpan

private extension Span {
    var maxX: Int { x + w }
    var maxY: Int { y + d }

    func insetFace(side: Bool, by inset: Int) -> Self {
        Self(x: x, y: y, w: w - (side ? inset : 0), d: d - (side ? 0 : inset), z: z)
    }
}

private struct Part: Sendable {
    let s: Span
    let top: Int
    let facade: UInt32
    var eave: Int { s.z }

    init(_ mass: CivicMass, pivot: CGPoint) {
        let x0 = CityScale.texels(mass.x - pivot.x), y0 = CityScale.texels(mass.y - pivot.y)
        s = Span(x: x0, y: y0,
                 w: CityScale.texels(mass.x + mass.w - pivot.x) - x0,
                 d: CityScale.texels(mass.y + mass.d - pivot.y) - y0, z: CityScale.texels(mass.h))
        top = CityScale.texels(mass.roofH)
        facade = CityVoxelCivic.hex(mass.facade)
    }
}

private struct Mason {
    typealias Doorway = (door: CityVoxelCivic.Door, along: Int)

    var stack = CityVoxelStack()
    let state: CalmCityStyle.BuildingState
    let seed: Int
    private let inset = CityVoxelCivic.inset
    let ruin: RuinTier?
    let decay: AbandonmentStage
    private var shut: Bool { ruin?.dark == true }

    init(state: CalmCityStyle.BuildingState, seed: Int, ruin: RuinTier?, decay: AbandonmentStage) {
        self.state = state
        self.seed = seed
        self.ruin = ruin
        self.decay = decay
    }

    mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                      _ material: CityVoxelMaterial = .stone, emission: UInt8 = 0, group: UInt16 = 0,
                      normal: SIMD3<Float>? = nil, ao: UInt8 = 0) {
        guard w > 0, d > 0, h > 0 else { return }
        let tone = if shut { CityVoxelCivic.mix(color, CityVoxelRuins.cavity, material == .glass ? 0.65 : 0.32) }
            else if ruin == .quarantined { CityVoxelCivic.mix(color, Palette.fog, 0.17) }
            else if state == .unknown { CityVoxelCivic.mix(color, Palette.fog, 0.5) }
            else { color }
        stack.box(x, y, z, w, d, h, tone, material: material, emission: !shut && decay == .maintained ? emission : 0,
                  emissionGroup: group, normal: normal, ao: ao)
    }

    /// A box against a camera wall (`side`: the +x wall, else +y). `along`
    /// runs from the mass's low corner; `out` counts texels proud of the wall.
    mutating func face(_ s: Span, _ side: Bool, _ along: Int, _ z: Int, _ width: Int, _ height: Int,
                       out: Int = 0, depth: Int = 1, _ color: UInt32, _ material: CityVoxelMaterial = .stone,
                       emission: UInt8 = 0, group: UInt16 = 0, ao: UInt8 = 0) {
        let p = s.facade(side, along: along, out: out - inset, width: width, depth: depth)
        box(p.x, p.y, z, p.w, p.d, height, color, material, emission: emission, group: group, ao: ao)
    }

    // MARK: Walls

    mutating func shell(_ part: Part, quoins: Bool) {
        let s = part.s, eave = part.eave
        box(s.x, s.y, 0, s.w, s.d, 5, Palette.plinth, ao: 70)
        box(s.x + 1, s.y + 1, 5, s.w - 2, s.d - 2, 1, Palette.plinthCap)
        box(s.x + inset, s.y + inset, 6, s.w - 2 * inset, s.d - 2 * inset, eave - 6, part.facade)
        for side in [false, true] { masonry(part, side: side) }
        if quoins { self.quoins(s, eave: eave, color: CityVoxelCivic.mix(part.facade, Palette.paper, 0.55)) }
        box(s.x + 1, s.y + 1, eave - 6, s.w - 2, s.d - 2, 3, CityVoxelCivic.mix(part.facade, Palette.paper, 0.3))
        box(s.x, s.y, eave - 3, s.w, s.d, 3, Palette.cornice)
        if let ruin {
            for side in [false, true] {
                CityVoxelRuins.wall(&stack, span: s.insetFace(side: side, by: inset), bottom: 6,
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
    mutating func window(_ s: Span, _ side: Bool, center: Int, z: Int, width: Int, height: Int, arched: Bool, group: UInt16) {
        let a = center - width / 2
        if shut || decay == .overgrown && (center + z) % 5 != 0 {
            CityVoxelRuins.window(&stack, span: s.insetFace(side: side, by: inset),
                                  side: side, x: a, z: z, width: width, height: height,
                                  sequence: center + z, relief: inset)
            return
        }
        aperture(s, side, a: a, z: z, width: width, height: height, arched: arched, glazing: true, group: group)
        face(s, side, a + 1, z + 1, width - 2, max(2, height / 4), out: 1,
             Palette.coolGlass, .glass, emission: 225, group: group)
        face(s, side, a + 2, z + height / 2, 2, height / 3, out: 1, Palette.glint, .glass)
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

    private mutating func aperture(_ s: Span, _ side: Bool, a: Int, z: Int, width: Int, height: Int,
                                    arched: Bool, glazing: Bool, group: UInt16 = 0) {
        let skirt = glazing ? 1 : 0
        var courses = [(a, z, width, height)]
        if arched { courses += [(a + 2, z + height, width - 4, 3), (a + 5, z + height + 3, width - 10, 2)] }
        for (x, y, w, h) in courses { face(s, side, x - 1, y - skirt, w + 2, h + 1 + skirt, Palette.ink, ao: 80) }
        for (x, y, w, h) in courses {
            face(s, side, x, y, w, h, glazing ? Palette.coolGlass : Palette.interior,
                 glazing ? .glass : .matte, emission: glazing ? 170 : 0, group: group, ao: glazing ? 0 : 90)
        }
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
        for (x, y, tw, th) in transoms {
            face(s, false, x, y, tw, th, Palette.skyGlass, .glass, emission: 210, group: RoomEmissionMask.transom)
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
        disk(s, center: center, z: z, radius: radius, depth: 2, Palette.trim, .stone)
        disk(s, center: center, z: z, radius: radius - 3, depth: 2, Palette.ink, .stone)
        disk(s, center: center, z: z, radius: radius - 4, depth: 2, Palette.coolGlass, .glass)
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

    // Slate bands, plaster infill, and zinc verge are the same construction
    // on a pitched shed and on each train of north-light saw teeth.
    private mutating func roofCourse(_ part: Part, acrossX: Bool, offset: Int, band: Int,
                                     height: Int, gauge: Int, shade: UInt32, tilt: Float) {
        let s = part.s, z = part.eave
        let axisStart = acrossX ? s.x : s.y
        let lo = max(offset, acrossX ? inset : 0)
        let hi = acrossX ? min(offset + band, s.w - inset) : offset + band
        func row(_ along: Int, _ u: Int, _ z: Int, _ l: Int, _ w: Int, _ h: Int, _ color: UInt32,
                 _ material: CityVoxelMaterial, normal: SIMD3<Float>? = nil) {
            let p = (acrossX ? s.y : s.x) + along, q = axisStart + u
            box(acrossX ? q : p, acrossX ? p : q, z, acrossX ? w : l, acrossX ? l : w, h, color, material, normal: normal)
        }
        let length = acrossX ? s.d : s.w
        let normal = acrossX ? SIMD3<Float>(tilt, 0, 1) : SIMD3<Float>(0, tilt, 1)
        row(inset, lo, z - 2, length - 2 * inset, hi - lo, height + 2, part.facade, .stone)
        row(0, offset, z + height - 2, length, band, gauge + 2, shade, .slate, normal: normal)
        row(length - 2, offset, z + height - 3, 2, band, gauge + 4, Palette.zinc, .metal, normal: acrossX ? normal : nil)
    }

    mutating func gable(_ part: Part, skylights: Int) {
        let s = part.s, eave = part.eave, rise = part.top - eave, run = s.w
        let step = max(1, rise * 12 / run), tilt = Float(rise * 2) / Float(run)
        let gap = 8, segment = (s.d - 20 - gap * (skylights - 1)) / max(1, skylights)
        for x in stride(from: 0, to: run, by: 6) {
            let band = min(6, run - x), mid = 2 * x + band
            let h = max(0, rise - abs(mid - run) * rise / run)
            let bend = mid < run ? -tilt : tilt
            roofCourse(part, acrossX: true, offset: x, band: band, height: h, gauge: step,
                       shade: x.isMultiple(of: 12) ? Palette.slate : Palette.slateLight, tilt: bend)
            if abs(mid - run) < 28 {
                for bay in 0..<skylights {
                    box(s.x + x, s.y + 10 + bay * (segment + gap), eave + h - 1, band, segment, step + 2,
                        Palette.skyGlass, .glass, normal: SIMD3(bend, 0, 1))
                }
            }
        }
        box(s.x + run / 2 - 4, s.y, part.top - 1, 8, s.d, 3, Palette.zincDark, .metal)
    }

    mutating func sawtooth(_ part: Part, teeth: Int) {
        let s = part.s, eave = part.eave, rise = part.top - eave, width = (s.w - 2 * inset) / 4
        for tooth in 0..<teeth {
            let start = s.d * tooth / teeth, end = s.d * (tooth + 1) / teeth, run = end - start - 4
            for y in stride(from: 0, to: run, by: 6) {
                let band = min(6, run - y), h = rise * (2 * y + band) / (2 * run)
                roofCourse(part, acrossX: false, offset: start + y, band: band, height: h, gauge: max(1, rise * band / run),
                           shade: y.isMultiple(of: 12) ? Palette.slate : Palette.slateLight, tilt: -Float(rise) / Float(run))
            }
            let y = s.y + end - 4
            box(s.x + inset, y, eave - 2, s.w - 2 * inset, 4, rise, Palette.zincDark, .metal)
            for pane in 0..<4 {
                let x = s.x + inset + pane * width
                box(x + 3, y + 1, eave + 1, width - 6, 3, rise - 5, Palette.coolGlass, .glass)
                box(x + 8, y + 3, eave + rise / 2, 3, 1, rise / 3, Palette.glint, .glass)
                for seam in stride(from: x + 17, to: x + width - 8, by: 14) {
                    box(seam, y + 2, eave + 1, 2, 2, rise - 5, Palette.zinc, .metal)
                }
            }
            box(s.x, y - 1, part.top - 3, s.w, 5, 3, Palette.zinc, .metal)
            box(s.x, y + 1, eave - 3, s.w, 3, 3, Palette.zincDark, .metal)
        }
    }

    /// Flat slate lid inside a coping ring that reaches the footprint edge,
    /// with standing seams across its long run.
    mutating func flatLid(_ part: Part, openEnds: Bool = false) {
        let s = part.s, z = part.eave - 3, h = part.top - z
        if openEnds {
            box(s.x, s.y, z, s.w, s.d, h - 2, Palette.slate, .slate)
        } else {
            box(s.x + inset, s.y + inset, z, s.w - 2 * inset, s.d - 2 * inset, h - 2, Palette.slate, .slate)
            let acrossX = s.w >= s.d
            for u in stride(from: 16, to: (acrossX ? s.w : s.d) - 8, by: 16) {
                let x = s.x + (acrossX ? u : inset), y = s.y + (acrossX ? inset : u)
                box(x, y, part.top - 2, acrossX ? 1 : s.w - 2 * inset, acrossX ? s.d - 2 * inset : 1, 1, Palette.slateLight, .slate)
            }
            for x in [s.x, s.maxX - inset] { box(x, s.y, z, inset, s.d, h, Palette.cornice) }
        }
        for y in [s.y, s.maxY - inset] { box(s.x, y, z, s.w, inset, h, Palette.cornice) }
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
        if decay != .maintained {
            CityVoxelRuins.crackChimney(&stack, x: c.x, y: c.y, w: c.w, d: c.d, top: top)
        }
    }

    // MARK: Archetypes

    mutating func hallPart(_ type: CivicArchetype, at index: Int, parts: [Part], doors: [Doorway],
                           entrance: CityVoxelCivic.HallLook.Entrance, pivot: CGPoint) {
        let part = parts[index], s = part.s, eave = part.eave, top = part.top
        if type == .workshop && index == 2 {
            box(s.x, s.maxY - inset, 0, s.w, inset, 5, Palette.plinth, ao: 70)
            box(s.x - inset, s.y + inset, 5, s.w + 2 * inset, s.d - 2 * inset, eave - 5, part.facade)
            masonry(part, side: false)
            flatLid(part, openEnds: true)
            return
        }

        let sawmill = type == .assembly && index == 0
        shell(part, quoins: sawmill || (type == .workshop && index == 1))
        door(s, doors[index], entrance: entrance)
        if sawmill {
            let pier = CityVoxelCivic.mix(part.facade, Palette.ink, 0.12)
            let start = parts[1].s.maxX - s.x
            for side in [false, true] {
                let bays = side ? 4 : 5, a = side ? inset : start, end = side ? s.d - inset : s.w
                let pitch = (end - a) / bays
                for bay in 1..<bays { face(s, side, a + pitch * bay - 4, 6, 8, eave - 12, depth: 2, pier) }
            }
            let main = doors[index], z = 19 + main.door.height
            face(s, false, main.along - 18, z, 36, 7, depth: 2, Palette.trimLight)
            face(s, false, main.along - 12, z + 3, 24, 1, out: 2, Palette.ink)
            sawtooth(part, teeth: type.paneCount)
        } else if type == .workshop {
            gable(part, skylights: 3)
            oculus(s, center: s.w / 2, z: CityScale.texels(2.7), radius: 16)
        } else {
            flatLid(part)
            if type == .assembly {
                for vent in CityRenderer.annexVents {
                    let x = CityScale.texels(vent.x - pivot.x), y = CityScale.texels(vent.y - pivot.y)
                    let z = top - 2, cap = CityScale.texels(2.5)
                    box(x - 12, y - 12, z, 25, 25, cap - z, Palette.zinc, .metal)
                    for louvre in stride(from: z + 4, to: cap - 3, by: 4) {
                        box(x + 13, y - 10, louvre, 1, 21, 1, Palette.zincDark, .metal)
                        box(x - 10, y + 13, louvre, 21, 1, 1, Palette.zincDark, .metal)
                    }
                    box(x - 9, y - 9, cap - 1, 18, 18, 1, Palette.ink, .metal)
                }
                return
            }
            if index != 0 {
                let x = s.x + s.w / 2 - 10
                for y in [s.maxY - 92, s.maxY - 44] {
                    box(x, y, top - 2, 20, 16, 3, Palette.zincDark, .metal)
                    box(x + 2, y + 2, top - 1, 16, 12, 3, Palette.skyGlass, .glass, normal: SIMD3(0, 0.35, 1))
                }
            }
            guard index != 2 else { return }
            let side = index == 1, count = side ? 4 : 7
            let low = side ? parts[0].s.maxY - s.y : parts[1].s.maxX - s.x
            let high = side ? s.d - inset : parts[2].s.x - s.x
            let pitch = (high - low) / count
            for bay in 0..<count {
                let center = low + pitch * bay + pitch / 2
                if side || abs(center - doors[0].along) >= pitch / 2 { archway(s, side, center: center, width: 28, height: 40) }
            }
            if !side { clerestory(part, pivot: pivot, top: CityScale.texels(type.maxHeight)) }
        }
    }

    private mutating func clerestory(_ part: Part, pivot: CGPoint, top: Int) {
        let x = CityScale.texels(7 - pivot.x), y = CityScale.texels(3.4 - pivot.y)
        let right = CityScale.texels(15 - pivot.x), front = CityScale.texels(5.2 - pivot.y)
        let base = part.top - 2, width = (right - x - 4) / 3
        box(x + 2, y + 2, base, right - x - 4, front - y - 4, top - 4 - base, part.facade)
        for bay in 0..<3 {
            let u = x + 2 + bay * width
            box(u + 2, front - 2, base + 3, width - 4, 1, top - 9 - base, Palette.ink, ao: 80)
            box(u + 3, front - 2, base + 4, width - 6, 1, top - 11 - base, Palette.coolGlass, .glass)
            box(u + width / 2 - 1, front - 2, base + 4, 2, 2, top - 11 - base, Palette.trim, .wood)
        }
        box(x, y, top - 4, right - x, front - y, 4, Palette.slate, .slate)
        box(x, front - 1, top - 5, right - x, 1, 2, Palette.zinc, .metal)
    }

    /// An open arcade is circulation space, not a glazed room.
    private mutating func archway(_ s: Span, _ side: Bool, center: Int, width: Int, height: Int) {
        let a = center - width / 2, z = 6
        aperture(s, side, a: a, z: z, width: width, height: height, arched: true, glazing: false)
        for column in [a - 6, a + width + 1] {
            face(s, side, column, z, 5, height, depth: 2, Palette.trimLight)
            face(s, side, column - 1, z + height - 2, 7, 3, depth: 3, Palette.trim)
        }
        face(s, side, center - 2, z + height + 5, 4, 4, depth: 2, Palette.trim)
    }

    // MARK: Silo

    mutating func silo(_ mass: CivicMass, radius: Int,
                       lanterns: [(x: Int, y: Int, z: Int)]) {
        let body = radius - inset
        let eave = CityScale.texels(mass.h), top = CityScale.texels(mass.roofH)
        if decay == .reclaimed {
            CityVoxelRuins.siloFootings(&stack, radius: radius, x: 0, y: 0, unit: 3, seed: UInt32(seed))
            return
        }
        if ruin == .collapsed || decay == .derelict {
            cylinder(radius, z: 0, h: 4, lift: 0.5, ao: 64) { _ in CityVoxelRuins.char }
            CityVoxelRuins.siloRing(&stack, radius: body, eave: eave, seed: UInt32(seed), stage: decay)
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

        // These service slits are not offices.
        let slitGlass = shut ? CityVoxelRuins.cavity : Palette.coolGlass
        let ax = body * 93 / 100, ay = body * 37 / 100, az = eave * 55 / 100
        box(ax - 1, ay - 2, az - 1, 3, 5, 13, Palette.trim)
        box(ax, ay - 1, az, 3, 3, 11, slitGlass, .glass)
        let bx = body * 47 / 100, by = body * 88 / 100, bz = eave * 72 / 100
        box(bx - 2, by - 1, bz - 1, 5, 3, 13, Palette.trim)
        box(bx - 1, by, bz, 3, 3, 11, slitGlass, .glass)

        // Memory gauge at the 45° flank: glass tube filled by bucket, brass caps and ticks.
        let g = Int(Float(body) * 0.7071) - 1, z0 = 14, span = eave - 34
        for quarter in 0..<4 {
            let z = z0 + span * quarter / 4
            let h = z0 + span * (quarter + 1) / 4 - z
            let group = RoomEmissionMask.gauge + UInt16(quarter)
            box(g - 2, g - 2, z, 5, 5, h, Palette.gaugeEmpty, .glass, emission: 225, group: group)
            box(g - 1, g + 2, z, 1, 1, h, Palette.gaugeEmpty, .glass, emission: 255, group: group)
            box(g + 2, g - 1, z, 1, 1, h, Palette.gaugeEmpty, .glass, emission: 255, group: group)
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
        box(-dw / 2, body + 1, 6 + dh, dw, 1, 5, Palette.skyGlass, .glass, emission: 200, group: RoomEmissionMask.transom)
        box(-dw / 2 + 3, body + 1, 11 + dh, dw - 6, 1, 2, Palette.skyGlass, .glass, emission: 200, group: RoomEmissionMask.transom)
        if shut {
            box(-dw / 2 - 2, body + 2, 5 + dh / 3, dw + 4, 1, 3, Palette.board, .wood)
            box(-dw / 2 - 2, body + 2, 5 + dh * 2 / 3, dw + 4, 1, 3, Palette.board, .wood)
        }
        box(-dw / 2 - 4, body + 2, 5, 3, 1, dh + 10, Palette.trimLight)
        box(dw / 2 + 1, body + 2, 5, 3, 1, dh + 10, Palette.trimLight)
        box(-dw / 2 - 4, body + 2, 5 + dh + 7, dw + 8, 1, 3, Palette.trimLight)
        box(-2, body + 2, 5 + dh + 6, 4, 1, 5, Palette.trim)

        // Brass lanterns flanking the door.
        for mount in lanterns {
            let x = mount.x, y = mount.y, z = mount.z
            box(x - 1, y - 3, z + 6, 2, 3, 2, CityVoxelProps.iron, .metal)
            box(x - 2, y, z - 1, 5, 5, 1, CityVoxelProps.iron, .metal)
            box(x - 2, y, z, 5, 5, 7, Palette.coolGlass, .glass, emission: 124, group: RoomEmissionMask.lantern)
            box(x - 1, y + 1, z + 1, 3, 4, 5, Palette.glint, .glass, emission: 248, group: RoomEmissionMask.lantern)
            box(x - 3, y - 1, z + 7, 7, 7, 2, CityVoxelProps.brass, .metal)
            box(x - 1, y + 1, z + 9, 2, 2, 1, CityVoxelProps.brass, .metal)
        }
        if decay == .weathered {
            let bay = max(8, radius / 3)
            // Missing dome courses open onto the near eave. A cut trapped
            // behind the intact lip reads as a solid roof at overview scale.
            stack.carve(x: -bay / 2, y: radius / 7, z: eave - 5,
                        w: bay + bay / 2, d: radius + 3, h: top - eave + 7)
            stack.carve(x: bay, y: radius * 2 / 5, z: eave - 9,
                        w: max(4, bay * 2 / 3), d: radius, h: top - eave + 11)
            CityVoxelRuins.tuft(&stack, x: body / 2, y: CityVoxelCivic.chord(body, body / 2), z: 4, size: 7)
        } else if decay == .overgrown {
            let bay = max(8, radius / 3), z = eave * 2 / 3
            for section in 0..<3 {
                let x = (section - 1) * bay
                let drop = section == 1 ? 0 : max(4, eave / 12)
                stack.carve(x: x, y: section == 1 ? -radius / 3 : 0, z: z + drop,
                            w: bay, d: 2 * radius, h: top - z + 1)
            }
            let x = body * 3 / 5, y = CityVoxelCivic.chord(body, x)
            for step in stride(from: 4, to: eave * 2 / 3, by: 6) {
                stack.box(x + step / 6 % 3, y - 2, step, 8, 5, 8,
                          step.isMultiple(of: 12) ? 0x829A53 : CityVoxelRuins.leaf, material: .foliage)
            }
            CityVoxelRuins.rubbleChip(&stack, x: -radius / 3, y: radius, z: 0, seed: UInt32(seed))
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
    /// Draws the voxel hall stack in lot-local plinth space, or with `shadow`
    /// casts it onto `context`.
    func drawVoxelCivicHalls(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample, shadow: Bool,
                             courtyardWing: Int? = nil) {
        let type = plot.civicArchetype
        let tier = ruinTier(for: plot)
        let light = CityWindowLight(darkness: sample.night)
        let look = CityVoxelCivic.HallLook(plot: plot, ruin: tier, decay: power.stage(for: plot.id))
        let suffix = courtyardWing.map { ".wing.\($0)" } ?? ""
        drawCivic(&context, plot: plot, light: light, shadow: shadow, silo: false,
                  key: look.key(type) + suffix, silhouette: look.silhouetteKey(type) + suffix) {
            CityVoxelCivic.hall(type, look: look, courtyardWing: courtyardWing)
        }
    }

    /// Draws the voxel memory silo in lot-local plinth space, lit by its own
    /// lanterns, or with `shadow` casts it onto `context`.
    func drawVoxelCivicSilo(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample, shadow: Bool) {
        let type = plot.civicArchetype
        let light = CityWindowLight(darkness: sample.night)
        let tier = ruinTier(for: plot)
        let look = CityVoxelCivic.SiloLook(state: CalmCityStyle.buildingState(for: plot), ruin: tier, decay: power.stage(for: plot.id))
        drawCivic(&context, plot: plot, light: light, shadow: shadow, silo: true,
                  key: look.key(type, silo: true), silhouette: look.silhouetteKey(type, silo: true)) {
            CityVoxelCivic.silo(type, look: look)
        }
    }

    private func drawCivic(_ context: inout GraphicsContext, plot: CityPlot, light: CityWindowLight, shadow: Bool,
                           silo: Bool, key: String, silhouette: String, build: () -> CityVoxelStack) {
        let type = plot.civicArchetype
        let pivot = silo ? CityVoxelCivic.siloPivot(type) : CityVoxelCivic.hallPivot(type)
        let at = IsoProjection.project(pivot.x, pivot.y)
        if shadow {
            drawVoxelShadow(context: &context, key: silhouette, at: at, modelKey: key, build: build)
        } else {
            let lights = CityVoxelCivic.siloLanternLights(type, from: pivot, power: civicLanternPower(for: plot, light: light))
            drawVoxel(context: &context, key: key, at: at, extraLights: lights, nearbyLights: !silo,
                      emission: civicEmission(for: plot, light: light, silo: silo), build: build)
        }
    }

    private func civicEmission(for plot: CityPlot, light: CityWindowLight, silo: Bool = false) -> RoomEmissionMask {
        let state = CalmCityStyle.buildingState(for: plot)
        guard sitePose(for: plot).powered, !power.brownout(plot.id) else { return .empty }
        if let ruin = ruinTier(for: plot) {
            let warning = ruin == .quarantined ? ruinWarning(for: plot) : 0
            return RoomEmissionMask(plan: nil, occupied: [], powered: warning > 0, light: light,
                                    material: .init(warning: warning))
        }
        let plan = silo ? nil : buildingPlans[BuildingID(plotID: plot.id, slot: 0)]
        return RoomEmissionMask(plan: plan, occupied: occupiedRooms, powered: state == .free || state == .allocated,
                                light: light, material: .init(running: state == .allocated,
                                                             memory: silo ? min(4, max(0, plot.memoryBucket ?? 0)) : 0))
    }

    private func civicLanternPower(for plot: CityPlot, light: CityWindowLight) -> Float {
        guard sitePose(for: plot).powered, !self.power.brownout(plot.id) else { return 0 }
        let power = CityVoxelCivic.lanternPower * Float(light.amount)
        return switch ruinTier(for: plot) {
        case .abandoned, .collapsed: 0
        case .quarantined: power * Float(ruinWarning(for: plot)) / 8
        case nil:
            switch CalmCityStyle.buildingState(for: plot) {
            case .allocated, .free: power
            case .drained, .unknown: 0
            }
        }
    }

    /// Deck lights and both ends of the powered chain share the render pose.
    func gatherCivicLights(into field: CityVoxelFrame, plan: CityRenderPlan) {
        let light = CityWindowLight(darkness: field.sample.night)
        guard light.isOn else { return }
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        for plot in plan.lightPlots where plot.isCivic {
            let pose = sitePose(for: plot)
            guard pose.powered else { continue }
            let load = Float(min(1, plot.cpuFraction ?? 0))
            for point in [pose.site.powerAnchor, pose.tetherSocket] {
                field.emit(SIMD3(Float(point.x), Float(point.y), Float(point.z + 0.12)),
                           0x65DEFF, 3.8, (0.48 + 0.96 * load) * Float(light.amount))
            }
            if let rooms = buildingPlans[BuildingID(plotID: plot.id, slot: 0)] {
                let mask = civicEmission(for: plot, light: light)
                if mask.hasRooms {
                    for room in rooms.apertures where mask.contains(room.room.index + 1) {
                        let p = room.anchor
                        field.emit(SIMD3(Float(p.x), Float(p.y), Float(p.z + pose.lift)), mask.material.warm,
                                   56 / density, 0.13 * Float(light.amount))
                    }
                }
            }
            let power = civicLanternPower(for: plot, light: light)
            guard power > 0 else { continue }
            let pivot = CityVoxelCivic.siloPivot(plot.civicArchetype)
            let base = SIMD3(Float(plot.x + pivot.x), Float(plot.y + pivot.y), Float(pose.deckZ)) * density
            for light in CityVoxelCivic.siloLanternLights(plot.civicArchetype, from: pivot, power: power) {
                field.add(CityPixelLight(position: base + light.position, color: light.color,
                                         radius: light.radius, intensity: light.intensity))
            }
        }
    }
}

enum RuinTier: Int, Comparable, Sendable {
    case quarantined, abandoned, collapsed

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var dark: Bool { self >= .abandoned }

    static func tier(for plot: CityPlot) -> Self? {
        let node = plot.node
        // State and flags may come from sinfo shorthand or the structured feed.
        // A closed lot alone says nothing: unknown allocation, reservations and
        // a routine restart are not demolition evidence.
        let state = (node.schedulerState ?? node.state).lowercased()
        let label = node.stateLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if state.contains("*") || ["down", "not responding", "not_responding", "failed", "failing"].contains(label) {
            return .collapsed
        }
        var quarantined = label == "maintenance", abandoned = label == "powered down" || label == "offline"
        var drain = label == "drain" || label == "draining"
        for token in state.split(whereSeparator: { $0 == "+" || $0 == "," }) {
            switch token.drop(while: \.isWhitespace).prefix(while: { $0.isLetter || $0 == "_" }) {
            case "down", "not_responding", "no_resp", "fail", "failed", "failing": return .collapsed
            case "maint", "draining", "drng": quarantined = true
            case "drained", "drned", "power_down", "powered_down", "offline": abandoned = true
            case "drain": drain = true
            default: break
            }
        }
        if quarantined { return .quarantined }
        if abandoned { return .abandoned }
        // Ambiguous DRAIN is refurbishment while allocations remain active.
        if drain {
            let active = node.jobs.contains { $0.state == "RUNNING" || $0.state == "COMPLETING" }
                || node.gres.contains { ($0.used ?? 0) > 0 } || (node.cpu?.allocated ?? 0) > 0
            return active ? .quarantined : .abandoned
        }
        return nil
    }
}

/// Static damage shared by a pavilion's lit stamp and its cast-shadow model.
/// All model coordinates remain in the pavilion's local texel grid.
enum CityVoxelRuins {
    static let cavity: UInt32 = 0x282e39
    static let splinter: UInt32 = 0x856447
    static let amberCloth: UInt32 = 0xF4B733
    static let leaf: UInt32 = 0x4b694a

    /// An amber service box with a short white-hot discharge at the fault.
    static func serviceBeacon(arc: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-13, -12, 0, 26, 24, 6, 0x464858, material: .metal)
        stack.box(-9, -8, 6, 18, 16, 14, 0xF59B35, material: .glass, emission: 170)
        stack.box(-10, -9, 20, 20, 18, 3, 0x645D59, material: .metal)
        if arc {
            for sign in [-1, 1] {
                for i in 0..<6 {
                    let x = sign * (6 * i + (i.isMultiple(of: 2) ? 6 : 0))
                    stack.box(x - 4, -2, 23 + 5 * i, 9, 5, 6, 0xFFF1B0, material: .glass, emission: 255)
                }
            }
        }
        return stack
    }

    static func apron(of plot: CityPlot) -> CGRect {
        CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).insetBy(dx: -3.5, dy: -3.5)
    }

    private static let barricadeObstacles: Set<CityOccupancy.Tag> = [
        .road, .avenue, .river, .bridge, .parkingLot, .parkingDriveway, .plot, .building, .shop,
        .tree, .lamp, .intersection, .prop, .parkedCar, .fixture
    ]

    /// Prefer the front curb, sliding along it rather than blocking a car
    /// berth or a permanent prop. Keep the complete model outside the plinth.
    static func barricadeAnchor(for plot: CityPlot, occupancy: CityOccupancy) -> CGPoint? {
        let midX = plot.x + plot.w / 2
        let half = CityScale.world(CityVoxelProps.barricadeLength / 2)
        let back = CityScale.world(CityVoxelProps.barricadeDepth / 2)
        let right = CityScale.world(CityVoxelProps.barricadeConeX + 6)
        let front = max(back, CityScale.world(CityVoxelProps.barricadeConeY + 6))
        let width = half + right
        let y = plot.y + plot.d + back + 0.06
        for index in 0..<7 {
            let offset = CGFloat((index + 1) / 2) * (width + 0.04) * (index.isMultiple(of: 2) ? 1 : -1)
            let x = midX + offset
            guard x - half > plot.x, x + right < plot.x + plot.w else { continue }
            let extent = CGRect(x: x - half, y: y - back, width: width, height: back + front)
            if occupancy.isClear(rect: extent, blockedBy: barricadeObstacles) { return CGPoint(x: x, y: y) }
        }
        return nil
    }

    static let char: UInt32 = 0x342D2F
    static let burntTimber: UInt32 = 0x614034
    static let ironFlange: UInt32 = 0x976049
    static let ember: UInt32 = 0xEA5D2D
    static let emberCore: UInt32 = 0xFFAD55

    /// Damage to a still-recognizable building. Cuts cross all overlapping
    /// tiles, fascia and solid backing; the exposed members sit inside them.
    static func weather(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan,
                        roofTop: Int, bottom: Int, stage: AbandonmentStage, seed: UInt32,
                        rootWall: CityVoxelBuildings.RoofSpan? = nil) {
        guard stage == .weathered || stage == .overgrown else { return }
        let x = span.x, y = span.y, w = span.w, d = span.d, eave = span.z
        let top = max(roofTop + 8, eave + 10)
        let height = max(12, eave - bottom)
        let holeX = x + w * (53 + Int(seed % 12)) / 100
        let holeY = y + d * (56 + Int((seed >> 8) % 11)) / 100
        if stage == .weathered {
            let a = max(7, w / 9), b = max(7, d / 8)
            for row in 0..<3 {
                let retreat = row == 1 ? 0 : a / 4
                stack.carve(x: holeX - a / 2 + retreat, y: holeY + b * row / 3, z: eave - 4,
                            w: a - 2 * retreat, d: b * (row + 1) / 3 - b * row / 3, h: top - eave + 4)
            }
            let chip = min(14, max(6, min(w, d) / 8))
            let cornerX = x + w - chip, cornerY = y + d - chip
            stack.carve(x: cornerX + chip / 2, y: cornerY + chip / 2, z: eave - 15,
                        w: chip + 26, d: chip + 26, h: top - eave + 15)
            stack.carve(x: cornerX, y: cornerY, z: eave - 7,
                        w: chip + 26, d: chip + 26, h: top - eave + 7)
            tuft(&stack, x: holeX, y: holeY + b / 2, z: eave - 4, size: min(15, max(6, (top - eave) / 6)))
            let wall = rootWall ?? span
            tuft(&stack, x: wall.x + wall.w / 4, y: wall.y + wall.d + 3, z: bottom, size: 7)
        } else {
            let a = max(11, w * 38 / 100)
            let left = holeX - a * 2 / 3
            let sill = eave - max(8, height * 36 / 100)
            let innerY = y + d / 4
            let run = y + d - innerY
            // A stepped cave-in crosses the eave and upper facade. Stop it
            // at a surviving floor, which can be seen from the roof opening.
            for section in 0..<4 {
                let start = a * section / 4, end = a * (section + 1) / 4
                let shoulder = section == 0 || section == 3
                let z = sill + (shoulder ? height / 8 : section * 2)
                let rear = innerY + (shoulder ? run / 5 : 0)
                stack.carve(x: left + start, y: rear, z: z, w: end - start, d: y + d + 28 - rear, h: top - z)
            }
            // Crested masonry at the edge of the remaining floor, not loose
            // rafters suspended at the former roofline.
            for section in 0..<4 {
                let start = left + a * section / 4
                let end = left + a * (section + 1) / 4
                let shoulder = section == 0 || section == 3
                let z = sill + (shoulder ? height / 8 : section * 2)
                let rear = innerY + (shoulder ? run / 5 : 0)
                stack.box(start, rear - 4, z - 4, end - start, 9 - section, 4,
                          0x776252, material: .stone, ao: 30)
            }
            let wall = rootWall ?? span
            for side in [false, true] {
                let length = side ? wall.d : wall.w
                for run in 0..<2 {
                    let root = length * (side ? 18 + run * 50 : 13 + run * 66) / 100
                    let climb = (wall.z - bottom) * (run == 0 ? 69 : 92) / 100
                    for z in stride(from: 0, to: climb, by: 6) {
                        let u = root + (z / 12 + run) % 4 * 2
                        let v = bottom + z
                        let px = side ? wall.x + wall.w - 3 : wall.x + u
                        let py = side ? wall.y + u : wall.y + wall.d - 3
                        stack.box(px, py, v, 5, 5, 7, 0x435B38, material: .foliage)
                        if (z / 6 + run) % 3 != 1 {
                            stack.box(px + (side ? 3 : -2), py + (side ? -2 : 3), v + 2, side ? 4 : 10,
                                      side ? 10 : 4, 5, z.isMultiple(of: 12) ? 0x829A53 : leaf, material: .foliage)
                        }
                    }
                }
            }
            pile(&stack, x: left + a / 2, y: wall.y + wall.d + 7, z: bottom,
                 width: min(a, 43), depth: min(d / 3, 30), rise: min(15, height / 5), seed: seed, hot: false)
        }
    }

    static func crackChimney(_ stack: inout CityVoxelStack, x: Int, y: Int, w: Int, d: Int, top: Int) {
        let step = max(2, w / 8)
        for index in 0..<4 {
            stack.carve(x: x + w * 2 / 3 - index * step, y: y + d - max(3, d / 3), z: top - 4 - 3 * index,
                        w: step + (index == 0 ? 4 : 2), d: d / 2 + 4, h: index == 0 ? 6 : 4)
        }
    }

    /// Discontinuous runs at the original wall line, with earth and weeds
    /// climbing to the broken cap. Coordinates may be native or coarse.
    static func footings(_ stack: inout CityVoxelStack, x: Int, y: Int, w: Int, d: Int,
                         z: Int, unit: Int, seed: UInt32) {
        guard w >= 8 * unit, d >= 8 * unit else { return }
        for edge in 0..<4 {
            let alongX = edge.isMultiple(of: 2)
            let length = alongX ? w : d
            let pieces = min(10, max(3, length / (11 * unit)))
            for piece in 0..<pieces {
                let roll = seed &+ UInt32(edge * 23 + piece) &* 0x9e37_79b9
                guard (roll >> 20) % 7 < 3 else { continue }
                let start = length * piece / pieces + unit
                let run = max(2 * unit, (length / pieces) * (50 + Int((roll >> 11) % 36)) / 100)
                let breadth = 2 * unit
                let px = x + (alongX ? start : edge == 1 ? 0 : w - breadth)
                let py = y + (alongX ? (edge == 0 ? 0 : d - breadth) : start)
                let h = unit * (1 + Int((roll >> 28) % 3))
                stack.box(px, py, z, alongX ? run : breadth, alongX ? breadth : run, h,
                          piece.isMultiple(of: 2) ? 0x817D6C : 0x9A927B, material: .stone, ao: 28)
                stack.box(px, py, z, alongX ? run / 2 : breadth, alongX ? breadth : run / 2, h + unit,
                          0x758052, material: .foliage)
            }
        }
    }

    static func tuft(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, size: Int) {
        stack.box(x - size / 2, y - size / 3, z, size, max(2, size * 2 / 3), 2, leaf, material: .foliage)
        stack.box(x, y, z + 1, 2, 2, size, 0x819958, material: .foliage)
        stack.box(x - 2, y + 1, z + 1, 2, 2, max(2, size * 2 / 3), 0x6F874B, material: .foliage)
    }

    static func sapling(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, size h: Int) {
        let a = max(2, h / 4)
        stack.box(x, y, z, max(1, h / 9), max(1, h / 9), h, 0x716147, material: .wood)
        stack.box(x - a, y - a / 2, z + h / 2, 2 * a + 1, a + 1, a, 0x576F42, material: .foliage)
        stack.box(x - a / 2, y - a, z + 2 * h / 3, a + 1, 2 * a + 1, a, 0x748B4E, material: .foliage)
        stack.box(x - a / 2, y - a / 2, z + h - a / 2, a + 1, a + 1, a, 0x92A75E, material: .foliage)
    }

    private static func wallLoss(_ stage: AbandonmentStage) -> Int {
        stage == .derelict ? 29 : stage == .overgrown ? 13 : 0
    }

    static func shellTop(bottom: Int, eave: Int, stage: AbandonmentStage) -> Int {
        let height = max(16, eave - bottom)
        // Maximum wall tooth, plus the exposed cap or member end. Low
        // shells can be shorter than their new saplings.
        return bottom + max(34, height * (103 - wallLoss(stage)) / 100 + 8)
    }

    /// An open shell: walls have real thickness, holes traverse that thickness,
    /// and the rear wall and low floor are visible *behind* them. No intact
    /// core, roof, glass, or equipment is constructed underneath the ruin.
    struct Collapse {
        let span: CityVoxelBuildings.RoofSpan
        let bottom: Int
        let seed: UInt32
        var entrance: Int? = nil
        var entranceWidth: Int? = nil

        private static let masonry: [UInt32] = [0x776252, 0x65544A, 0x65544A, 0x4B403A, 0x574846, 0x574846, 0x574846]
        private static let backing: [UInt32] = [0x8A7060, 0x7E6556, 0x785D51, 0x927664]
        private var height: Int { max(16, span.z - bottom) }
        private var thickness: Int { min(16, max(4, min(span.w, span.d) / 13)) }
        private var floor: Int { bottom + 3 }

        var ashMouth: SIMD3<Int> {
            SIMD3(entrance ?? span.x + span.w * 36 / 100, span.y + span.d - thickness / 3, floor + 11)
        }

        private func top(_ x: Int, _ y: Int, tooth: Int, stage: AbandonmentStage) -> Int {
            let u = (x - span.x) * 100 / span.w, v = (y - span.y) * 100 / span.d
            let skew = 36 + Int(seed % 13)
            let chip = (tooth * 419 + Int(seed >> 10)) % 17 - 8
            let intact = 95 - (u * skew + v * (76 - skew)) / 100
            return bottom + height * max(9, intact + chip - wallLoss(stage)) / 100
        }

        func dress(_ stack: inout CityVoxelStack, details: Bool = true, stage: AbandonmentStage = .maintained) {
            stack.box(span.x, span.y, bottom, span.w, span.d, 3, 0x615449, material: .stone, ao: 30)
            for face in 0..<4 { wall(&stack, face: face, stage: stage) }
            guard details else { return }

            // The short broken deck is keyed into both rear walls. Its
            // stepped ends expose joist sockets rather than hanging beams.
            let deck = max(floor + 2, bottom + height * (stage == .derelict ? 21 : 38) / 100)
            let width = min(span.w * 46 / 100, span.w - thickness)
            for band in 0..<5 {
                let x = span.x + width * band / 5, next = span.x + width * (band + 1) / 5
                let run = max(thickness + 2, span.d * (49 - 6 * band + 3 * (band % 2)) / 100)
                stack.box(x, span.y + 2, deck - 2, next - x, run, 5,
                          band.isMultiple(of: 2) ? 0x645449 : 0x756256, material: .stone, ao: 34)
                stack.box(x, span.y + run - 3, deck - 2, next - x - 1, 6, 2, burntTimber, material: .wood)
                if band == 2 || band == 3 {
                    // A clipped steel flange still embedded in the broken slab.
                    let lip = min(8, max(4, thickness))
                    stack.box(x, span.y + run + 1 - lip, deck + 2, next - x, lip, 3,
                              ironFlange, material: .metal, ao: 8)
                }
            }

            let mouth = ashMouth
            let rubbleW = min(span.w / 2, 62), rubbleD = min(span.d / 3, 43)
            pile(&stack, x: mouth.x, y: span.y + span.d - rubbleD / 2, z: floor,
                 width: rubbleW, depth: rubbleD, rise: min(height / 5, 20), seed: seed, hot: stage == .maintained)
            pile(&stack, x: span.x + span.w * 66 / 100, y: span.y + span.d / 2, z: floor,
                 width: rubbleW * 2 / 3, depth: rubbleD, rise: min(height / 4, 25), seed: seed ^ 0x9e37_79b9, hot: false)
            guard stage != .maintained else { return }
            for index in 0..<(stage == .weathered ? 2 : 5) {
                let x = span.x + span.w * (13 + 17 * index) / 100
                let y = span.y + span.d * (44 + (index * 13 + Int(seed % 31)) % 48) / 100
                tuft(&stack, x: x, y: y, z: floor, size: 6 + index)
                if stage >= .overgrown && index.isMultiple(of: 2) {
                    sapling(&stack, x: x, y: y, z: floor, size: min(30, max(12, height / 7)))
                }
            }
        }

        private func wall(_ stack: inout CityVoxelStack, face: Int, stage: AbandonmentStage) {
            let alongX = face < 2, street = face.isMultiple(of: 2)
            let length = alongX ? span.w : span.d
            let plane = street ? (alongX ? span.d : span.w) - thickness : 0
            let divisions = min(18, max(6, length / max(6, thickness)))
            let center = alongX ? (entrance.map { ($0 - span.x) * 100 / span.w } ?? 35) : 59
            let width = alongX ? entranceWidth.map { min(19, max(9, $0 * 65 / length)) } ?? 19 : 21
            struct Bay {
                let start, end, lintel, top, sill, roll: Int
                var grounded: Bool { sill == top }
            }
            let bays = (0..<divisions).map { index in
                let a = length * index / divisions, b = length * (index + 1) / divisions, mid = (a + b) / 2
                let high = top(span.x + (alongX ? mid : plane), span.y + (alongX ? plane : mid),
                               tooth: index + face * 23, stage: stage)
                let roll = Int(seed >> 11) + index * 119 + face * 19
                let position = mid * 100 / length
                let main = abs(position - center), light = abs(position - (center >= 50 ? 24 : 79))
                let secondary = alongX && length >= 120 && main > width + 6 && light <= 7
                let opening = street && (main <= width || secondary)
                let distance = secondary ? light : main
                let window = secondary || !alongX
                let rest = min(high, bottom + height * ((window ? 11 : 2) + distance / 3) / 100)
                let foot = opening ? rest : high
                let crown = min(high, max(foot, bottom + height * (47 - distance / 2 - roll % 8) / 100))
                return Bay(start: a, end: b, lintel: opening ? crown : floor, top: high, sill: foot, roll: roll)
            }
            // Carry lintels only as far as an overlapping masonry course can
            // reach from a pier. A severed lintel falls into the rubble heap.
            var supported = bays.map(\.grounded)
            for direction in [1, -1] {
                var previous = direction > 0 ? 0 : divisions - 1
                for index in stride(from: previous + direction, to: direction > 0 ? divisions : -1, by: direction) {
                    let a = bays[previous], b = bays[index]
                    if supported[previous], max(a.lintel, b.lintel) < min(a.top, b.top) {
                        supported[index] = true
                    }
                    previous = index
                }
            }
            for (index, bay) in bays.enumerated() {
                let a = bay.start, b = bay.end, roll = bay.roll
                let foot = bay.sill, high = bay.top
                func strip(_ p: Int, _ low: Int, _ thick: Int, _ h: Int, _ color: UInt32, ao: UInt8 = 27) {
                    stack.box(span.x + (alongX ? a : p), span.y + (alongX ? p : a), low,
                              alongX ? b - a : thick, alongX ? thick : b - a, h, color, material: .stone, ao: ao)
                }
                // The void is cut through both masonry and its inner lining.
                let crown = !bay.grounded && supported[index] ? bay.lintel : high
                for (low, finish) in [(floor, foot), (crown, high)] where finish > low {
                    let inset = roll % 3
                    strip(plane + (street ? 0 : inset), low, thickness - inset, finish - low, Self.masonry[roll % 7])
                    let inner = plane + (street ? 0 : thickness - 2)
                    strip(inner, low, 2, finish - low, Self.backing[(roll / 3) % Self.backing.count], ao: 12)
                    let edge = street ? plane + thickness - inset - 3 : plane + inset
                    let cap = min(3, finish - low)
                    strip(edge, finish - cap, 4, cap, 0x8D7460)
                    for z in stride(from: low + 5 + (street ? index % 2 * 2 : 0), to: finish - 3, by: max(7, thickness)) {
                        // A one-texel keyed course breaks up the exposed
                        // interior backing; no decal spans the empty bays.
                        strip(street ? edge + 1 : inner + 1, z, 2, 1, street ? 0x99816a : 0xA18772, ao: 15)
                    }
                }
                if stage >= .overgrown && street && index % 3 == 1 {
                    for z in stride(from: floor, to: min(foot, high), by: 8) {
                        let x = span.x + (alongX ? a : plane + thickness - 3)
                        let y = span.y + (alongX ? plane + thickness - 3 : a)
                        stack.box(x + (index + z / 8) % 3, y, z, alongX ? 8 : 5, alongX ? 5 : 8,
                                  min(9, foot - z), z.isMultiple(of: 16) ? leaf : 0x789356, material: .foliage)
                    }
                }
            }
        }
    }

    private static let rubbleTones: [UInt32] = [0x887363, 0xB19A7F, 0x866657, 0x4E4340]

    /// Interlocking masonry cores, broken slab chunks, and hot fractures.
    /// Units and datum are native texels, the same on the sidewalk as indoors.
    private static func pile(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int,
                             width: Int, depth: Int, rise: Int, seed: UInt32, hot: Bool = true) {
        let w = max(8, width), d = max(8, depth), h = max(5, rise)
        let skirt = max(2, h / 4)
        let coreW = w / 3, coreD = d / 3
        let crest = z + skirt + h / 2
        stack.box(x - w / 2, y - d / 2, z, w, d, skirt, 0x50443F, material: .stone, ao: 45)
        stack.box(x - coreW, y - coreD, z + skirt, 2 * coreW, 2 * coreD, h / 2, 0x69554A, material: .stone, ao: 29)
        for index in 0..<14 {
            let roll = seed &+ UInt32(index) &* 0x9E37_79B9
            let dx = (Int(roll % 25) - 12) * w / 26, dy = (Int((roll >> 9) % 23) - 11) * d / 24
            let inside = abs(dx) < coreW && abs(dy) < coreD
            let pz = inside ? crest : z + skirt - 1
            let px = x + dx, py = y + dy
            let bw = max(4, w * (15 + Int((roll >> 18) % 23)) / 100)
            let bd = max(4, d * (15 + Int((roll >> 27) % 20)) / 100)
            let bh = 3 + Int((roll >> 25) % 7)
            let material: CityVoxelMaterial = index.isMultiple(of: 5) ? .wood : index % 7 == 3 ? .metal : .stone
            let shade = material == .wood ? burntTimber : material == .metal ? ironFlange : rubbleTones[index % 4]
            stack.box(px - bw / 2, py - bd / 2, pz, bw, bd, bh, shade, material: material, ao: 40)
            stack.box(px - 1, py - 1, pz + bh, max(2, bw / 2), max(2, bd / 2), 2,
                      material == .stone ? 0xA58A72 : shade, material: material)
            if hot && index % 3 != 2 {
                stack.box(px, py, pz + bh + 2, 3 + index % 4, 3, 2, ember, material: .stone, emission: 166)
                stack.box(px + 1, py, pz + bh + 4, 2, 2, 1, emberCore, material: .stone, emission: 220)
            }
        }
    }

    /// At a plot lip the two linked heaps rest on different planes: a tall
    /// podium core and a lower debris fan that has fallen onto the curb.
    static func fallout(seed: UInt32, side: Bool, drop: Int, scale: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let inner = max(8, scale / 2)
        pile(&stack, x: side ? -inner : 0, y: side ? 0 : -inner, z: 0,
             width: side ? scale : scale * 2, depth: side ? scale * 2 : scale,
             rise: scale * 55 / 100, seed: seed)
        if drop > 0 {
            let lip = max(4, scale / 5)
            pile(&stack, x: side ? lip : scale / 3, y: side ? scale / 3 : lip, z: -drop,
                 width: side ? scale / 2 : scale, depth: side ? scale : scale / 2,
                 rise: scale / 3, seed: seed ^ 0xBB67_AE85)
        }
        return stack
    }

    static func siloFootings(_ stack: inout CityVoxelStack, radius: Int, x: Int, y: Int, unit: Int, seed: UInt32) {
        for index in 0..<16 {
            let roll = seed &+ UInt32(index) &* 0x9e37_79b9
            guard (roll >> 20) % 7 < 4 else { continue }
            let angle = Double(index) * .pi / 8
            let r = Double(radius - unit)
            let px = x + Int((cos(angle) * r).rounded()) - unit
            let py = y + Int((sin(angle) * r).rounded()) - unit
            let h = unit * (1 + Int((roll >> 28) % 3))
            stack.box(px, py, 0, 3 * unit, 3 * unit, h, 0x8B8470, material: .stone)
            stack.box(px + unit, py, 0, 2 * unit, 2 * unit, h + unit, 0x758052, material: .foliage)
        }
    }

    /// Silo staves and band fragments still follow the round plinth.
    static func siloRing(_ stack: inout CityVoxelStack, radius: Int, eave: Int, seed: UInt32,
                         stage: AbandonmentStage = .maintained) {
        let pitch = max(4, radius * 22 / 100)
        let rings = 32
        for index in 0..<rings {
            let angle = Double(index) * 2 * .pi / Double(rings)
            let x = Int((cos(angle) * Double(radius - pitch / 2)).rounded())
            let y = Int((sin(angle) * Double(radius - pitch / 2)).rounded())
            let hash = (Int(seed % 53) + index * 39) % 23
            let near = x > 0 && y > 0
            let loss = stage == .derelict ? 20 : stage == .overgrown ? 12 : 0
            let h = eave * max(5, 54 - (x + y) * 27 / max(1, radius) + hash - 11 - loss) / 100
            let color: UInt32 = index.isMultiple(of: 3) ? 0x755344 : burntTimber
            let dropped = near && index > 2 && index < 7
            stack.box(x - pitch / 2, y - pitch / 2, 4, pitch, pitch, dropped ? 6 : h, color, material: .wood, ao: 49)
            if stage >= .overgrown && dropped && index.isMultiple(of: 2) {
                sapling(&stack, x: x, y: y, z: 7, size: min(27, max(12, radius / 3)))
            }
            if !dropped && h > 22 {
                for z in stride(from: 19, to: h, by: max(18, eave / 5)) {
                    stack.box(x - pitch / 2 - 1, y - pitch / 2 - 1, z, pitch + 2, pitch + 2, 3,
                              ironFlange, material: .metal)
                }
            }
        }
        pile(&stack, x: 2, y: radius / 4, z: 4, width: radius, depth: radius / 2,
             rise: 12, seed: seed, hot: stage == .maintained)
        if stage != .maintained {
            tuft(&stack, x: radius / 3, y: radius / 2, z: 4, size: 8)
        }
    }

    /// Charcoal apertures have a few irregular surviving glass teeth; just two
    /// rough salvaged planks leave a visible black opening instead of a shutter.
    static func window(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, side: Bool,
                       x: Int, z: Int, width: Int, height: Int, sequence: Int, relief: Int = 10) {
        guard width >= 3, height >= 4 else { return }
        func face(_ u: Int, _ v: Int, _ w: Int, _ h: Int, offset: Int, depth: Int,
                  color: UInt32, material: CityVoxelMaterial, ao: UInt8 = 0) {
            let offset = offset * relief / 10
            let depth = min(relief - offset, max(1, depth * relief / 10))
            let p = span.facade(side, along: x + u, out: offset, width: w, depth: depth)
            stack.box(p.x, p.y, z + v, p.w, p.d, h, color, material: material, ao: ao)
        }
        face(-2, -2, width + 4, height + 5, offset: 0, depth: 3, color: 0x66574e, material: .wood)
        face(0, 0, width, height, offset: 3, depth: 2, color: cavity, material: .matte, ao: 70)
        let from = sequence.isMultiple(of: 2) ? 1 : width - 2
        for tooth in 0..<min(4, height / 3) {
            let piece = max(1, min(width / 3, 5) - tooth)
            let u = from == 1 ? from : from - piece + 1
            face(u, height - 2 - tooth * 2, piece, 2, offset: 5, depth: 1, color: 0x637d7c, material: .glass)
        }
        let plank = height >= 25 ? 5 : 3
        for step in 0..<4 {
            let along = (width + 3) * step / 4
            let end = (width + 3) * (step + 1) / 4
            let rise = (height - plank) * (sequence.isMultiple(of: 2) ? step + 1 : 4 - step) / 6
            face(along - 2, rise, end - along + 1, plank, offset: 6, depth: 3,
                 color: step.isMultiple(of: 2) ? splinter : 0x936e50, material: .wood)
        }
        if height >= 18 && !sequence.isMultiple(of: 3) {
            face(1, height * 3 / 4, width + 1, 4, offset: 8, depth: 2, color: 0x6c503c, material: .wood)
        }
    }

    static func wall(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, bottom: Int,
                     side: Bool, seed: UInt32, tier: RuinTier, relief: Int = 14) {
        let length = side ? span.d : span.w
        let height = span.z - bottom
        guard height >= 12, length >= 15 else { return }
        func face(_ along: Int, _ z: Int, _ w: Int, _ h: Int, offset: Int, depth: Int,
                  _ color: UInt32, _ material: CityVoxelMaterial) {
            let offset = offset * relief / 14
            let depth = min(relief - offset, max(1, depth * relief / 14))
            let p = span.facade(side, along: along, out: offset, width: w, depth: depth)
            stack.box(p.x, p.y, z, p.w, p.d, h, color, material: material)
        }
        let width = tier == .abandoned ? 3 : 1
        let steps = min(10, max(3, height / (tier == .quarantined ? 20 : 7)))
        let jump = min(7, max(2, length / (steps + 4)))
        let root = length * (side ? 58 : 73) / 100
        let originZ = span.z - min(9, height / 3)
        let extent = height * (tier == .abandoned ? 3 : 1) / 5
        let pigment: UInt32 = tier == .quarantined ? 0x6C625C : cavity
        var previous = root + jump
        for step in 0..<steps {
            let z = originZ - extent * step / steps
            let foot = originZ - extent * (step + 1) / steps
            let x = max(0, root - step * jump / 2 + (step.isMultiple(of: 3) ? jump : -jump / 2))
            face(min(x, previous), z - width + 1, abs(x - previous) + width, width, offset: 6, depth: 2, pigment, .stone)
            face(x, foot, width, z - foot + 1, offset: 6, depth: 2, pigment, .stone)
            if tier.dark && step % 3 == 1 {
                let tip = max(0, x - jump)
                face(tip, foot, x - tip + 2, width, offset: 6, depth: 2, 0x51474b, .stone)
            }
            previous = x
        }
        guard tier.dark else { return }
        let vine = min(length - 9, max(4, length * (side ? 24 : 13) / 100))
        let clusters = min(14, max(2, height / 7))
        for step in 0..<clusters {
            let sway = Int((seed >> (step % 5 * 5)) % 7) - 3
            let z = bottom + step * 5
            let x = max(0, min(length - 9, vine + sway + step / 3))
            face(x + 2, z, 3, 7, offset: 7, depth: 3, 0x3d523b, .foliage)
            if step % 3 != 1 {
                face(x, z + 2, 9 - step % 4, 5, offset: 8, depth: 5,
                     step.isMultiple(of: 3) ? leaf : 0x648052, .foliage)
            }
        }
    }

    /// A four-frame hanging cloth, with its peg fixed to the host wall.
    static func ribbon(phase: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-6, -3, -2, 12, 6, 3, splinter, material: .wood)
        for fold in 0..<6 {
            let sway = [0, 1, 0, -1][(phase + fold / 2) & 3] * fold / 2
            stack.box(-5 + sway, 2 + abs(sway), -5 * (fold + 1), 10 - fold,
                      3, 5, fold % 3 == 1 ? 0xB17B39 : amberCloth)
        }
        stack.box(0, 3, -33, 2, 2, 3, amberCloth)
        return stack
    }

    static func rubbleChip(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, seed: UInt32) {
        let w = 6 + Int(seed % 6)
        stack.box(x, y, z, w, 5, 3, 0x70635C, material: .stone, ao: 35)
        stack.box(x + 1, y + 1, z + 3, w - 3, 3, 2, 0xA29A85, material: .stone)
    }

}
