import SwiftUI
import simd
private typealias Civic = CityVoxelCivic
private typealias Ruins = CityVoxelRuins
private typealias Prop = CityVoxelProps
private typealias Units = CityScale
private typealias Mask = RoomEmissionMask
private typealias Stacks = CityVoxelStack
enum CityVoxelCivic {
    static let workshopRackSpot = CGPoint(x: 16.2, y: 14.3), inset = 3, lanternRadius: Float = 2.4 * Float(Units.groundTexelsPerWorldUnit), lanternPower: Float = 1.3
    typealias HallLook = Look
    typealias SiloLook = Look
    struct Look {
        enum Entrance { case shut, open }
        let state: CalmCityStyle.BuildingState, entrance: Entrance, ruin: RuinTier?, decay: AbandonmentStage, crashed: Bool
        init(state: CalmCityStyle.BuildingState, entrance: Entrance = .shut, ruin: RuinTier? = nil, decay: AbandonmentStage = .maintained, crashed: Bool = false) {
            (self.state, self.ruin, self.decay, self.crashed) = (state, ruin, decay, crashed)
            self.entrance = crashed || ruin != nil || state == .drained || decay != .maintained ? .shut : entrance }
        init(plot: CityPlot, ruin: RuinTier?, decay: AbandonmentStage, crashed: Bool) {
            let state = CalmCityStyle.buildingState(for: plot)
            self.init(state: state, entrance: state == .allocated || state == .free ? .open : .shut, ruin: ruin, decay: decay, crashed: crashed) }
        func silhouetteKey(_ type: CivicArchetype, silo: Bool = false) -> String {
            let form = silo ? "silo.\(type.rawValue)" : "hall.\(type.rawValue).\(entrance == .open)"
            return crashed ? "civic.\(form).crashed.d\(decay.rawValue)" : "civic.\(form).r\(ruin?.rawValue ?? -1).d\(decay.rawValue)" }
        func key(_ type: CivicArchetype, silo: Bool = false) -> String { "\(silhouetteKey(type, silo: silo)).fog\(state == .unknown)" } }
    static func hallFootprint(_ type: CivicArchetype) -> CGRect { layout(type).footprint }
    static func hallPivot(_ type: CivicArchetype) -> CGPoint { layout(type).pivot }
    static func siloPivot(_ type: CivicArchetype) -> CGPoint { type.silo.footprint.cityCenter }
    static func siloRadius(_ type: CivicArchetype) -> Int { Units.texels(type.silo.w / 2) }
    struct Door: Sendable {
        enum Style: Sendable { case panel, roller, arch }
        let mass: Int, centerX: CGFloat, width, height: Int, style: Style }
    static func doors(_ type: CivicArchetype) -> [Door] { layout(type).doorways.map(\.door) }
    private static func doorSpecs(_ type: CivicArchetype) -> [Door] {
        let specs: [(CGFloat, Int, Int)] = switch type {
        case .assembly: [(14, 40, 52), (6, 26, 40)]
        case .workshop: [(6.25, 72, 56), (15.75, 72, 56)]
        case .courtyard: [(11, 30, 46), (4.3, 28, 44), (17.7, 28, 44)]
        }
        let style: Door.Style = type == .assembly ? .panel : type == .workshop ? .roller : .arch
        return specs.enumerated().map { Door(mass: $0, centerX: $1.0, width: $1.1, height: $1.2, style: style) } }
    static let siloDoor = (width: 18, height: 34)
    static func siloLanternMounts(_ type: CivicArchetype) -> [(x: Int, y: Int, z: Int)] { layout(type).mounts }
    fileprivate static func lamp(_ m: (x: Int, y: Int, z: Int), at base: SIMD3<Float>, power: Float) -> CityPixelLight {
        let center = base + SIMD3(Float(m.x) + 0.5, Float(m.y) + 2.5, Float(m.z) + 4)
        return .init(position: center, color: Prop.lanternLightColor, radius: lanternRadius, intensity: power) }
    static func siloLanternLights(_ type: CivicArchetype, from pivot: CGPoint, power: Float = lanternPower) -> [CityPixelLight] {
        guard power > 0 else { return [] }
        let silo = siloPivot(type), density = Units.groundTexelsPerWorldUnit, shift = SIMD3(Float((silo.x - pivot.x) * density), Float((silo.y - pivot.y) * density), 0)
        return siloLanternMounts(type).map { lamp($0, at: shift, power: power) } }
    static func massFootprints(_ type: CivicArchetype) -> [CGRect] { layout(type).footprints }
    static func inventory(_ type: CivicArchetype) -> MasonryInventory { layout(type).inventory }
    private struct Layout: Sendable {
        let footprint: CGRect, pivot: CGPoint, parts: [Part], doorways: [Mason.Doorway], inventory: MasonryInventory, footprints: [CGRect], mounts: [(x: Int, y: Int, z: Int)]
        init(_ type: CivicArchetype) {
            let halls = type.halls, rects = halls.map(\.footprint), rect = rects.reduce(CGRect.null) { $0.union($1) }, pivot = rect.cityCenter
            let r = Civic.siloRadius(type), x = Civic.siloDoor.width / 2 + 8, z = Civic.siloDoor.height - 1, y = min(r - 6, Civic.chord(r - Civic.inset, x) - 1)
            (footprints, mounts) = (rects + [type.silo.footprint], [(-x, y, z), (x, y, z)])
            let parts = halls.map { Part($0, pivot: pivot) }
            let doors = Civic.doorSpecs(type).map { door in
                (door: door, along: Units.texels(door.centerX - pivot.x) - parts[door.mass].s.x) }
            (footprint, self.pivot, self.parts, doorways, inventory) = (rect, pivot, parts, doors, Civic.windows(type, parts: parts, doors: doors)) } }
    private static let assembly = Layout(.assembly), workshop = Layout(.workshop), courtyard = Layout(.courtyard)
    private static func layout(_ t: CivicArchetype) -> Layout { t == .assembly ? assembly : t == .workshop ? workshop : courtyard }
    private static func windows(_ type: CivicArchetype, parts: [Part], doors: [Mason.Doorway]) -> MasonryInventory {
        var inventory = MasonryInventory()
        /// Consecutive entries on a face count down to the corner socket, even across the main door.
        func bays(_ i: Int, _ side: Bool, _ sill: Int, _ w: Int, _ h: Int, _ count: Int, _ center: (Int) -> Int?) {
            for k in 0..<count {
                guard let x = center(k) else { continue }
                let p = parts[i].s.point(side, x, sill + h / 2, out: 1 - inset)
                inventory.add(mass: i, floor: 0, side: side, distanceFromCorner: count - 1 - k, position: p, width: w, height: h) } }
        let a = parts[0].s, b = parts[1].s
        switch type {
        case .assembly:
            let start = b.maxX - a.x, pitch = (a.w - start) / 5, cross = (a.d - 2 * inset) / 4
            bays(0, false, 16, 28, 46, 5) { i in
                let x = start + pitch * i + pitch / 2
                return abs(x - doors[0].along) >= pitch / 2 ? x : nil }
            bays(0, true, 16, 28, 46, 4) { inset + cross * $0 + cross / 2 }
            bays(1, false, 16, 22, 30, 2) { doors[1].along + ($0 == 0 ? -68 : 68) }
            bays(1, true, 16, 22, 30, 1) { _ in b.d / 2 }
        case .workshop:
            let link = parts[2].s
            for i in 0..<2 {
                bays(i, true, 18, 26, 40, 4) { k in
                    let s = parts[i].s, x = s.d * (2 * k + 1) / 8
                    return i == 0 && x + 13 > link.y - s.y - inset && x - 13 < link.maxY - s.y + inset ? nil : x } }
            bays(2, false, 16, 20, 26, 1) { _ in link.w / 2 }
        case .courtyard: bays(2, true, 18, 22, 32, 5) { parts[2].s.d * (2 * $0 + 1) / 10 } }
        return inventory }
    static func plan(for plot: CityPlot, ruin: RuinTier?) -> BuildingPlan {
        let type = plot.civicArchetype, model = layout(type), rect = model.footprint, state = CalmCityStyle.buildingState(for: plot)
        let datum = CityWorldAnchor(x: plot.x + model.pivot.x, y: plot.y + model.pivot.y, z: CivicArchetype.slabHeight)
        let entrances: [EntranceSocket] = model.doorways.map { d, x in .init(anchor: datum.offset(texels: model.parts[d.mass].s.point(false, x, 5, out: 1 - inset)), width: d.width, height: d.height) }
        return .init(id: .init(plotID: plot.id, slot: 0), inventory: model.inventory, origin: datum, operational: ruin == nil && state == .allocated,
                     entrances: entrances, roofSockets: model.parts.map { .init(anchor: datum.offset(texels: $0.roofCenter)) },
                     physicalBounds: .init(x: plot.x + rect.minX, y: plot.y + rect.minY, w: rect.width, d: rect.height, z0: datum.z, z1: datum.z + type.maxHeight)) }
    static func hall(_ type: CivicArchetype, look: HallLook, courtyardWing wing: Int? = nil, clearCourt: CGRect? = nil) -> CityVoxelStack {
        let model = layout(type), parts = model.parts, decay = look.decay, gone = look.crashed || decay.removesBuildings || look.ruin == .collapsed
        var mason = Mason(look: look, seed: seed(type))
        for i in parts.indices where wing == nil || wing == i {
            let part = parts[i], s = part.s
            if !gone { mason.hallPart(type, at: i, parts: parts, doors: model.doorways, pivot: model.pivot) }
            else if decay == .reclaimed { Ruins.footings(&mason.stack, x: s.x, y: s.y, w: s.w, d: s.d, z: 0, unit: 3, seed: UInt32(mason.seed + i * 829)) }
            else { collapse(part, type: type, index: i).dress(&mason.stack, details: look.crashed || decay == .derelict || i == ruinHallIndex(type), stage: decay, cold: look.crashed) } }
        if gone {
            if let court = clearCourt {
                let x = Int(floor((court.minX - model.pivot.x) * Units.groundTexelsPerWorldUnit)), y = Int(floor((court.minY - model.pivot.y) * Units.groundTexelsPerWorldUnit))
                let right = Int(ceil((court.maxX - model.pivot.x) * Units.groundTexelsPerWorldUnit)), front = Int(ceil((court.maxY - model.pivot.y) * Units.groundTexelsPerWorldUnit))
                mason.stack.carve(x: x, y: y, z: 0, w: right - x, d: front - y, h: Units.texels(type.maxHeight)) }
            return mason.stack
        }
        if let chimney = type.chimney { mason.chimney(.init(chimney, pivot: model.pivot), from: parts[type == .assembly ? 0 : 1].eave) }
        for o in model.inventory.openings where wing == nil || wing == o.mass { mason.window(parts[o.mass].s, o, arched: type == .assembly && o.mass == 0, shutters: type == .courtyard) }
        for i in parts.indices where (wing == nil || wing == i) && decay != .maintained {
            let top = type == .courtyard && i == 0 ? Units.texels(type.maxHeight) : parts[i].top
            Ruins.weather(&mason.stack, span: parts[i].s, roofTop: top, bottom: 0, stage: decay, seed: UInt32(mason.seed + i * 829)) }
        return mason.stack }
    private static func ruinHallIndex(_ t: CivicArchetype) -> Int { t == .assembly ? 0 : t == .workshop ? 1 : 2 }
    private static func collapse(_ part: Part, type: CivicArchetype, index: Int) -> Ruins.Collapse {
        let d = layout(type).doorways.first { $0.door.mass == index }
        return .init(span: part.s, bottom: 0, seed: UInt32(seed(type) + index * 829), entrance: d.map { part.s.x + $0.along }, entranceWidth: d?.door.width) }
    static func silo(_ type: CivicArchetype, look: SiloLook) -> CityVoxelStack {
        var mason = Mason(look: look, seed: seed(type) + 1)
        mason.silo(type.silo, radius: siloRadius(type), lanterns: siloLanternMounts(type))
        return mason.stack }
    static let trunkClearance: CGFloat = 0.5, propClearance: CGFloat = 0.25
    @MainActor
    static func placementViolations(for plot: CityPlot) -> [String] {
        let type = plot.civicArchetype, masses = massFootprints(type)
        var obstacles = plot.trees.map { tree in
            let t = Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size), r = CityVoxelTree.model(for: t, lollipop: tree.y >= plot.y + 12).trunkRadius(t) + trunkClearance
            return ("tree@\(t.x),\(t.y)", CGPoint(x: t.x, y: t.y).citySquare(r)) }
        if type == .workshop { obstacles.append(("rack", workshopRackSpot.citySquare(Units.Prop.serverRack.length / 2 + propClearance))) }
        if type == .courtyard { obstacles.append(("fountain", CityRenderer.civicFountainCenter.citySquare(Units.Prop.fountain.length / 2 + propClearance))) }
        return obstacles.flatMap { name, rect in
            masses.enumerated().compactMap { $1.intersects(rect) ? "\(plot.id) \(type.rawValue) mass \($0) overlaps \(name)" : nil } }
    }
    @MainActor
    static func auditPlacement(scape: CityScape) -> Int {
        let civic = scape.sortedPlots.filter(\.isCivic), violations = civic.flatMap(placementViolations(for:))
        for violation in violations { print("placement-audit VIOLATION: civic \(violation)") }
        print("placement-audit: \(civic.count) civic plots, violations=\(violations.count)")
        return violations.count }
    fileprivate static func seed(_ t: CivicArchetype) -> Int { t == .assembly ? 11 : t == .workshop ? 23 : 37 }
    fileprivate static func chord(_ radius: Int, _ x: Int) -> Int { Int(Float(max(0, radius * radius - x * x)).squareRoot().rounded()) }
    fileprivate static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
            return UInt32((x + (y - x) * t).rounded()) << shift }
        return channel(16) | channel(8) | channel(0) }
    fileprivate static func hex(_ color: RGB) -> UInt32 { UInt32(color.r.rounded()) << 16 | UInt32(color.g.rounded()) << 8 | UInt32(color.b.rounded()) }
}
private enum Palette {
    static let ink: UInt32 = 0x2B2E3F, paper: UInt32 = 0xF4ECDB, trim: UInt32 = 0xE9DEC8, trimLight: UInt32 = 0xF4EBD8, cornice: UInt32 = 0xD3C5AB, plinth: UInt32 = 0x7A726B
    static let plinthCap: UInt32 = 0x988E84, slate: UInt32 = 0x46546C, slateLight: UInt32 = 0x53637B, zinc: UInt32 = 0x98A2A6, zincDark: UInt32 = 0x6E787E, coolGlass: UInt32 = 0x557587
    static let skyGlass: UInt32 = 0x6F8C99, glint: UInt32 = 0x93AEB5, leaf: UInt32 = 0x7B4E35, leafDark: UInt32 = 0x64402C, slat: UInt32 = 0x868D93, slatDark: UInt32 = 0x737A80
    static let shutterGreen: UInt32 = 0x557A68, board: UInt32 = 0xA27A52, interior: UInt32 = 0x302E3A
    static let soot: UInt32 = 0x1F2028, hoop: UInt32 = 0x5C5F69, fog: UInt32 = 0x8D9BA6
}
private typealias Span = CityVoxelBuildings.RoofSpan
private extension Span {
    var maxX: Int { x + w }
    var maxY: Int { y + d }
    func insetFace(side: Bool, by inset: Int) -> Self { Self(x: x, y: y, w: w - (side ? inset : 0), d: d - (side ? 0 : inset), z: z) }
}
private struct Part: Sendable {
    let s: Span, top: Int, facade: UInt32
    var eave: Int { s.z }
    var roofCenter: SIMD3<Int> { SIMD3(s.x + s.w / 2, s.y + s.d / 2, top) }
    init(_ mass: CivicMass, pivot: CGPoint) {
        let x0 = Units.texels(mass.x - pivot.x), y0 = Units.texels(mass.y - pivot.y)
        s = .init(x: x0, y: y0, w: Units.texels(mass.x + mass.w - pivot.x) - x0, d: Units.texels(mass.y + mass.d - pivot.y) - y0, z: Units.texels(mass.h))
        (top, facade) = (Units.texels(mass.roofH), Civic.hex(mass.facade)) } }
private struct Mason: CityVoxelMason {
    typealias Doorway = (door: Civic.Door, along: Int)
    var stack = Stacks()
    let look: Civic.Look, seed: Int, inset = Civic.inset
    private var shut: Bool { look.ruin?.dark == true }
    var lit: Bool { !shut && look.decay == .maintained }
    func tone(_ color: UInt32, _ material: CityVoxelMaterial) -> UInt32 {
        if shut { return Civic.mix(color, Ruins.cavity, material == .glass ? 0.65 : 0.32) }
        if look.ruin == .quarantined { return Civic.mix(color, Palette.fog, 0.17) }
        return look.state == .unknown ? Civic.mix(color, Palette.fog, 0.5) : color }
    private mutating func courses(_ s: Span, _ bands: (Int, Int, Int, UInt32)..., baseAO: UInt8 = 0) {
        for (pad, z, h, pigment) in bands { box(s.x + pad, s.y + pad, z, s.w - 2 * pad, s.d - 2 * pad, h, pigment, ao: z == 0 ? baseAO : 0) } }
    mutating func shell(_ part: Part, quoins: Bool) {
        let s = part.s, eave = part.eave
        courses(s, (0, 0, 5, Palette.plinth), (1, 5, 1, Palette.plinthCap), (inset, 6, eave - 6, part.facade), baseAO: 70)
        for side in [false, true] { masonry(part, side: side) }
        if quoins { self.quoins(s, eave: eave, color: Civic.mix(part.facade, Palette.paper, 0.55)) }
        courses(s, (1, eave - 6, 3, Civic.mix(part.facade, Palette.paper, 0.3)), (0, eave - 3, 3, Palette.cornice))
        if let ruin = look.ruin {
            for side in [false, true] { Ruins.wall(&stack, span: s.insetFace(side: side, by: inset), bottom: 6, side: side, seed: UInt32(truncatingIfNeeded: seed + s.x), tier: ruin, relief: inset) }
        } }
    private mutating func masonry(_ part: Part, side: Bool) {
        let s = part.s, length = (side ? s.d : s.w) - 2 * inset, brick = part.facade == Civic.hex(DistrictStyle.Civic.clayBrick)
        let course = Civic.mix(part.facade, brick ? Palette.paper : Palette.ink, brick ? 0.22 : 0.1)
        for z in stride(from: 12, to: part.eave - 8, by: brick ? 6 : 9) { face(s, side, inset, z, length, 1, course) }
        let flecks = length * part.eave / 700, stream = seed &+ s.x &* 7 &+ s.y &* 13 &+ (side ? 1 : 0)
        for index in 0..<flecks {
            let roll = { (k: Int) in CityRandom.hashFraction(stream, index * 4 + k) }
            let width = 4 + Int(roll(0) * 7), along = inset + Int(roll(1) * Double(max(1, length - width)))
            let z = 8 + Int(roll(2) * Double(max(1, part.eave - 18))), shade = Civic.mix(part.facade, roll(3) < 0.5 ? Palette.ink : Palette.paper, 0.1)
            face(s, side, along, z, width, 2, shade) } }
    private mutating func quoins(_ s: Span, eave: Int, color: UInt32) {
        for (i, z) in stride(from: 6, through: eave - 12, by: 7).enumerated() {
            let a = i % 2 == 0 ? 10 : 6, b = 16 - a
            for (side, x, w) in [(false, s.w - inset - a, a), (true, s.d - inset - b, b), (true, inset, a), (false, inset, b)] { face(s, side, x, z, w, 6, color) } }
    }
    mutating func window(_ s: Span, _ o: MasonryInventory.Opening, arched: Bool, shutters: Bool) {
        let side = o.side, center = s.along(o.position, side: side), z = o.sill, width = o.width, height = o.height, group = o.group, a = center - width / 2
        if shutters && !shut && look.decay < .overgrown { for x in [center - 20, center + 13] { face(s, true, x, 17, 7, 34, depth: 2, Palette.shutterGreen, .wood) } }
        if shut || look.decay == .overgrown && (center + z) % 5 != 0 {
            return Ruins.window(&stack, span: s.insetFace(side: side, by: inset), side: side, x: a, z: z, width: width, height: height, sequence: center + z, relief: inset) }
        aperture(s, side, a, z, width, height, .window, arched: arched, group: group)
        face(s, side, a + 1, z + 1, width - 2, max(2, height / 4), out: 1, Palette.coolGlass, .glass, emission: 225, group: group)
        face(s, side, a + 2, z + height / 2, 2, height / 3, out: 1, Palette.glint, .glass)
        if width >= 16 { face(s, side, center - 1, z, 2, height + (arched ? 5 : 0), depth: 2, Palette.trim, .wood) }
        face(s, side, a, z + height * 2 / 3, width, 2, depth: 2, Palette.trim, .wood)
        let head = arched ? (center - 2, z + height + 5, 4, 4) : (a - 2, z + height + 1, width + 4, 3)
        face(s, side, head.0, head.1, head.2, head.3, depth: 2, Palette.trimLight)
        face(s, side, a - 2, z - 3, width + 4, 2, depth: 3, Palette.trimLight) }
    private enum Aperture { case window, arcade, transom }
    private mutating func aperture(_ s: Span, _ side: Bool, _ a: Int, _ z: Int, _ w: Int, _ h: Int, _ kind: Aperture, arched: Bool, group: UInt16 = 0) {
        let glass = kind != .arcade, transom = kind == .transom, skirt = glass ? 1 : 0, fill = transom ? Palette.skyGlass : glass ? Palette.coolGlass : Palette.interior
        let edge = transom ? 3 : 2, cap = transom ? 7 : 5, glow: UInt8 = transom ? 210 : glass ? 170 : 0, profile = [(0, z, h), (edge, z + h, 3), (cap, z + h + 3, 2)].prefix(arched ? 3 : 1)
        for (cut, y, rise) in profile { face(s, side, a + cut - 1, y - skirt, w - 2 * cut + 2, rise + 1 + skirt, Palette.ink, ao: 80) }
        for (cut, y, rise) in profile { face(s, side, a + cut, y, w - 2 * cut, rise, fill, glass ? .glass : .matte, emission: glow, group: group, ao: glass ? 0 : 90) } }
    private mutating func panel(_ center: Int, y: Int, z: Int, width: Int, height: Int) {
        let x = center - width / 2
        box(x, y, z, width, 1, height, Palette.leaf, .wood)
        for k in stride(from: 4, to: width - 2, by: 5) { box(x + k, y, z, 1, 1, height, Palette.leafDark, .wood) }
        box(center, y, z, 1, 1, height, Palette.ink, .wood)
        for u in [center - 3, center + 2] { box(u, y + 1, z + height * 45 / 100, 2, 1, 4, Prop.brass, .metal) } }
    mutating func door(_ s: Span, _ doorway: Doorway) {
        let door = doorway.door, center = doorway.along, w = door.width, h = door.height, a = center - w / 2, z = 5
        face(s, false, a - 1, z, w + 2, h + 2, Palette.ink, ao: 80)
        aperture(s, false, a, z + h + 1, w, 6, .transom, arched: door.style == .arch, group: Mask.transom)
        let open = look.entrance == .open && !shut
        if open { face(s, false, a, z, w, h, Palette.interior, .matte, ao: 90) }
        if door.style == .roller {
            let lift = open ? h * 2 / 3 : 0
            for k in stride(from: lift, to: h, by: 4) { face(s, false, a, z + k, w, min(4, h - k), (k - lift) % 8 == 0 ? Palette.slat : Palette.slatDark, .metal) }
            if !open { face(s, false, center - 4, z + 6, 8, 2, out: 1, Palette.ink, .metal) }
        } else if open { for x in [a, a + w - 3] { face(s, false, x, z, 3, h, out: 1, Palette.leaf, .wood) } }
        else { panel(s.x + center, y: s.maxY - inset, z: z, width: w, height: h) }
        if shut { for row in 1...2 { face(s, false, a - 2, z + h * row / 3, w + 4, 4, out: 1, Palette.board, .wood) } }
        face(s, false, a, z + h, w, 1, depth: 2, Palette.trim)
        let arch = door.style == .arch, jamb = h + (arch ? 8 : 11), cap = z + h + 7
        for x in [a - 4, a + w + 1] { face(s, false, x, z, 3, jamb, depth: 2, Palette.trim) }
        if arch { for x in [a - 1, a + w - 3] { face(s, false, x, cap, 4, 3, depth: 2, Palette.trim) } }
        else { face(s, false, a - 4, cap, w + 8, 4, depth: 2, Palette.trim) }
        face(s, false, center - 3, cap + (arch ? 5 : 0), 6, arch ? 4 : 6, depth: 3, Palette.trimLight)
        face(s, false, a - 2, 4, w + 4, 2, depth: 3, Palette.plinthCap) }
    mutating func oculus(_ s: Span, center: Int, z: Int, radius: Int) {
        let layers: [(Int, UInt32, CityVoxelMaterial)] = [(radius, Palette.trim, .stone), (radius - 3, Palette.ink, .stone), (radius - 4, Palette.coolGlass, .glass)]
        for (r, color, material) in layers { Stacks.roundRows(r, step: 2) { dz, c in face(s, false, center - c, z + dz, 2 * c, 2, depth: 2, color, material) } }
        let inner = radius - 4
        face(s, false, center - 1, z - inner, 2, 2 * inner, depth: 3, Palette.trim, .wood)
        face(s, false, center - inner, z - 1, 2 * inner, 2, depth: 3, Palette.trim, .wood) }
    // Both pitched silhouettes advance in six-texel courses. A sawtooth leaves the last four texels for its glazed riser.
    private mutating func pitched(_ part: Part, teeth: Int? = nil) {
        let s = part.s, eave = part.eave, rise = part.top - eave, gable = teeth == nil, count = teeth ?? 1
        let length = gable ? s.d : s.w, along = gable ? s.w : s.d, segment = (s.d - 36) / 3, width = (s.w - 2 * inset) / 4
        for tooth in 0..<count {
            let start = along * tooth / count, end = along * (tooth + 1) / count - (gable ? 0 : 4), run = end - start, tilt = Float(gable ? 2 * rise : rise) / Float(run)
            for u in stride(from: 0, to: run, by: 6) {
                let band = min(6, run - u), mid = 2 * u + band, offset = start + u, gauge = max(1, rise * (gable ? 12 : band) / run)
                let h = gable ? max(0, rise - abs(mid - run) * rise / run) : rise * mid / (2 * run), z = eave + h - 2
                let lo = gable ? max(offset, inset) : offset, hi = gable ? min(offset + band, s.w - inset) : offset + band
                let normal = gable ? SIMD3<Float>(mid < run ? -tilt : tilt, 0, 1) : SIMD3<Float>(0, -tilt, 1)
                strip(s, !gable, inset, lo, eave - 2, length - 2 * inset, hi - lo, h + 2, part.facade, .stone)
                strip(s, !gable, 0, offset, z, length, band, gauge + 2, u % 12 == 0 ? Palette.slate : Palette.slateLight, .slate, normal: normal)
                strip(s, !gable, length - 2, offset, z - 1, 2, band, gauge + 4, Palette.zinc, .metal, normal: gable ? normal : nil)
                if gable && abs(mid - run) < 28 { for bay in 0..<3 { strip(s, false, 10 + bay * (segment + 8), u, z + 1, segment, band, gauge + 2, Palette.skyGlass, .glass, normal: normal) } }
            }
            if gable { return box(s.x + run / 2 - 4, s.y, part.top - 1, 8, s.d, 3, Palette.zincDark, .metal) }
            let y = s.y + end
            box(s.x + inset, y, eave - 2, s.w - 2 * inset, 4, rise, Palette.zincDark, .metal)
            for pane in 0..<4 {
                let x = s.x + inset + pane * width
                box(x + 3, y + 1, eave + 1, width - 6, 3, rise - 5, Palette.coolGlass, .glass)
                box(x + 8, y + 3, eave + rise / 2, 3, 1, rise / 3, Palette.glint, .glass)
                for seam in stride(from: x + 17, to: x + width - 8, by: 14) { box(seam, y + 2, eave + 1, 2, 2, rise - 5, Palette.zinc, .metal) } }
            box(s.x, y - 1, part.top - 3, s.w, 5, 3, Palette.zinc, .metal)
            box(s.x, y + 1, eave - 3, s.w, 3, 3, Palette.zincDark, .metal)
        }
    }
    mutating func flatLid(_ part: Part, openEnds: Bool = false) {
        let s = part.s, z = part.eave - 3, h = part.top - z, cut = openEnds ? 0 : inset, across = s.w >= s.d
        box(s.x + cut, s.y + cut, z, s.w - 2 * cut, s.d - 2 * cut, h - 2, Palette.slate, .slate)
        if !openEnds {
            for u in stride(from: 16, to: (across ? s.w : s.d) - 8, by: 16) { strip(s, across, u, inset, part.top - 2, 1, (across ? s.d : s.w) - 2 * inset, 1, Palette.slateLight, .slate) }
            for x in [s.x, s.maxX - inset] { box(x, s.y, z, inset, s.d, h, Palette.cornice) } }
        for y in [s.y, s.maxY - inset] { box(s.x, y, z, s.w, inset, h, Palette.cornice) } }
    mutating func chimney(_ part: Part, from: Int) {
        let c = part.s, top = part.top, brick = Civic.mix(part.facade, Palette.ink, 0.2)
        courses(c, (1, from, top - 5 - from, brick))
        let joint = Civic.mix(brick, Palette.paper, 0.2)
        for z in stride(from: from + 4, to: top - 14, by: 6) { mortar(c.x + 1, c.y + 1, z, c.w - 2, c.d - 2, joint) }
        courses(c, (0, top - 12, 2, Civic.mix(part.facade, Palette.paper, 0.15)), (0, top - 5, 5, Civic.mix(Palette.ink, Palette.paper, 0.3)))
        box(c.x + 6, c.y + 6, top - 1, c.w - 12, c.d - 12, 1, Palette.soot, .matte)
        if look.decay != .maintained { Ruins.crackChimney(&stack, x: c.x, y: c.y, w: c.w, d: c.d, top: top) } }
    mutating func hallPart(_ type: CivicArchetype, at index: Int, parts: [Part], doors: [Doorway], pivot: CGPoint) {
        let part = parts[index], s = part.s, eave = part.eave, top = part.top
        if type == .workshop && index == 2 {
            box(s.x, s.maxY - inset, 0, s.w, inset, 5, Palette.plinth, ao: 70)
            box(s.x - inset, s.y + inset, 5, s.w + 2 * inset, s.d - 2 * inset, eave - 5, part.facade)
            masonry(part, side: false)
            return flatLid(part, openEnds: true) }
        let sawmill = type == .assembly && index == 0
        shell(part, quoins: sawmill || (type == .workshop && index == 1))
        door(s, doors[index])
        if sawmill {
            let pier = Civic.mix(part.facade, Palette.ink, 0.12), start = parts[1].s.maxX - s.x
            for side in [false, true] {
                let bays = side ? 4 : 5, a = side ? inset : start, end = side ? s.d - inset : s.w, pitch = (end - a) / bays
                for bay in 1..<bays { face(s, side, a + pitch * bay - 4, 6, 8, eave - 12, depth: 2, pier) } }
            let main = doors[index], z = 19 + main.door.height
            face(s, false, main.along - 18, z, 36, 7, depth: 2, Palette.trimLight)
            face(s, false, main.along - 12, z + 3, 24, 1, out: 2, Palette.ink)
            pitched(part, teeth: type.paneCount)
        } else if type == .workshop {
            pitched(part)
            oculus(s, center: s.w / 2, z: Units.texels(2.7), radius: 16)
        } else if type == .assembly {
            flatLid(part)
            for vent in CityRenderer.annexVents {
                let x = Units.texels(vent.x - pivot.x), y = Units.texels(vent.y - pivot.y), z = top - 2, cap = Units.texels(2.5)
                box(x - 12, y - 12, z, 25, 25, cap - z, Palette.zinc, .metal)
                for v in stride(from: z + 4, to: cap - 3, by: 4) { for (u, w, a, b) in [(13, -10, 1, 21), (-10, 13, 21, 1)] { box(x + u, y + w, v, a, b, 1, Palette.zincDark, .metal) } }
                box(x - 9, y - 9, cap - 1, 18, 18, 1, Palette.ink, .metal) }
        } else {
            flatLid(part)
            let side = index != 0, x = s.x + s.w / 2 - 10
            for y in [s.maxY - 92, s.maxY - 44] where side {
                box(x, y, top - 2, 20, 16, 3, Palette.zincDark, .metal)
                box(x + 2, y + 2, top - 1, 16, 12, 3, Palette.skyGlass, .glass, normal: SIMD3(0, 0.35, 1)) }
            guard index != 2 else { return }
            let count = side ? 4 : 7, low = side ? parts[0].s.maxY - s.y : parts[1].s.maxX - s.x, high = side ? s.d - inset : parts[2].s.x - s.x, pitch = (high - low) / count
            for bay in 0..<count {
                let center = low + pitch * bay + pitch / 2
                if side || abs(center - doors[0].along) >= pitch / 2 { archway(s, side, center: center, width: 28, height: 40) } }
            if !side { clerestory(part, pivot: pivot, top: Units.texels(type.maxHeight)) } }
    }
    private mutating func clerestory(_ part: Part, pivot: CGPoint, top: Int) {
        let x = Units.texels(7 - pivot.x), y = Units.texels(3.4 - pivot.y), right = Units.texels(15 - pivot.x), front = Units.texels(5.2 - pivot.y), base = part.top - 2, width = (right - x - 4) / 3
        box(x + 2, y + 2, base, right - x - 4, front - y - 4, top - 4 - base, part.facade)
        for bay in 0..<3 {
            let u = x + 2 + bay * width
            box(u + 2, front - 2, base + 3, width - 4, 1, top - 9 - base, Palette.ink, ao: 80)
            box(u + 3, front - 2, base + 4, width - 6, 1, top - 11 - base, Palette.coolGlass, .glass)
            box(u + width / 2 - 1, front - 2, base + 4, 2, 2, top - 11 - base, Palette.trim, .wood) }
        box(x, y, top - 4, right - x, front - y, 4, Palette.slate, .slate)
        box(x, front - 1, top - 5, right - x, 1, 2, Palette.zinc, .metal) }
    private mutating func archway(_ s: Span, _ side: Bool, center: Int, width: Int, height: Int) {
        let a = center - width / 2, z = 6
        aperture(s, side, a, z, width, height, .arcade, arched: true)
        for column in [a - 6, a + width + 1] {
            face(s, side, column, z, 5, height, depth: 2, Palette.trimLight)
            face(s, side, column - 1, z + height - 2, 7, 3, depth: 3, Palette.trim) }
        face(s, side, center - 2, z + height + 5, 4, 4, depth: 2, Palette.trim) }
    private static let doorLamp: [Stacks.Block] = [.init(-1, -3, 6, 2, 3, 2, Prop.iron, .metal), .init(-2, 0, -1, 5, 5, 1, Prop.iron, .metal),
        .init(-2, 0, 0, 5, 5, 7, Palette.coolGlass, .glass, glow: 124, group: Mask.lantern), .init(-1, 1, 1, 3, 4, 5, Palette.glint, .glass, glow: 248, group: Mask.lantern),
        .init(-3, -1, 7, 7, 7, 2, Prop.brass, .metal), .init(-1, 1, 9, 2, 2, 1, Prop.brass, .metal)]
    mutating func silo(_ mass: CivicMass, radius: Int, lanterns: [(x: Int, y: Int, z: Int)]) {
        let body = radius - inset, eave = Units.texels(mass.h), top = Units.texels(mass.roofH)
        if look.decay == .reclaimed { return Ruins.siloFootings(&stack, radius: radius, x: 0, y: 0, unit: 3, seed: UInt32(seed)) }
        if look.crashed || look.ruin == .collapsed || look.decay == .derelict {
            cylinder(radius, z: 0, h: 4, lift: 0.5, ao: 64) { _ in Ruins.char }
            return Ruins.siloRing(&stack, radius: body, eave: eave, seed: UInt32(seed), stage: look.decay, cold: look.crashed) }
        let facade = Civic.hex(mass.facade), stave = Civic.mix(facade, Palette.ink, 0.07)
        cylinder(radius, z: 0, h: 5, lift: 0.6, ao: 70) { _ in Palette.plinth }
        cylinder(body, z: 5, h: eave - 9) { y in (y / 2).isMultiple(of: 2) ? facade : stave }
        for z in stride(from: 22, to: eave - 12, by: 24) { cylinder(body + 1, z: z, h: 2, material: .metal) { _ in Palette.hoop } }
        cylinder(radius - 1, z: eave - 4, h: 4, lift: 0.5) { _ in Palette.cornice }
        let domeTop = top - 4, dome = domeTop - eave, crown = radius - 2
        for level in stride(from: 0, to: dome, by: 3) {
            let h = min(3, dome - level), f = Float(level + h) / Float(dome + 2), shade = level.isMultiple(of: 6) ? Palette.slate : Palette.slateLight
            let r = max(5, Int((Float(crown) * (1 - f * f).squareRoot()).rounded()))
            cylinder(r, z: eave + level, h: h, material: .slate, lift: 0.4 + 2 * f) { _ in shade } }
        cylinder(4, z: domeTop, h: 4, material: .metal, lift: 1) { _ in Prop.brass }
        let ly = -body * 2 / 5, lx = Civic.chord(body, abs(ly) + 5)
        for rail in [ly - 5, ly + 4] { box(lx, rail, 8, 2, 1, eave - 12, Prop.iron, .metal) }
        for z in stride(from: 12, to: eave - 6, by: 6) { box(lx + 1, ly - 4, z, 1, 8, 1, Prop.ironEdge, .metal) }
        let slitGlass = shut ? Ruins.cavity : Palette.coolGlass
        for (u, v, height, side) in [(93, 37, 55, true), (47, 88, 72, false)] {
            let x = body * u / 100 - (side ? 0 : 1), y = body * v / 100 - (side ? 1 : 0), z = eave * height / 100
            box(x - 1, y - 1, z - 1, side ? 3 : 5, side ? 5 : 3, 13, Palette.trim)
            box(x, y, z, 3, 3, 11, slitGlass, .glass) }
        let dw = Civic.siloDoor.width, dh = Civic.siloDoor.height, portal = Civic.chord(body, dw / 2 + 4) - 2
        box(-dw / 2 - 4, portal, 5, dw + 8, body + 2 - portal, dh + 10, Palette.trim)
        panel(0, y: body + 1, z: 5, width: dw, height: dh)
        for (inset, z, h) in [(0, 6, 5), (3, 11, 2)] { box(-dw / 2 + inset, body + 1, dh + z, dw - 2 * inset, 1, h, Palette.skyGlass, .glass, emission: 200, group: Mask.transom) }
        if shut { for third in 1...2 { box(-dw / 2 - 2, body + 2, 5 + dh * third / 3, dw + 4, 1, 3, Palette.board, .wood) } }
        for jamb in [-dw / 2 - 4, dw / 2 + 1] { box(jamb, body + 2, 5, 3, 1, dh + 10, Palette.trimLight) }
        box(-dw / 2 - 4, body + 2, 5 + dh + 7, dw + 8, 1, 3, Palette.trimLight)
        box(-2, body + 2, 5 + dh + 6, 4, 1, 5, Palette.trim)
        for (x, y, z) in lanterns { fit(Self.doorLamp, x: x, y: y, z: z) }
        if look.decay == .weathered {
            let bay = max(8, radius / 3)
            stack.carve(x: -bay / 2, y: radius / 7, z: eave - 5, w: bay + bay / 2, d: radius + 3, h: top - eave + 7)
            stack.carve(x: bay, y: radius * 2 / 5, z: eave - 9, w: max(4, bay * 2 / 3), d: radius, h: top - eave + 11)
            Ruins.tuft(&stack, x: body / 2, y: Civic.chord(body, body / 2), z: 4, size: 7)
        } else if look.decay == .overgrown {
            let bay = max(8, radius / 3), z = eave * 2 / 3
            for section in 0..<3 {
                let x = (section - 1) * bay, drop = section == 1 ? 0 : max(4, eave / 12)
                stack.carve(x: x, y: section == 1 ? -radius / 3 : 0, z: z + drop, w: bay, d: 2 * radius, h: top - z + 1) }
            let x = body * 3 / 5, y = Civic.chord(body, x)
            for step in stride(from: 4, to: eave * 2 / 3, by: 6) { stack.paint(x + step / 6 % 3, y - 2, step, 8, 5, 8, .leaf(step.isMultiple(of: 12) ? 0x829A53 : Ruins.leaf)) }
            Ruins.rubbleChip(&stack, x: -radius / 3, y: radius, z: 0, seed: UInt32(seed)) }
    }
    private mutating func cylinder(_ radius: Int, z: Int, h: Int, material: CityVoxelMaterial = .stone, lift: Float = 0, ao: UInt8 = 0, color: (Int) -> UInt32) {
        guard radius > 0, h > 0 else { return }
        Stacks.roundRows(radius, step: 2) { y, c in
            box(-c, y, z, 2 * c, 2, h, color(y), material, normal: SIMD3(Float(c), Float(y + 1), lift * Float(radius)), ao: ao) } }
}
extension CityRenderer {
    func drawVoxelCivicHalls(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample, shadow: Bool, courtyardWing: Int? = nil, clearCourt: Bool = false) {
        drawCivic(&context, plot, sample, shadow, silo: false, wing: courtyardWing, clearCourt: clearCourt) }
    func drawVoxelCivicSilo(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample, shadow: Bool) { drawCivic(&context, plot, sample, shadow, silo: true) }
    private func drawCivic(_ context: inout GraphicsContext, _ plot: CityPlot, _ sample: CityPalette.Sample, _ shadow: Bool, silo: Bool, wing: Int? = nil, clearCourt: Bool = false) {
        let type = plot.civicArchetype, pivot = silo ? Civic.siloPivot(type) : Civic.hallPivot(type), powered = sitePose(for: plot).powered
        let at = IsoProjection.project(pivot.x, pivot.y), look = Civic.Look(plot: plot, ruin: ruinTier(for: plot), decay: power.stage(for: plot.id), crashed: !powered)
        let court = clearCourt ? CGPoint(x: plot.w / 2, y: plot.d / 2).citySquare(Prop.crashedIslandCourtRadius) : nil
        let suffix = wing.map { ".wing.\($0)" } ?? "", cleared = clearCourt ? ".court.\(plot.w).\(plot.d)" : "", key = look.key(type, silo: silo) + suffix + cleared
        func build() -> CityVoxelStack { silo ? Civic.silo(type, look: look) : Civic.hall(type, look: look, courtyardWing: wing, clearCourt: court) }
        if shadow { return drawVoxelShadow(context: &context, key: look.silhouetteKey(type, silo: silo) + suffix, at: at, modelKey: key, build: build) }
        let lighting = civicLighting(plot, .init(darkness: sample.night), powered: powered, silo: silo, look: look)
        let lights = Civic.siloLanternLights(type, from: pivot, power: lighting.lamps)
        drawVoxel(context: &context, key: key, at: at, extraLights: lights, nearbyLights: !silo, emission: lighting.mask, build: build) }
    private func civicLighting(_ plot: CityPlot, _ light: CityWindowLight, powered: Bool, silo: Bool = false, look: Civic.Look? = nil) -> (mask: Mask, lamps: Float) {
        guard powered, !power.brownout(plot.id) else { return (.empty, 0) }
        let lamps = Civic.lanternPower * Float(light.amount)
        if let ruin = look.map(\.ruin) ?? ruinTier(for: plot) {
            let warning = ruin == .quarantined ? ruinWarning(for: plot) : 0
            return (.init(plan: nil, occupied: [], powered: warning > 0, light: light, material: .init(warning: warning)), lamps * Float(warning) / 8) }
        let state = look?.state ?? CalmCityStyle.buildingState(for: plot), active = state == .free || state == .allocated
        let plan = silo ? nil : buildingPlans[BuildingID(plotID: plot.id, slot: 0)]
        return (.init(plan: plan, occupied: occupiedRooms, powered: active, light: light, material: .init(running: state == .allocated)), active ? lamps : 0) }
    func gatherCivicLights(into field: CityVoxelFrame, plan: CityRenderPlan) {
        let light = CityWindowLight(darkness: field.sample.night)
        guard light.isOn else { return }
        let density = Float(Units.groundTexelsPerWorldUnit)
        for plot in plan.lightPlots where plot.isCivic {
            let pose = sitePose(for: plot)
            guard pose.powered else { continue }
            let load = Float(min(1, plot.cpuFraction ?? 0))
            for point in [pose.site.powerAnchor, pose.tetherSocket] { field.emit(SIMD3(Float(point.x), Float(point.y), Float(point.z + 0.12)), 0x65DEFF, 3.8, (0.48 + 0.96 * load) * Float(light.amount)) }
            let (mask, power) = civicLighting(plot, light, powered: pose.powered)
            if mask.hasRooms, let rooms = buildingPlans[BuildingID(plotID: plot.id, slot: 0)] {
                for room in rooms.apertures where mask.contains(room.room.index + 1) {
                    let p = room.anchor
                    field.emit(SIMD3(Float(p.x), Float(p.y), Float(p.z + pose.lift)), mask.material.warm, 56 / density, 0.13 * Float(light.amount)) } }
            guard power > 0 else { continue }
            let pivot = Civic.siloPivot(plot.civicArchetype), base = SIMD3(Float(plot.x + pivot.x), Float(plot.y + pivot.y), Float(pose.deckZ)) * density
            for mount in Civic.siloLanternMounts(plot.civicArchetype) { field.add(Civic.lamp(mount, at: base, power: power)) } }
    }
}
enum RuinTier: Int, Comparable, Sendable {
    case quarantined, abandoned, collapsed
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var dark: Bool { self >= .abandoned }
    static func tier(for plot: CityPlot) -> Self? {
        let node = plot.node, state = (node.schedulerState ?? node.state).lowercased(), label = node.stateLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if state.contains("*") || ["down", "not responding", "not_responding", "failed", "failing"].contains(label) { return .collapsed }
        var tier: Self? = label == "maintenance" ? .quarantined : label == "powered down" || label == "offline" ? .abandoned : nil
        var drain = label == "drain" || label == "draining"
        for token in state.split(whereSeparator: { $0 == "+" || $0 == "," }) {
            switch token.drop(while: \.isWhitespace).prefix(while: { $0.isLetter || $0 == "_" }) {
            case "down", "not_responding", "no_resp", "fail", "failed", "failing": return .collapsed
            case "maint", "resv", "reserved", "draining", "drng": if tier == nil { tier = .quarantined }
            case "drained", "drned", "power_down", "powered_down", "offline": tier = .abandoned
            case "drain": drain = true
            default: break
            } }
        guard tier == nil, drain else { return tier }
        let active = node.jobs.contains { $0.state == "RUNNING" || $0.state == "COMPLETING" } || node.gres.contains { ($0.used ?? 0) > 0 } || (node.cpu?.allocated ?? 0) > 0
        return active ? .quarantined : .abandoned }
}
enum CityVoxelRuins {
    static let cavity: UInt32 = 0x282e39, splinter: UInt32 = 0x856447, amberCloth: UInt32 = 0xF4B733, leaf: UInt32 = 0x4b694a
    private static let serviceBox: [Stacks.Course] = [.init(0, 26, 24, 6, 0x464858, .metal), .init(6, 18, 16, 14, 0xF59B35, .glass, emission: 170),.init(20, 20, 18, 3, 0x645D59, .metal)]
    static func serviceBeacon(arc: Bool) -> CityVoxelStack {
        var stack = Stacks()
        stack.courses(serviceBox)
        guard arc else { return stack }
        for sign in [-1, 1] { for (i, run) in [6, 6, 18, 18, 30, 30].enumerated() { stack.paint(sign * run - 4, -2, 23 + 5 * i, 9, 5, 6, .glass(0xFFF1B0, 255)) } }
        return stack }
    static func apron(of plot: CityPlot) -> CGRect { CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).insetBy(dx: -3.5, dy: -3.5) }
    private static let barricadeObstacles: Set<CityOccupancy.Tag> = [.road, .avenue, .river, .bridge, .parkingLot, .parkingDriveway, .plot, .building, .shop,
        .tree, .lamp, .intersection, .prop, .parkedCar, .fixture]
    static func barricadeAnchor(for plot: CityPlot, occupancy: CityOccupancy) -> CGPoint? {
        let midX = plot.x + plot.w / 2, half = Units.world(Prop.barricadeLength / 2), back = Units.world(Prop.barricadeDepth / 2)
        let right = Units.world(Prop.barricadeConeX + 6), front = max(back, Units.world(Prop.barricadeConeY + 6)), width = half + right, y = plot.y + plot.d + back + 0.06
        for index in 0..<7 {
            let offset = CGFloat((index + 1) / 2) * (width + 0.04) * (index.isMultiple(of: 2) ? 1 : -1), x = midX + offset
            guard x - half > plot.x, x + right < plot.x + plot.w else { continue }
            let extent = CGRect(x: x - half, y: y - back, width: width, height: back + front)
            if occupancy.isClear(rect: extent, blockedBy: barricadeObstacles) { return CGPoint(x: x, y: y) } }
        return nil }
    static let char: UInt32 = 0x342D2F, burntTimber: UInt32 = 0x614034, ironFlange: UInt32 = 0x976049, ember: UInt32 = 0xEA5D2D, emberCore: UInt32 = 0xFFAD55
    static func weather(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, roofTop: Int, bottom: Int, stage: AbandonmentStage, seed: UInt32, rootWall: CityVoxelBuildings.RoofSpan? = nil) {
        guard stage == .weathered || stage == .overgrown else { return }
        let x = span.x, y = span.y, w = span.w, d = span.d, eave = span.z, top = max(roofTop + 8, eave + 10), wall = rootWall ?? span
        let height = max(12, eave - bottom), holeX = x + w * (53 + Int(seed % 12)) / 100, holeY = y + d * (56 + Int((seed >> 8) % 11)) / 100
        if stage == .weathered {
            let a = max(7, w / 9), b = max(7, d / 8)
            for row in 0..<3 {
                let retreat = row == 1 ? 0 : a / 4
                stack.carve(x: holeX - a / 2 + retreat, y: holeY + b * row / 3, z: eave - 4, w: a - 2 * retreat, d: b * (row + 1) / 3 - b * row / 3, h: top - eave + 4) }
            let chip = min(14, max(6, min(w, d) / 8)), cornerX = x + w - chip, cornerY = y + d - chip
            for (offset, loss) in [(chip / 2, 15), (0, 7)] { stack.carve(x: cornerX + offset, y: cornerY + offset, z: eave - loss, w: chip + 26, d: chip + 26, h: top - eave + loss) }
            tuft(&stack, x: holeX, y: holeY + b / 2, z: eave - 4, size: min(15, max(6, (top - eave) / 6)))
            tuft(&stack, x: wall.x + wall.w / 4, y: wall.y + wall.d + 3, z: bottom, size: 7)
        } else {
            let a = max(11, w * 38 / 100), left = holeX - a * 2 / 3, sill = eave - max(8, height * 36 / 100), innerY = y + d / 4, run = y + d - innerY
            for cut in [true, false] {
                for section in 0..<4 {
                    let start = left + a * section / 4, end = left + a * (section + 1) / 4, shoulder = section == 0 || section == 3, z = sill + (shoulder ? height / 8 : section * 2)
                    let rear = innerY + (shoulder ? run / 5 : 0)
                    if cut {
                        stack.carve(x: start, y: rear, z: z, w: end - start, d: y + d + 28 - rear, h: top - z)
                    } else { stack.box(start, rear - 4, z - 4, end - start, 9 - section, 4, 0x776252, material: .stone, ao: 30) }
                } }
            for (side, run, rootPercent) in [(false, 0, 13), (false, 1, 79), (true, 0, 18), (true, 1, 68)] {
                let root = (side ? wall.d : wall.w) * rootPercent / 100, climb = (wall.z - bottom) * (run == 0 ? 69 : 92) / 100
                for z in stride(from: 0, to: climb, by: 6) {
                    let u = root + (z / 12 + run) % 4 * 2, p = wall.point(side, u, bottom + z, out: -3)
                    stack.paint(p.x, p.y, p.z, 5, 5, 7, .leaf(0x435B38))
                    if (z / 6 + run) % 3 == 1 { continue }
                    let vines = wall.facade(side, along: u - 2, out: 0, width: 10, depth: 4)
                    stack.paint(vines.x, vines.y, p.z + 2, vines.w, vines.d, 5, .leaf(z.isMultiple(of: 12) ? 0x829A53 : leaf)) } }
            pile(&stack, x: left + a / 2, y: wall.y + wall.d + 7, z: bottom, width: min(a, 43), depth: min(d / 3, 30), rise: min(15, height / 5), seed: seed, hot: false) }
    }
    static func crackChimney(_ stack: inout CityVoxelStack, x: Int, y: Int, w: Int, d: Int, top: Int) {
        let step = max(2, w / 8)
        for index in 0..<4 { stack.carve(x: x + w * 2 / 3 - index * step, y: y + d - max(3, d / 3), z: top - 4 - 3 * index, w: step + (index == 0 ? 4 : 2), d: d / 2 + 4, h: index == 0 ? 6 : 4) }
    }
    private static func scatter(_ seed: UInt32, _ index: Int) -> UInt32 { seed &+ UInt32(index) &* 0x9e37_79b9 }
    static func footings(_ stack: inout CityVoxelStack, x: Int, y: Int, w: Int, d: Int, z: Int, unit: Int, seed: UInt32) {
        guard w >= 8 * unit, d >= 8 * unit else { return }
        for edge in 0..<4 {
            let alongX = edge.isMultiple(of: 2), length = alongX ? w : d, pieces = min(10, max(3, length / (11 * unit)))
            for piece in 0..<pieces {
                let roll = scatter(seed, edge * 23 + piece)
                guard (roll >> 20) % 7 < 3 else { continue }
                let start = length * piece / pieces + unit, run = max(2 * unit, (length / pieces) * (50 + Int((roll >> 11) % 36)) / 100)
                let breadth = 2 * unit, px = x + (alongX ? start : edge == 1 ? 0 : w - breadth), py = y + (alongX ? (edge == 0 ? 0 : d - breadth) : start), h = unit * (1 + Int((roll >> 28) % 3))
                stack.box(px, py, z, alongX ? run : breadth, alongX ? breadth : run, h, piece.isMultiple(of: 2) ? 0x817D6C : 0x9A927B, material: .stone, ao: 28)
                stack.paint(px, py, z, alongX ? run / 2 : breadth, alongX ? breadth : run / 2, h + unit, .leaf(0x758052)) } }
    }
    static func tuft(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, size: Int) {
        stack.place((x - size / 2, y - size / 3, z, size, max(2, size * 2 / 3), 2, .leaf(leaf)), (x, y, z + 1, 2, 2, size, .leaf(0x819958)), (x - 2, y + 1, z + 1, 2, 2, max(2, size * 2 / 3), .leaf(0x6F874B)))
    }
    static func sapling(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, size h: Int) {
        let a = max(2, h / 4)
        stack.place((x, y, z, max(1, h / 9), max(1, h / 9), h, .timber(0x716147)), (x - a, y - a / 2, z + h / 2, 2 * a + 1, a + 1, a, .leaf(0x576F42)),
                    (x - a / 2, y - a, z + 2 * h / 3, a + 1, 2 * a + 1, a, .leaf(0x748B4E)), (x - a / 2, y - a / 2, z + h - a / 2, a + 1, a + 1, a, .leaf(0x92A75E))) }
    private static func wallLoss(_ stage: AbandonmentStage) -> Int { stage == .derelict ? 29 : stage == .overgrown ? 13 : 0 }
    static func shellTop(bottom: Int, eave: Int, stage: AbandonmentStage) -> Int {
        let height = max(16, eave - bottom)
        return bottom + max(34, height * (103 - wallLoss(stage)) / 100 + 8) }
    struct Collapse {
        let span: CityVoxelBuildings.RoofSpan, bottom: Int, seed: UInt32
        var entrance: Int? = nil, entranceWidth: Int? = nil
        private static let masonry: [UInt32] = [0x665248, 0x56463F, 0x56463F, 0x463835, 0x51403D, 0x51403D, 0x51403D], backing: [UInt32] = [0x725A50, 0x68544C, 0x654E47, 0x7C6357]
        private var height: Int { max(16, span.z - bottom) }
        private var thickness: Int { min(16, max(4, min(span.w, span.d) / 13)) }
        private var floor: Int { bottom + 3 }
        var ashMouth: SIMD3<Int> { SIMD3(entrance ?? span.x + span.w * 36 / 100, span.y + span.d - thickness / 3, floor + 11) }
        private func top(_ x: Int, _ y: Int, tooth: Int, stage: AbandonmentStage) -> Int {
            let u = (x - span.x) * 100 / span.w, v = (y - span.y) * 100 / span.d, skew = 36 + Int(seed % 13)
            let chip = (tooth * 419 + Int(seed >> 10)) % 17 - 8, intact = 95 - (u * skew + v * (76 - skew)) / 100
            return bottom + height * max(9, intact + chip - wallLoss(stage)) / 100 }
        func dress(_ stack: inout CityVoxelStack, details: Bool = true, stage: AbandonmentStage = .maintained, cold: Bool = false) {
            stack.box(span.x, span.y, bottom, span.w, span.d, 3, cold ? 0x33343C : 0x615449, material: .stone, ao: cold ? 54 : 30)
            for face in 0..<4 { wall(&stack, face: face, stage: stage) }
            guard details else { return }
            let deck = max(floor + 2, bottom + height * (stage == .derelict ? 21 : 38) / 100), width = min(span.w * 46 / 100, span.w - thickness)
            for band in 0..<5 {
                let x = span.x + width * band / 5, next = span.x + width * (band + 1) / 5, run = max(thickness + 2, span.d * (49 - 6 * band + 3 * (band % 2)) / 100)
                let z = cold ? deck - band * 2 : deck - 2
                let shade: UInt32 = cold ? (band.isMultiple(of: 2) ? 0x4F535B : 0x62646A) : band.isMultiple(of: 2) ? 0x645449 : 0x756256
                stack.box(x, span.y + 2, z, next - x, run, 5, shade, material: cold ? .slate : .stone, ao: 34)
                stack.paint(x, span.y + run - 3, z, next - x - 1, 6, 2, .timber(burntTimber))
                if cold {
                    let size = max(4, next - x), reach = min(span.d - run, 20 + 4 * (band % 3))
                    for joint in 0..<4 {
                        stack.paint(x + size / 2 + joint * 2, span.y + run + reach * joint / 4 - 4, z - joint * 3, 4, reach / 4 + 4, 4, .timber(0x7B5A45)) } }
                if band == 2 || band == 3 {
                    let lip = min(8, max(4, thickness))
                    stack.box(x, span.y + run + 1 - lip, z + 4, next - x, lip, 3, ironFlange, material: .metal, ao: 8) } }
            let mouth = ashMouth, rubbleW = min(span.w / 2, 62), rubbleD = min(span.d / 3, 43)
            pile(&stack, x: mouth.x, y: span.y + span.d + (cold ? rubbleD / 3 : -rubbleD / 2), z: floor,
                 width: rubbleW, depth: rubbleD, rise: min(height / 5, 20), seed: seed, hot: !cold && stage == .maintained)
            pile(&stack, x: span.x + span.w * 66 / 100, y: span.y + span.d / 2, z: floor, width: rubbleW * 2 / 3, depth: rubbleD, rise: min(height / 4, 25), seed: seed ^ 0x9e37_79b9, hot: false)
            guard stage != .maintained else { return }
            for index in 0..<(stage == .weathered ? 2 : 5) {
                let x = span.x + span.w * (13 + 17 * index) / 100, y = span.y + span.d * (44 + (index * 13 + Int(seed % 31)) % 48) / 100
                tuft(&stack, x: x, y: y, z: floor, size: 6 + index)
                if stage >= .overgrown && index.isMultiple(of: 2) { sapling(&stack, x: x, y: y, z: floor, size: min(30, max(12, height / 7))) } }
        }
        private func wall(_ stack: inout CityVoxelStack, face: Int, stage: AbandonmentStage) {
            let alongX = face < 2, street = face.isMultiple(of: 2), length = alongX ? span.w : span.d
            let plane = street ? (alongX ? span.d : span.w) - thickness : 0, divisions = min(18, max(6, length / max(6, thickness)))
            let center = alongX ? (entrance.map { ($0 - span.x) * 100 / span.w } ?? 35) : 59, width = alongX ? entranceWidth.map { min(19, max(9, $0 * 65 / length)) } ?? 19 : 21
            typealias Bay = (start: Int, end: Int, lintel: Int, top: Int, sill: Int, roll: Int, supported: Bool)
            var bays: [Bay] = (0..<divisions).map { index in
                let a = length * index / divisions, b = length * (index + 1) / divisions, mid = (a + b) / 2
                let high = top(span.x + (alongX ? mid : plane), span.y + (alongX ? plane : mid), tooth: index + face * 23, stage: stage)
                let roll = Int(seed >> 11) + index * 119 + face * 19, position = mid * 100 / length, main = abs(position - center), light = abs(position - (center >= 50 ? 24 : 79))
                let secondary = alongX && length >= 120 && main > width + 6 && light <= 7
                let opening = street && (main <= width || secondary), distance = secondary ? light : main
                let window = secondary || !alongX, rest = min(high, bottom + height * ((window ? 11 : 2) + distance / 3) / 100)
                let foot = opening ? rest : high, crown = min(high, max(foot, bottom + height * (47 - distance / 2 - roll % 8) / 100))
                return (a, b, opening ? crown : floor, high, foot, roll, foot == high) }
            // Propagate support across overlapping lintels from either intact end.
            for step in [1, -1] {
                let first = step > 0 ? 1 : divisions - 2
                for index in stride(from: first, to: step > 0 ? divisions : -1, by: step) {
                    let a = bays[index - step], b = bays[index]
                    if a.supported && max(a.lintel, b.lintel) < min(a.top, b.top) { bays[index].supported = true } }
            }
            for (index, bay) in bays.enumerated() {
                let a = bay.start, b = bay.end, roll = bay.roll, foot = bay.sill, high = bay.top
                func strip(_ p: Int, _ low: Int, _ thick: Int, _ h: Int, _ color: UInt32, ao: UInt8 = 27) {
                    let rect = span.course(alongX, a, p, b - a, thick)
                    stack.box(rect.x, rect.y, low, rect.w, rect.d, h, color, material: .stone, ao: ao) }
                let crown = foot != high && bay.supported ? bay.lintel : high
                for (low, finish) in [(floor, foot), (crown, high)] where finish > low {
                    let inset = roll % 3
                    strip(plane + (street ? 0 : inset), low, thickness - inset, finish - low, Self.masonry[roll % 7])
                    let inner = plane + (street ? 0 : thickness - 2)
                    strip(inner, low, 2, finish - low, Self.backing[(roll / 3) % Self.backing.count], ao: 12)
                    let edge = street ? plane + thickness - inset - 3 : plane + inset, cap = min(3, finish - low)
                    strip(edge, finish - cap, 4, cap, 0x816A59)
                    // Soot streaks and occasional missing spalls, never raised horizontal courses.
                    let faceDepth = street ? plane + thickness - inset - 1 : inner + 1
                    for chip in 0..<3 where finish - low > 9 {
                        let hash = Int(scatter(UInt32(roll), chip) >> 12), u = a + hash % max(1, b - a - 2)
                        let z = low + 3 + (hash / 31) % (finish - low - 8)
                        let rect = span.course(alongX, u, faceDepth, min(b - u, 1 + hash % 3), 1)
                        stack.box(rect.x, rect.y, z, rect.w, rect.d, 3 + hash % 4, chip == 0 ? 0x7B6357 : 0x4C3D39, material: .stone, ao: 28)
                    }
                }
                guard stage >= .overgrown, street, index % 3 == 1 else { continue }
                let vines = span.course(alongX, a, plane + thickness - 3, 8, 5)
                for z in stride(from: floor, to: min(foot, high), by: 8) {
                    stack.paint(vines.x + (index + z / 8) % 3, vines.y, z, vines.w, vines.d, min(9, foot - z), .leaf(z.isMultiple(of: 16) ? leaf : 0x789356)) } }
        }
    }
    private static let rubbleTones: [UInt32] = [0x887363, 0xB19A7F, 0x866657, 0x4E4340]
    private static func pile(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, width: Int, depth: Int, rise: Int, seed: UInt32, hot: Bool = true) {
        let w = max(8, width), d = max(8, depth), h = max(5, rise), skirt = max(2, h / 4), coreW = w / 3, coreD = d / 3, crest = z + skirt + h / 2
        stack.box(x - w / 2, y - d / 2, z, w, d, skirt, 0x50443F, material: .stone, ao: 45)
        stack.box(x - coreW, y - coreD, z + skirt, 2 * coreW, 2 * coreD, h / 2, 0x69554A, material: .stone, ao: 29)
        for index in 0..<14 {
            let roll = scatter(seed, index)
            func chip(_ n: Int, _ shift: Int, _ spread: Int) -> Int { max(4, n * (15 + Int((roll >> shift) % UInt32(spread))) / 100) }
            let dx = (Int(roll % 25) - 12) * w / 26, dy = (Int((roll >> 9) % 23) - 11) * d / 24, px = x + dx, py = y + dy
            let pz = abs(dx) < coreW && abs(dy) < coreD ? crest : z + skirt - 1, bw = chip(w, 18, 23), bd = chip(d, 27, 20), bh = 3 + Int((roll >> 25) % 7)
            let material: CityVoxelMaterial = index.isMultiple(of: 5) ? .wood : index % 7 == 3 ? .metal : .stone
            let shade = material == .wood ? burntTimber : material == .metal ? ironFlange : rubbleTones[index % 4]
            stack.box(px - bw / 2, py - bd / 2, pz, bw, bd, bh, shade, material: material, ao: 40)
            stack.paint(px - 1, py - 1, pz + bh, max(2, bw / 2), max(2, bd / 2), 2, Stacks.Paint(material == .stone ? 0xA58A72 : shade, material))
            if hot && index % 3 != 2 { stack.place((px, py, pz + bh + 2, 3 + index % 4, 3, 2, Stacks.Paint(ember, .stone, 166)), (px + 1, py, pz + bh + 4, 2, 2, 1, Stacks.Paint(emberCore, .stone, 220))) }
        } }
    static func fallout(seed: UInt32, side: Bool, drop: Int, scale: Int) -> CityVoxelStack { .sculpt { stack in
        func fan(_ u: Int, _ v: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ hash: UInt32) {
            pile(&stack, x: side ? v : u, y: side ? u : v, z: z, width: side ? d : w, depth: side ? w : d, rise: h, seed: hash) }
        fan(0, -max(8, scale / 2), 0, scale * 2, scale, scale * 55 / 100, seed)
        if drop > 0 { fan(scale / 3, max(4, scale / 5), -drop, scale, scale / 2, scale / 3, seed ^ 0xBB67_AE85) }
    } }
    static func siloFootings(_ stack: inout CityVoxelStack, radius: Int, x: Int, y: Int, unit: Int, seed: UInt32) {
        for index in 0..<16 {
            let roll = scatter(seed, index)
            guard (roll >> 20) % 7 < 4 else { continue }
            let angle = Double(index) * .pi / 8, r = Double(radius - unit), px = x + Int((cos(angle) * r).rounded()) - unit
            let py = y + Int((sin(angle) * r).rounded()) - unit, h = unit * (1 + Int((roll >> 28) % 3))
            stack.place((px, py, 0, 3 * unit, 3 * unit, h, .stone(0x8B8470)), (px + unit, py, 0, 2 * unit, 2 * unit, h + unit, .leaf(0x758052))) } }
    static func siloRing(_ stack: inout CityVoxelStack, radius: Int, eave: Int, seed: UInt32, stage: AbandonmentStage = .maintained, cold: Bool = false) {
        let pitch = max(4, radius * 22 / 100), rings = 32
        for index in 0..<rings {
            let angle = Double(index) * 2 * .pi / Double(rings), x = Int((cos(angle) * Double(radius - pitch / 2)).rounded())
            let y = Int((sin(angle) * Double(radius - pitch / 2)).rounded()), hash = (Int(seed % 53) + index * 39) % 23, near = x > 0 && y > 0, loss = stage == .derelict ? 20 : stage == .overgrown ? 12 : 0
            let h = eave * max(5, 54 - (x + y) * 27 / max(1, radius) + hash - 11 - loss) / 100, color: UInt32 = index.isMultiple(of: 3) ? 0x755344 : burntTimber, dropped = near && index > 2 && index < 7
            stack.box(x - pitch / 2, y - pitch / 2, 4, pitch, pitch, dropped ? 6 : h, color, material: .wood, ao: 49)
            if stage >= .overgrown && dropped && index.isMultiple(of: 2) { sapling(&stack, x: x, y: y, z: 7, size: min(27, max(12, radius / 3))) }
            guard !dropped, h > 22 else { continue }
            for z in stride(from: 19, to: h, by: max(18, eave / 5)) { stack.paint(x - pitch / 2 - 1, y - pitch / 2 - 1, z, pitch + 2, pitch + 2, 3, .metal(ironFlange)) } }
        pile(&stack, x: 2, y: radius / 4, z: 4, width: radius, depth: radius / 2, rise: 12, seed: seed, hot: !cold && stage == .maintained)
        if stage != .maintained { tuft(&stack, x: radius / 3, y: radius / 2, z: 4, size: 8) } }
    private struct Relief {
        let span: CityVoxelBuildings.RoofSpan, side: Bool, x, z, limit, scale: Int
        func paint(_ stack: inout CityVoxelStack, _ u: Int, _ v: Int, _ w: Int, _ h: Int, _ offset: Int, _ depth: Int, _ color: UInt32, _ material: CityVoxelMaterial, ao: UInt8 = 0) {
            let out = offset * limit / scale, thickness = min(limit - out, max(1, depth * limit / scale)), p = span.facade(side, along: x + u, out: out, width: w, depth: thickness)
            stack.box(p.x, p.y, z + v, p.w, p.d, h, color, material: material, ao: ao) } }
    static func window(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, side: Bool, x: Int, z: Int, width: Int, height: Int, sequence: Int, relief: Int = 10) {
        guard width >= 3, height >= 4 else { return }
        let patch = Relief(span: span, side: side, x: x, z: z, limit: relief, scale: 10)
        patch.paint(&stack, -2, -2, width + 4, height + 5, 0, 3, 0x66574e, .wood)
        patch.paint(&stack, 0, 0, width, height, 3, 2, cavity, .matte, ao: 70)
        let from = sequence.isMultiple(of: 2) ? 1 : width - 2
        for tooth in 0..<min(4, height / 3) {
            let piece = max(1, min(width / 3, 5) - tooth), u = from == 1 ? from : from - piece + 1
            patch.paint(&stack, u, height - 2 - tooth * 2, piece, 2, 5, 1, 0x637d7c, .glass) }
        let plank = height >= 25 ? 5 : 3
        for step in 0..<4 {
            let along = (width + 3) * step / 4, end = (width + 3) * (step + 1) / 4, rise = (height - plank) * (sequence.isMultiple(of: 2) ? step + 1 : 4 - step) / 6
            patch.paint(&stack, along - 2, rise, end - along + 1, plank, 6, 3, step.isMultiple(of: 2) ? splinter : 0x936e50, .wood) }
        if height >= 18 && !sequence.isMultiple(of: 3) { patch.paint(&stack, 1, height * 3 / 4, width + 1, 4, 8, 2, 0x6c503c, .wood) } }
    static func wall(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, bottom: Int, side: Bool, seed: UInt32, tier: RuinTier, relief: Int = 14) {
        let length = side ? span.d : span.w, height = span.z - bottom
        guard height >= 12, length >= 15 else { return }
        let patch = Relief(span: span, side: side, x: 0, z: 0, limit: relief, scale: 14), width = tier == .abandoned ? 3 : 1, steps = min(10, max(3, height / (tier == .quarantined ? 20 : 7)))
        let jump = min(7, max(2, length / (steps + 4))), root = length * (side ? 58 : 73) / 100, originZ = span.z - min(9, height / 3), extent = height * (tier == .abandoned ? 3 : 1) / 5
        let pigment: UInt32 = tier == .quarantined ? 0x6C625C : cavity
        var previous = root + jump
        for step in 0..<steps {
            let z = originZ - extent * step / steps, foot = originZ - extent * (step + 1) / steps, x = max(0, root - step * jump / 2 + (step.isMultiple(of: 3) ? jump : -jump / 2))
            patch.paint(&stack, min(x, previous), z - width + 1, abs(x - previous) + width, width, 6, 2, pigment, .stone)
            patch.paint(&stack, x, foot, width, z - foot + 1, 6, 2, pigment, .stone)
            if tier.dark && step % 3 == 1 {
                let tip = max(0, x - jump)
                patch.paint(&stack, tip, foot, x - tip + 2, width, 6, 2, 0x51474b, .stone) }
            previous = x }
        guard tier.dark else { return }
        let vine = min(length - 9, max(4, length * (side ? 24 : 13) / 100)), clusters = min(14, max(2, height / 7))
        for step in 0..<clusters {
            let sway = Int((seed >> (step % 5 * 5)) % 7) - 3, z = bottom + step * 5, x = max(0, min(length - 9, vine + sway + step / 3))
            patch.paint(&stack, x + 2, z, 3, 7, 7, 3, 0x3d523b, .foliage)
            if step % 3 != 1 { patch.paint(&stack, x, z + 2, 9 - step % 4, 5, 8, 5, step.isMultiple(of: 3) ? leaf : 0x648052, .foliage) } }
    }
    static func ribbon(phase: Int) -> CityVoxelStack { .sculpt { stack in
        stack.paint(-6, -3, -2, 12, 6, 3, .timber(splinter))
        for fold in 0..<6 {
            let sway = [0, 1, 0, -1][(phase + fold / 2) & 3] * fold / 2
            stack.paint(-5 + sway, 2 + abs(sway), -5 * (fold + 1), 10 - fold, 3, 5, Stacks.Paint(fold % 3 == 1 ? 0xB17B39 : amberCloth)) }
        stack.paint(0, 3, -33, 2, 2, 3, Stacks.Paint(amberCloth))
    } }
    static func rubbleChip(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, seed: UInt32) {
        let w = 6 + Int(seed % 6)
        stack.box(x, y, z, w, 5, 3, 0x70635C, material: .stone, ao: 35)
        stack.paint(x + 1, y + 1, z + 3, w - 3, 3, 2, .stone(0xA29A85)) }
}
