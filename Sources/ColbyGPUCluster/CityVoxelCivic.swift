import SwiftUI
import simd
private typealias Civic = CityVoxelCivic
private typealias Prop = CityVoxelProps
private typealias Units = CityScale
enum CityVoxelCivic {
    static let workshopRackSpot = CGPoint(x: 16.2, y: 14.3), inset = 3, lanternRadius: Float = 2.4 * Float(Units.groundTexelsPerWorldUnit), lanternPower: Float = 1.3
    // Keep every fitting inside the authored hall envelope: roof contacts,
    // structural damage and the moving island's collision plan stay shared.
    struct Foundry {
        let stone, roof, seam, accent: UInt32
        let banks, lanes, patina: Int
        var key: String { ".foundry.\(stone).\(banks).\(lanes).\(patina)" }
        init?(_ node: ClusterNode) {
            guard let cpu = node.cpuHardware else { return nil }
            switch cpu.vendor {
            case "AuthenticAMD":
                (stone, roof, seam, accent) = (0xC77A58, 0x733D40, 0xB86B48, 0xF4B759)
                patina = 0
            case "GenuineIntel":
                let era = cpu.microarchitecture
                patina = era.hasPrefix("Broadwell") ? 3 : era.hasPrefix("Skylake") ? 2 : era.hasPrefix("Cascade") ? 1 : 0
                (stone, roof, seam, accent) = switch patina {
                case 3: (0xA95740, 0x713D32, 0xC67B47, 0xCE9A61)
                case 2: (0xBBA883, 0x414F64, 0x9DA8A8, 0xFFD590)
                case 1: (0xA8BBC7, 0x214F84, 0x619CD2, 0x97DBF6)
                default: (0xD9EDE3, 0x117D7B, 0x7DC9C9, 0xACFFD6)
                }
            default: return nil
            }
            lanes = cpu.isa.contains("amx_tile") ? 2 : cpu.isa.contains("avx512f") ? 1 : 0
            banks = Self.banks(memoryMB: node.memoryMB?.total ?? 0)
        }
        static func banks(memoryMB: Int) -> Int {
            Int(ceil(2.4 * log2(1 + Double(max(0, memoryMB)) / 65_536)))
        }
    }
    struct Look {
        enum Entrance { case shut, open }
        let state: SiteState.BuildingUse, entrance: Entrance, ruin: RuinTier?, decay: Wear, crashed: Bool
        var foundry: Foundry?
        init(state: SiteState.BuildingUse, entrance: Entrance = .shut, ruin: RuinTier? = nil, decay: Wear = 0, crashed: Bool = false) {
            (self.state, self.ruin, self.decay, self.crashed) = (state, ruin, decay, crashed)
            self.entrance = crashed || ruin != nil || state == .drained || decay >= 0.10 ? .shut : entrance }
        func silhouetteKey(_ type: CivicArchetype, silo: Bool = false) -> String {
            let form = silo ? "silo.\(type.rawValue)" : "hall.\(type.rawValue).\(entrance == .open)"
            return crashed ? "civic.\(form).crashed.d\(decay.wearByte)" : "civic.\(form).r\(ruin?.rawValue ?? -1).d\(decay.wearByte)" }
        func key(_ type: CivicArchetype, silo: Bool = false) -> String { "\(silhouetteKey(type, silo: silo)).fog\(state == .unknown)" } }
    static func hallPivot(_ type: CivicArchetype) -> CGPoint { layout(type).pivot }
    static func siloPivot(_ type: CivicArchetype) -> CGPoint { type.silo.footprint.cityCenter }
    static func siloRadius(_ type: CivicArchetype) -> Int { Units.texels(type.silo.w / 2) }
    struct Door: Sendable {
        enum Style: Sendable { case panel, roller, arch }
        let mass: Int, centerX: CGFloat, width, height: Int, style: Style }
    private static func doorSpecs(_ type: CivicArchetype) -> [Door] {
        let specs: [(CGFloat, Int, Int)] = switch type {
        case .assembly, .longAssembly: [(type.halls[0].footprint.midX + 3, 40, 52), (6, 26, 40)]
        case .workshop: [(6.25, 72, 56), (15.75, 72, 56)]
        case .courtyard, .compactCourt: [(11, 30, 46), (type.halls[1].footprint.midX, 28, 44), (type.halls[2].footprint.midX, 28, 44)] }
        let style: Door.Style = type.isAssembly ? .panel : type == .workshop ? .roller : .arch
        return specs.enumerated().map { Door(mass: $0, centerX: $1.0, width: $1.1, height: $1.2, style: style) } }
    static let siloDoor = (width: 18, height: 34)
    static let sill = 5
    static func storefront(_ type: CivicArchetype, mass index: Int? = nil) -> CityScale.ShopFront? {
        let geometry = layout(type)
        guard let door = geometry.doorways.first?.door, index == nil || door.mass == index else { return nil }
        let face = geometry.parts[door.mass].s.maxY - inset
        return .init(x: door.centerX, y: geometry.pivot.y + Units.world(face + 2), z: Units.world(sill),
                     width: door.width, height: door.height)
    }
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
    private static func part(_ mass: CivicMass, pivot: CGPoint) -> Part {
        let x = Units.texels(mass.x - pivot.x), y = Units.texels(mass.y - pivot.y)
        let span = Span(x: x, y: y, w: Units.texels(mass.x + mass.w - pivot.x) - x, d: Units.texels(mass.y + mass.d - pivot.y) - y, z: Units.texels(mass.h))
        return (span, Units.texels(mass.roofH), hex(mass.facade)) }
    private struct Layout: Sendable {
        let footprint: CGRect, pivot: CGPoint, parts: [Part], doorways: [Mason.Doorway], inventory: MasonryInventory, footprints: [CGRect], mounts: [(x: Int, y: Int, z: Int)]
        init(_ type: CivicArchetype) {
            let halls = type.halls, rects = halls.map(\.footprint), rect = rects.reduce(CGRect.null) { $0.union($1) }, pivot = rect.cityCenter
            let r = Civic.siloRadius(type), x = Civic.siloDoor.width / 2 + 8, z = Civic.siloDoor.height - 1, y = min(r - 6, Civic.chord(r - Civic.inset, x) - 1)
            (footprints, mounts) = (rects + [type.silo.footprint], [(-x, y, z), (x, y, z)])
            let parts = halls.map { Civic.part($0, pivot: pivot) }
            let doors = Civic.doorSpecs(type).map { door in
                (door: door, along: Units.texels(door.centerX - pivot.x) - parts[door.mass].s.x) }
            (footprint, self.pivot, self.parts, doorways, inventory) = (rect, pivot, parts, doors, Civic.windows(type, parts: parts, doors: doors)) } }
    private static let layouts = Dictionary(uniqueKeysWithValues: CivicArchetype.allCases.map { ($0, Layout($0)) })
    private static func layout(_ t: CivicArchetype) -> Layout { layouts[t]! }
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
        case .assembly, .longAssembly:
            let start = b.maxX - a.x, pitch = (a.w - start) / type.frontBays, cross = (a.d - 2 * inset) / 4
            bays(0, false, 16, 28, 46, type.frontBays) { i in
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
        case .courtyard, .compactCourt:
            let count = type == .compactCourt ? 3 : 5
            bays(2, true, 18, 22, 32, count) { parts[2].s.d * (2 * $0 + 1) / (2 * count) } }
        return inventory }
    private static let intactBounds: [CivicArchetype: [CityWorldBox]] = Dictionary(uniqueKeysWithValues: CivicArchetype.allCases.map { type in
        let look = Look(state: .free, entrance: .open)
        return (type, type.halls.indices.map { hall(type, look: look, courtyardWing: $0).worldBox(at: hallPivot(type)) }
                + [silo(type, look: look).worldBox(at: siloPivot(type))]) })
    static func plan(for plot: CityPlot, condition: BuildingPlan.Condition) -> BuildingPlan {
        let type = plot.civicArchetype, model = layout(type), state = SiteState.buildingUse(plot)
        let z = condition.deckZ ?? CivicArchetype.slabHeight, ruin = condition.tier(0)
        let datum = CityWorldAnchor(x: plot.x + model.pivot.x, y: plot.y + model.pivot.y, z: z)
        let cut = condition.progress.map { Units.texels(type.maxHeight * CGFloat($0) / 8) }
        let collapsed = StructuralDamage.collapsed(ruin, condition.decay, crashed: condition.crashed)
        let halls = type.halls, all = halls + [type.silo], landform = plot.civicLandform
        let relic = condition.crashed && !condition.decay.footingsOnly ? IslandRelic(plot: plot) : nil
        var masses: [BuildingPlan.Mass] = all.indices.map { i in
            let mass = all[i], rect = mass.footprint.offsetBy(dx: plot.x, dy: plot.y)
            let part: BuildingPlan.CivicPart = i == halls.count ? .silo : .hall(i)
            if relic?.razed.contains(i) == true { return .init(form: .rubble, footprint: .null, solids: [], civicPart: part) }
            if let damaged = condition.damagedMass(rect, z: z, height: Units.texels(mass.h),
                entrance: model.doorways.first { $0.door.mass == i }.map { plot.x + $0.door.centerX } ?? rect.midX,
                tier: ruin, part: part) { return damaged }
            var box = intactBounds[type]![i].offsetBy(dx: plot.x, dy: plot.y, dz: z)
            let top = min(cut ?? Int.max, Units.texels(box.maxZ - z))
            box.maxZ = z + Units.world(top)
            return .init(form: cut != nil ? .scaffold(top) : .intact(top), footprint: box.footprint, solids: [box], civicPart: part) }
        for group in landform.groups {
            var rect = CGRect.null, boxes: [CityWorldBox] = []
            for socket in group.sockets {
                let base = socket.rect.offsetBy(dx: plot.x, dy: plot.y)
                guard !condition.razed(base) else { continue }
                rect = rect.union(base)
                guard !condition.decay.footingsOnly else { continue }
                let height = min(socket.height, cut.map(Units.world) ?? socket.height)
                if collapsed && group.role == .reservoir {
                    let top = Ruins.shellTop(bottom: 0, eave: Units.texels(height), wear: condition.decay)
                    boxes += BuildingPlan.walls(base, z: z, top: top, entrance: base.midX)
                } else { boxes.append(base.cityBox(z, z + (collapsed ? min(0.8, height) : height))) }
            }
            let top = Units.texels((BuildingPlan.envelope(boxes)?.maxZ ?? z) - z)
            let state: BuildingPlan.Form = boxes.isEmpty ? .rubble : collapsed ? (group.role == .reservoir ? .shell(ruin ?? .collapsed, top) : .rubble)
                : cut != nil ? .scaffold(top) : .intact(top)
            masses.append(.init(form: state, footprint: rect, solids: boxes, civicPart: .landmark(group)))
        }
        // The relic stands on no floor of its own: drawn as one piece, solid to anyone who walks into it.
        if let relic { masses.append(.init(form: .rubble, footprint: .null, solids: [relic.rect.offsetBy(dx: plot.x, dy: plot.y).cityBox(z, z + IslandRelic.height / 3)])) }
        let solids = masses.flatMap(\.solids), bounds = BuildingPlan.envelope(solids)
        let top = Units.texels((bounds?.maxZ ?? z) - z)
        let form: BuildingPlan.Form = solids.isEmpty ? .rubble : collapsed ? .shell(ruin ?? .collapsed, top) : cut != nil ? .scaffold(top) : .intact(top)
        return .init(id: .init(plotID: plot.id, slot: 0), inventory: model.inventory, origin: datum,
                     roofSockets: model.parts.map { .init(anchor: datum.offset(texels: SIMD3($0.s.x + $0.s.w / 2, $0.s.y + $0.s.d / 2, $0.top))) },
                     physicalBounds: bounds ?? model.footprint.offsetBy(dx: plot.x, dy: plot.y).cityBox(z, z), form: form, solids: solids, masses: masses,
                     civicTopology: .init(archetype: type, landform: landform.identity), look: .init(state: state, ruin: ruin, decay: condition.decay)) }
    // Synthetic masses without tags may still use the plan's original ordering.
    static func untaggedPart(at index: Int, for plot: CityPlot) -> BuildingPlan.CivicPart? {
        guard index >= 0 else { return nil }
        let halls = plot.civicArchetype.halls
        if halls.indices.contains(index) { return .hall(index) }
        if index == halls.count { return .silo }
        let extra = index - halls.count - 1, groups = plot.civicLandform.groups
        guard groups.indices.contains(extra) else { return nil }
        return .landmark(groups[extra])
    }
    /// W43 C4: `accretion` grows vault/scar/fault/freight/relay modules on the drawn hall spans; `.zero` draws the plain hall.
    static func hall(_ type: CivicArchetype, look: Look, courtyardWing wing: Int? = nil, accretion: AccretionWord = .zero) -> CityVoxelStack {
        let model = layout(type), decay = look.decay, gone = StructuralDamage.collapsed(look.ruin, decay, crashed: look.crashed)
        var parts = model.parts
        if let f = look.foundry {
            for i in parts.indices { parts[i].facade = mix(f.stone, parts[i].facade, 0.15) }
        }
        let seed = seed(type)
        var mason = Mason(look: look, seed: seed)
        func damage(_ i: Int) -> StructuralDamage { .init(span: parts[i].s, bottom: 0, seed: UInt32(seed + i * 829)) }
        for i in parts.indices where wing == nil || wing == i {
            if gone { damage(i).collapse(&mason.stack, wear: decay, cold: look.crashed) }
            else {
                mason.hallPart(type, at: i, parts: parts, doors: model.doorways, pivot: model.pivot)
                if let f = look.foundry { mason.foundry(f, parts[i], type: type, primary: i == 0) }
            } }
        guard !gone else { return mason.stack }
        let chimneyHall = type.isAssembly ? 0 : 1
        if let chimney = type.chimney, wing == nil || wing == chimneyHall { mason.chimney(part(chimney, pivot: model.pivot), from: parts[chimneyHall].s.z) }
        for o in model.inventory.openings where wing == nil || wing == o.mass { mason.window(parts[o.mass].s, o, arched: type.isAssembly && o.mass == 0, shutters: type.hasCourt) }
        if accretion.rawValue != 0 {
            let spans = parts.indices.filter { wing == nil || wing == $0 }.map { parts[$0].s }, salt = seed &+ (wing ?? parts.count) &* 101
            mason.accrete(AccretionSockets.civic(spans: spans, bottom: 6, seed: UInt32(salt)), word: accretion, seed: UInt64(salt)) }
        for i in parts.indices where wing == nil || wing == i { damage(i).finish(&mason.stack, wear: decay) }
        return mason.stack }
    static func silo(_ type: CivicArchetype, look: Look) -> CityVoxelStack {
        var mason = Mason(look: look, seed: seed(type) + 1)
        mason.silo(type.silo, radius: siloRadius(type), lanterns: siloLanternMounts(type))
        return mason.stack }
    static let trunkClearance: CGFloat = 0.5, propClearance: CGFloat = 0.25
    /// Compare the sculpted XY envelopes, including trim and rooftop vaults,
    /// rather than just the authored wall rectangles. Mounted parts belong to
    /// their parent hall, never to another independent footprint.
    @MainActor
    static func placementViolations(for plot: CityPlot) -> [String] {
        let type = plot.civicArchetype
        var obstacles = plot.trees.map { tree in
            let t = Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size), r = CityVoxelTree.model(for: t, lollipop: tree.y >= plot.y + 12).trunkRadius(t) + trunkClearance
            return ("tree@\(t.x),\(t.y)", CGPoint(x: t.x, y: t.y).citySquare(r)) }
        if type == .workshop { obstacles.append(("rack", workshopRackSpot.citySquare(Units.Prop.serverRack.length / 2 + propClearance))) }
        if type.hasCourt { obstacles.append(("fountain", CityRenderer.civicFountainCenter.citySquare(Units.Prop.fountain.length / 2 + propClearance))) }
        let volumes = intactBounds[type]!.map(\.footprint) + plot.civicLandform.sockets.map(\.rect)
        let conflicts = WorldSpace.conflicts(volumes, clearance: Units.world(1) - 1e-8).map { "\(plot.id) \(type.rawValue) masses \($0.0) and \($0.1) lack a clear voxel" }
        return conflicts + obstacles.flatMap { name, rect in
            volumes.enumerated().compactMap { $1.intersects(rect) ? "\(plot.id) \(type.rawValue) mass \($0) overlaps \(name)" : nil } } }
    @MainActor
    static func auditPlacement(scape: CityScape) -> Int {
        let civic = scape.sortedPlots.filter(\.isCivic), violations = civic.flatMap(placementViolations(for:))
        for violation in violations { print("placement-audit VIOLATION: civic \(violation)") }
        print("placement-audit: \(civic.count) civic plots, violations=\(violations.count)")
        return violations.count }
    fileprivate static func seed(_ t: CivicArchetype) -> Int { t.isAssembly ? 11 : t == .workshop ? 23 : 37 }
    fileprivate static func chord(_ radius: Int, _ x: Int) -> Int { Int(Float(max(0, radius * radius - x * x)).squareRoot().rounded()) }
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
            return UInt32((x + (y - x) * t).rounded()) << shift }
        return channel(16) | channel(8) | channel(0) }
    static func hex(_ color: RGB) -> UInt32 {
        UInt32(clamping: Int(color.r.rounded())) << 16 | UInt32(clamping: Int(color.g.rounded())) << 8 | UInt32(clamping: Int(color.b.rounded())) }
    static func accretionSuffix(_ word: AccretionWord) -> String { word.rawValue == 0 ? "" : ".acc\(String(word.rawValue, radix: 16))" }
}
/// W44 M1 hospital lot in world units. Local frame: `u` runs along the street, `v` inward from the street edge.
/// The 12 × 8 u building and the 10 × 8 u triage lawn sit side by side behind a 5.6 u frontage strip
/// (ambulance apron in front of the building, walkway in front of the lawn), so the lot is 22 × 13.6 u.
/// The voxel model is authored with its front at +y and drawn at `angle` (quarter turns of 16).
struct CityHospitalSite: Equatable, Sendable {
    static let length: CGFloat = 22, depth: CGFloat = 13.6, frontage: CGFloat = 5.6, projectedHeight: CGFloat = 8.4
    private static let laneCenter: CGFloat = -1.3
    static let baseBays = 3
    let center: CGPoint, angle: Int, along: CGVector, street: CGVector
    let building: CGRect, lawn: CGRect, apron: CGRect, canopy: CGRect, bounds: CGRect
    /// Doorway, walk-in drop-off, and the stretcher-end transfer point of each permanent bay.
    let door: CGPoint, curb: CGPoint, bays: [CGPoint]
    let spill: CityTriageSpill
    private let curbDepth: CGFloat

    /// `center` is the lot midpoint. `street` points toward the road (+y for a road south of the lot).
    static func make(center: CGPoint, street: CGVector, hospital: Int = 0, lots: [CGRect] = [],
                     plaza: CGPoint? = nil, frontageCurb: (from: CGPoint, to: CGPoint)? = nil,
                     isClear: (CGRect) -> Bool = { _ in true }) -> Self {
        let angle = abs(street.dx) > abs(street.dy) ? (street.dx > 0 ? 12 : 4) : (street.dy < 0 ? 8 : 0)
        return Self(center: center, angle: angle, hospital: hospital, lots: lots, plaza: plaza, frontageCurb: frontageCurb, isClear: isClear)
    }

    private init(center: CGPoint, angle: Int, hospital: Int, lots: [CGRect], plaza: CGPoint?,
                 frontageCurb: (from: CGPoint, to: CGPoint)?, isClear: (CGRect) -> Bool) {
        let heading = CityVoxelStack.directions[angle]
        let along = CGVector(dx: CGFloat(heading.x), dy: CGFloat(heading.y)), street = CGVector(dx: -along.dy, dy: along.dx)
        func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint { Self.local(center, along, street, u, v) }
        func r(_ u0: CGFloat, _ u1: CGFloat, _ v0: CGFloat, _ v1: CGFloat) -> CGRect { .citySpan(p(u0, v0), p(u1, v1)) }
        let door = p(-1, 5.2), lawn = r(1, 11, Self.frontage, Self.depth)
        let lane = frontageCurb ?? (from: p(12, Self.laneCenter), to: p(14, Self.laneCenter))
        let curbDepth = Self.depth / 2 - ((lane.from.x - center.x) * street.dx + (lane.from.y - center.y) * street.dy)
        (self.center, self.angle, self.along, self.street) = (center, angle, along, street)
        (building, self.lawn, apron, canopy, bounds) = (r(-11, 1, Self.frontage, Self.depth), lawn, r(-11, 1, 0, Self.frontage), r(-3, 1, 3, Self.frontage), r(-11, 11, 0, Self.depth))
        (self.door, curb, self.curbDepth) = (door, p(2.4, curbDepth), curbDepth)
        bays = (0..<Self.baseBays).map { let b = Self.bayLocal($0, curbDepth: curbDepth); return p(b.u, b.v) }
        spill = CityTriageSpill(hospital: hospital, door: door, lawn: lawn, lots: lots, plaza: plaza, curb: lane, isClear: isClear)
    }
    private static func local(_ c: CGPoint, _ a: CGVector, _ f: CGVector, _ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let back = depth / 2 - v
        return CGPoint(x: c.x + a.dx * u + f.dx * back, y: c.y + a.dy * u + f.dy * back) }
    fileprivate static func apronBayU(_ k: Int) -> CGFloat { -9.6 + 2.6 * CGFloat(k) }
    /// Apron stalls back in toward the building; bays beyond the apron park along the frontage curb lane, away from the triage side.
    private static func bayLocal(_ k: Int, curbDepth: CGFloat) -> (u: CGFloat, v: CGFloat, stall: (CGFloat, CGFloat, CGFloat, CGFloat)) {
        // Stretchers change hands just behind the parked ambulance's rear doors.
        let transfer = CityVoxelVehicles.AmbulanceBar.length / 2 + 0.35
        if k < baseBays { let u = apronBayU(k); return (u, 2.8 + transfer, (u - 1.3, u + 1.3, 0.2, 5.4)) }
        let u = -13.9 - 5.4 * CGFloat(k - baseBays)
        return (u + transfer, curbDepth, (u - 2.6, u + 2.6, curbDepth - 1.3, curbDepth + 1.3)) }
    func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint { Self.local(center, along, street, u, v) }
    var buildingCenter: CGPoint { building.cityCenter }
    /// Red-cross lantern centre (world units, z above the lot's ground) on the canopy-side roof corner.
    var lantern: SIMD3<Float> { let q = point(0, 6.6); return SIMD3(Float(q.x), Float(q.y), 5.4) }
    var canopyLight: SIMD3<Float> { let q = point(-1, 4.3); return SIMD3(Float(q.x), Float(q.y), 2.1) }
    /// Bay `k` for any `k ≥ 0`, so mutual-aid bays keep extending along the curb lane.
    func bay(_ k: Int) -> CGPoint { let b = Self.bayLocal(max(0, k), curbDepth: curbDepth); return point(b.u, b.v) }
    func stall(_ k: Int) -> CGRect {
        let s = Self.bayLocal(max(0, k), curbDepth: curbDepth).stall
        return .citySpan(point(s.0, s.2), point(s.1, s.3))
    }
    func cell(_ index: Int) -> CGPoint { spill.cell(index).center }
    /// Masts use grid vertices between tents; later masts extend down the curb between spill cells.
    func mast(_ k: Int) -> CGPoint {
        switch k {
        case 0: return point(3, 7.6)
        case 1: return point(3, 11.6)
        case 2: return point(9, 7.6)
        case 3: return point(9, 11.6)
        default: return point(13 + 2 * CGFloat(k - 4), 0.15)
        }
    }

    static func choose(scape: CityScape, land: CGRect, occupancy: WorldSpace.Statics, excluding: [CGRect],
                       hospital: Int = 0, depot: CGRect? = nil) -> Self? {
        let valley = scape.worldLayout.valley
        let roads = scape.roadNetwork.segments.filter { $0.isGrid && $0.layer != .country && $0.visible(above: valley) }
        let solids: [WorldSpace.Statics.Tag: CGFloat] = [.plot: 4, .building: 0, .road: 0, .avenue: 0, .river: 0, .bridge: 0,
            .terrain: 0, .fixture: 0, .tree: 0, .shop: 0, .prop: 0, .lamp: 0, .woodland: 0, .campClearing: 0]
        let fixed = WorldSpace.Statics.TagTable(solids)
        let regular = WorldSpace.Statics.TagTable(solids.merging([.parkingLot: 0, .parkingDriveway: 0]) { _, new in new })
        var protected = excluding
        protected += [CityBridge.natureClearance, CityVoxelWaterfront.quayBox.footprint,
                      CityVoxelWaterfront.boothBox.footprint, CityVoxelWaterfront.lanternBox.footprint]
        protected += scape.plazas.map { CGPoint(x: $0.x, y: $0.y).citySquare(4) }
        if let depot { protected.append(depot.cityInset(-10)) }
        let forbidden = CitySceneStaticPaths.ProjectedCullIndex(bounds: protected, cellSize: 16)
        // Keep the whole lot's projected silhouette (roof plant, lantern, triage tents) clear of the Works Gate span on screen,
        // not just its ground footprint; the gate origin and ground collision are unchanged.
        let gateClearance = scape.worksGateBox?.projectedBounds.cityInset(-2)
        let focus = land.cityCenter, depotCenter = depot?.cityCenter ?? focus
        typealias Candidate = (center: CGPoint, road: CityRoadNetwork.Segment, side: CGFloat, score: CGFloat, tie: Int)
        var best: Candidate?
        func bounds(_ center: CGPoint, horizontal: Bool) -> CGRect {
            let halfX = (horizontal ? Self.length : Self.depth) / 2, halfY = (horizontal ? Self.depth : Self.length) / 2
            return CGRect(x: center.x - halfX, y: center.y - halfY, width: 2 * halfX, height: 2 * halfY)
        }
        func consider(_ center: CGPoint, road: CityRoadNetwork.Segment, side: CGFloat, inside: CGRect, table: WorldSpace.Statics.TagTable) {
            let rect = bounds(center, horizontal: road.isHorizontal)
            let score = 0.6 * center.cityDistance(focus) + 0.4 * center.cityDistance(depotCenter)
            if let best, score > best.score { return }
            guard inside.contains(rect), !forbidden.intersectsAny(rect), occupancy.isClear(rect, against: table),
                  gateClearance.map({ !$0.intersects(rect.cityBox(0, Self.projectedHeight).projectedBounds) }) ?? true else { return }
            let tie = cityStableByteHash("hospital-\(center.x)-\(center.y)")
            if let best, (score, tie) >= (best.score, best.tie) { return }
            best = (center, road, side, score, tie)
        }
        func scanFrontage(grid: Bool) {
            let search = grid ? land.cityInset(8) : land, margin = grid ? Self.length / 2 : 2
            for road in roads {
                let a = max(road.range.lowerBound + margin, road.station(search.origin))
                let b = min(road.range.upperBound - margin, road.station(search.cityEnd))
                guard a <= b else { continue }
                let stations = stride(from: ceil(a / 2) * 2, through: b, by: 2), axis = road.cross(road.a)
                for side: CGFloat in [-1, 1] {
                    let verge = road.half + Self.depth / 2
                    func scan(_ offset: CGFloat) {
                        for u in stations {
                            let center = road.point(along: u, offset: offset)
                            if !grid || search.contains(center) { consider(center, road: road, side: side, inside: land, table: regular) }
                        }
                    }
                    if grid {
                        let v0 = axis + side * (verge + 0.5), v1 = axis + side * (verge + 2)
                        for v in stride(from: ceil(min(v0, v1) / 2) * 2, through: max(v0, v1), by: 2) { scan(v - axis) }
                    } else { scan(side * (verge + 1.25)) }
                }
            }
        }
        // First scan the legal grid band, then its midline if the band falls between grid lines.
        scanFrontage(grid: true)
        if best == nil { scanFrontage(grid: false) }
        // A parking fallback may replace parking paint, but must still fit on dry, unreserved land.
        var replacedLot: String?
        if best == nil {
            for lot in scape.parkingLots.sorted(by: { a, b in
                let areaA = a.rect.width * a.rect.height, areaB = b.rect.width * b.rect.height
                return areaA == areaB ? a.id < b.id : areaA > areaB
            }) {
                for road in roads where road.contains(lot.roadAccess) {
                    let center = lot.rect.cityCenter, side: CGFloat = road.cross(center) < road.cross(road.a) ? -1 : 1
                    consider(center, road: road, side: side, inside: land.intersection(lot.rect), table: fixed)
                }
                if best != nil { replacedLot = lot.id; break }
            }
        }
        guard let pick = best else { return nil }
        let road = pick.road, side = pick.side
        let street = road.isHorizontal ? CGVector(dx: 0, dy: -side) : CGVector(dx: -side, dy: 0)
        let along = CGVector(dx: street.dy, dy: -street.dx), direction: CGFloat = road.isHorizontal ? along.dx : along.dy
        let lane = road.point(along: road.station(pick.center) + 12 * direction, offset: side * road.half / 2)
        let lots = scape.parkingLots.compactMap { $0.id == replacedLot ? nil : $0.rect }
        let plaza = scape.plazas.lazy.map { CGPoint(x: $0.x, y: $0.y) }
            .min { $0.cityDistance(pick.center) < $1.cityDistance(pick.center) }
        return make(center: pick.center, street: street, hospital: hospital, lots: lots,
                    plaza: plaza, frontageCurb: (lane, lane.cityShift(along, 2))) {
            occupancy.isClear($0, against: fixed) && !excluding.contains(where: $0.intersects)
        }
    }
}
extension CityVoxelCivic {
    /// Hospital palette and texel measures (W44 §3); storey 2.4 u, plinth 0.4 u, 12 × 8 u footprint centred on the pivot.
    enum Hospital {
        static let stone: UInt32 = 0xD9D4C7, shade: UInt32 = 0xA9A396, roof: UInt32 = 0x8C9AA3, glass: UInt32 = 0x6FB7C2, crossRed: UInt32 = 0xE5383B
        static let crossWhite: UInt32 = 0xF7F5EF, canopy: UInt32 = 0xECEBE4, mast: UInt32 = 0x5A6068, interior: UInt32 = 0x2B3A4A, hoop: UInt32 = 0x3F4A52
        static let halfLength = Units.texels(6), halfDepth = Units.texels(4), storey = Units.hospitalStoreyTexels, plinth = Units.texels(0.4), doorX = Units.texels(4)
        static let windowPitch = Units.texels(1.6), windowWidth = Units.texels(0.8), windowHeight = Units.texels(1.0), lanternSide = Units.texels(1.2)
        static let plantX = [-Units.texels(4.2), -Units.texels(2.2)], plantY = -Units.texels(1.6)
        static let plantZ = 2 * storey + 3, plantHeight = Units.texels(0.6)
        private static let fanStack = CityVoxelStack.sculpt {
            $0.box(-1, -9, 0, 2, 18, 1, roof, material: .metal)
            $0.box(-9, -1, 0, 18, 2, 1, roof, material: .metal)
            $0.box(-2, -2, 1, 4, 4, 1, shade, material: .metal) }
        static func fan() -> CityVoxelStack { fanStack }
    }
    /// Rebuild buckets: 8 lit-window steps (ward occupancy) × 4 door-slide steps.
    struct HospitalLook: Hashable, Sendable {
        let lit: Int, door: Int
        init(occupancy: Double = 0, doorOpen: Double = 0) {
            lit = Int((7 * Curve.ss(0, 1, occupancy)).rounded())
            door = Int((3 * min(1, max(0, doorOpen))).rounded()) }
        /// `0.35 + 0.65·ss(0, 1, P_in/C)` at bucket resolution; higher buckets only add lit windows.
        var litFraction: Double { 0.35 + 0.65 * Double(lit) / 7 }
        var key: String { "hospital.l\(lit).d\(door)" } }
    static func hospital(_ look: HospitalLook) -> CityVoxelStack {
        var mason = Mason(look: Look(state: .free), seed: 53)
        mason.hospital(look)
        return mason.stack }
    /// Lit wards glow warm at night through the transom group; brownout darkens them. The lantern (group 0) never goes off.
    static func hospitalEmission(night: Double, powered: Bool = true) -> Mask {
        .init(plan: nil, powered: powered, light: .init(darkness: night), material: .init(running: true)) }
}
private enum Palette {
    static let ink: UInt32 = 0x2B2E3F, paper: UInt32 = 0xF4ECDB, trim: UInt32 = 0xE9DEC8, trimLight: UInt32 = 0xF4EBD8, cornice: UInt32 = 0xD3C5AB, plinth: UInt32 = 0x7A726B
    static let plinthCap: UInt32 = 0x988E84, slate: UInt32 = 0x46546C, slateLight: UInt32 = 0x53637B, zinc: UInt32 = 0x98A2A6, zincDark: UInt32 = 0x6E787E, coolGlass: UInt32 = 0x557587
    static let skyGlass: UInt32 = 0x6F8C99, glint: UInt32 = 0x93AEB5, leaf: UInt32 = 0x7B4E35, leafDark: UInt32 = 0x64402C, slat: UInt32 = 0x868D93, slatDark: UInt32 = 0x737A80
    static let shutterGreen: UInt32 = 0x557A68, board: UInt32 = 0xA27A52, interior: UInt32 = 0x302E3A
    static let soot: UInt32 = 0x1F2028, hoop: UInt32 = 0x5C5F69 }
private typealias Span = Pavilion.RoofSpan
private typealias Part = (s: Span, top: Int, facade: UInt32)
private extension Mason {
    typealias H = Civic.Hospital

    /// Faces run +y, +x, −y, −x. All relief fits inside the three-texel facade reveal.
    func wardWall(_ face: Int, at a: Int = 0) -> VoxelSpan {
        let alongX = face.isMultiple(of: 2), back = face >= 2
        let (along, across) = alongX ? (H.halfLength, H.halfDepth) : (H.halfDepth, H.halfLength)
        return VoxelSpan(alongX, a - along, back ? inset - across : across - inset, back: back)
    }

    mutating func hospital(_ look: Civic.HospitalLook) {
        let hx = H.halfLength, hy = H.halfDepth, floor = H.storey, eave = 2 * floor
        let span = Span(x: -hx, y: -hy, w: 2 * hx, d: 2 * hy, z: eave)
        let belt = Civic.mix(Palette.coolGlass, H.glass, 0.32)
        courses(span, (0, 0, 4, Palette.plinth), (1, 4, H.plinth - 7, H.shade), (0, H.plinth - 3, 3, Palette.trim),
                (inset, H.plinth, floor - H.plinth - 6, Civic.mix(H.stone, H.shade, 0.22)),
                (2, floor - 6, 3, Palette.slate), (1, floor - 3, 6, belt), (0, floor + 3, 3, H.crossWhite),
                (inset, floor + 6, floor - 16, H.stone), (2, eave - 10, 4, Palette.slate),
                (1, eave - 6, 3, belt), (0, eave - 3, 3, H.crossWhite), baseAO: 70)
        hospitalWindows(look)
        hospitalEntrance(look.door)
        hospitalRoof()
        hospitalLantern()
    }

    mutating func hospitalWindows(_ look: Civic.HospitalLook) {
        let w = H.windowWidth, h = H.windowHeight, pitch = H.windowPitch
        let surround = MasonryGrammar(stone: Palette.trim, cap: H.crossWhite)
        let joint = Voxels.Paint.stone(Civic.mix(H.stone, Palette.slate, 0.32))
        // Keep the same nested golden-ratio occupancy ranks, including the apron glazing and lobby sidelights.
        var rank = 0
        for face in 0..<4 {
            let wall = wardWall(face), length = face.isMultiple(of: 2) ? 2 * H.halfLength : 2 * H.halfDepth
            let count = (length - 40) / pitch, start = (length - count * pitch) / 2
            for floor in 0..<2 {
                let base = floor == 0 ? H.plinth : H.storey + 6
                let depth = (floor + 1) * H.storey - (floor == 0 ? 6 : 10) - base
                for a in [inset, length - inset - 10] {
                    wall.lay(&stack, a, base, 10, depth, 2, .stone(Palette.trim))
                    for z in stride(from: base + 12, to: base + depth, by: 14) {
                        wall.lay(&stack, a, z, 10, 2, 2, .stone(H.shade))
                    }
                }
                guard face != 0 || floor != 0 else { continue }
                for k in 0...count { wall.lay(&stack, start + k * pitch, base, 2, depth, 1, joint) }
                wall.lay(&stack, inset + 10, base + 8, length - 2 * (inset + 10), 2, 1, joint)
            }
            for k in 0..<count {
                let a = start + k * pitch + (pitch - w) / 2
                for floor in 0..<2 {
                    if face == 0, floor == 0, abs(a + w / 2 - (H.doorX + H.halfLength)) < pitch { continue }
                    let occupied = (Double(rank) * 0.618_033_988_75).truncatingRemainder(dividingBy: 1) < look.litFraction
                    let tint = occupied ? H.glass : (rank.isMultiple(of: 3) ? Palette.coolGlass : Palette.skyGlass)
                    let glass = Voxels.Paint(tint, .glass, occupied ? 165 : 0, occupied ? Mask.transom : 0)
                    rank += 1
                    if face == 0, floor == 0 {
                        if k < CityHospitalSite.baseBays { ambulancePortal(wall, k, glass) }
                        else {
                            let edge = k == CityHospitalSite.baseBays ? -65 : 53
                            wall.lay(&stack, H.halfLength + H.doorX + edge, H.plinth + 4, 12, 57, 2, glass)
                        }
                        continue
                    }
                    let z = floor * H.storey + H.plinth + 16
                    let window = wardWall(face, at: a)
                    window.lay(&stack, -5, z - 6, w + 10, h + 11, 1, .stone(H.shade))
                    surround.window(&stack, window, z, w, h, glass, Palette.trimLight, recess: 1, transom: true)
                    if rank % 3 == 1 {
                        let drape = occupied ? Palette.paper : Palette.glint
                        window.lay(&stack, rank.isMultiple(of: 2) ? 0 : w - 7, z, 7, h, 2, .init(drape, .matte))
                    }
                    window.lay(&stack, 0, z + h - 10, w, 2, 3, .stone(Palette.trimLight))
                    window.lay(&stack, -5, z - 5, w + 10, 5, 2, .stone(Palette.cornice))
                    window.lay(&stack, -6, z - 3, w + 12, 3, 3, .stone(H.crossWhite))
                }
            }
        }
    }

    mutating func ambulancePortal(_ wall: VoxelSpan, _ bay: Int, _ glass: Voxels.Paint) {
        let center = Units.texels(CityHospitalSite.length / 2 + CityHospitalSite.apronBayU(bay))
        let x = center - 40, z = H.plinth
        wall.lay(&stack, x, z, 80, 65, 1, .init(H.interior, .metal))
        for row in 0..<4 {
            wall.lay(&stack, x + 4, z + 1 + row * 6, 72, 5, 2, .init(Palette.zinc, .metal))
        }
        wall.lay(&stack, x + 5, z + 26, 70, 23, 2, glass)
        for a in [x, x + 76, center - 2] { wall.lay(&stack, a, z, 4, 51, 3, .init(H.mast, .metal)) }
        wall.lay(&stack, x - 2, z + 51, 84, 14, 3, .stone(H.crossWhite))
        wall.lay(&stack, x - 2, z + 54, 84, 8, 3, .init(H.crossRed, .metal))
        wall.lay(&stack, center - 11, z + 53, 22, 10, 3, .init(H.hoop, .metal))
        wall.lay(&stack, center - 8, z + 55, 16, 6, 3, .init(0xFFE3A4, .glass, 165, Mask.transom))
    }

    mutating func hospitalEntrance(_ doorStep: Int) {
        let hy = H.halfDepth, c0 = Units.texels(2), c1 = H.halfLength
        let deck = Units.texels(2.2), front = hy + Units.texels(2.6) - inset, post = Units.texels(0.2)
        let wall = wardWall(0, at: c1 + H.doorX), leaf = Units.texels(0.8), slide = Units.texels(0.6) * doorStep / 3
        let tall = Units.texels(2.1)
        wall.lay(&stack, -leaf - 4, H.plinth, 2 * leaf + 8, tall + 4, 1, .init(H.mast, .metal))
        wall.lay(&stack, -leaf, H.plinth, 2 * leaf, tall, 2, .init(H.interior, .matte))
        for (x, sign) in [(-leaf - slide, -1), (slide, 1)] {
            wall.lay(&stack, x, H.plinth, leaf, tall, 3, .init(H.glass, .glass))
            wall.lay(&stack, x + (sign < 0 ? leaf - 3 : 0), H.plinth, 3, tall, 3, .init(H.hoop, .metal))
            wall.lay(&stack, x, H.plinth + 23, leaf, 4, 3, .stone(H.crossWhite))
        }
        for a in [-68, -53, 50, 65] { wall.lay(&stack, a, H.plinth, 3, deck - H.plinth, 3, .init(H.mast, .metal)) }
        wall.lay(&stack, -65, deck - 5, 130, 5, 3, .init(Palette.slate, .metal))
        let run = front - hy + inset, sign = H.doorX
        box(c0, hy - inset, deck, c1 - c0, run, post, H.canopy)
        for x in stride(from: c0 + 18, to: c1, by: 18) {
            box(x, hy - inset, deck + post - 1, 2, run, 1, Palette.zinc, .metal)
        }
        // Wrap the emergency band over the leading edge so it reads from the high street view.
        let enamel = deck + post - 1
        box(c0, front - 24, enamel, c1 - c0, 24, 1, H.crossRed, .metal)
        box(sign - 9, front - 15, enamel, 18, 6, 1, H.crossWhite, .metal)
        box(sign - 3, front - 21, enamel, 6, 18, 1, H.crossWhite, .metal)
        for a in [sign - 60, sign + 18] { box(a, front - 14, enamel, 42, 4, 1, H.crossWhite, .metal) }
        for x in [c0 - 1, c1] { box(x, hy - inset, deck + 1, 1, run, post - 2, H.crossRed) }
        box(c0 - 1, front, deck, c1 - c0 + 2, 1, post, H.crossRed)
        box(sign - 4, front, deck + 2, 9, 1, 3, H.crossWhite)
        box(sign - 1, front, deck, 3, 1, post, H.crossWhite)
        for a in [sign - 48, sign + 12] { box(a, front, deck + 2, 36, 1, 3, H.crossWhite) }
        Voxels.corners(x: (c0 + 2, c1 - post - 2), y: (hy - inset + 2, front - post - 1)) { x, y in
            box(x, y, 0, post, post, deck, H.mast, .metal)
            box(x, y, 0, post, post, 12, H.shade)
            box(x, y, 13, post, post, 5, H.crossRed)
        }
    }

    mutating func hospitalRoof() {
        let ix = H.halfLength - inset, iy = H.halfDepth - inset, z = H.plantZ
        let seam = Civic.mix(H.roof, Palette.slate, 0.52), lap = Civic.mix(H.roof, H.crossWhite, 0.28)
        box(-ix, -iy, z - 3, 2 * ix, 2 * iy, 3, H.roof, .slate)
        for y in stride(from: -96, through: 96, by: 48) {
            box(-ix, y, z - 1, 2 * ix, 2, 1, seam, .slate)
            box(-ix, y + 2, z - 1, 2 * ix, 2, 1, lap, .slate)
        }
        for x in stride(from: -144, through: 144, by: 72) {
            box(x, -iy, z - 1, 2, 2 * iy, 1, seam, .slate)
            box(x + 2, -iy, z - 1, 2, 2 * iy, 1, lap, .slate)
        }
        let wall = 4, coping = 2 * H.storey + Units.texels(0.3)
        for (x, y, dx, dy) in [(-ix, iy - wall, 2 * ix, wall), (-ix, -iy, 2 * ix, wall),
                               (-ix, -iy + wall, wall, 2 * iy - 2 * wall), (ix - wall, -iy + wall, wall, 2 * iy - 2 * wall)] {
            box(x, y, z, dx, dy, coping - z - 3, H.shade)
            box(x, y, coping - 3, dx, dy, 3, H.crossWhite)
        }
        // Two banks of shallow glazed lights leave the lantern corner clear.
        for (y, panes) in [(-112, 9), (74, 7)] {
            let x = -164, length = panes * 36 + 4
            box(x - 3, y - 3, z, length + 6, 42, 2, seam, .slate)
            box(x, y, z + 2, length, 36, 4, H.hoop, .metal)
            for i in 0..<panes {
                let a = x + 4 + i * 36
                box(a, y + 4, z + 6, 32, 28, 1, Palette.coolGlass, .glass)
                box(a, y + 7, z + 6, 32, 21, 1, H.glass, .glass)
                box(a + 3, y + 7, z + 6, 5, 21, 1, lap, .glass)
                box(a - 4, y, z + 6, 3, 36, 2, Palette.zinc, .metal)
            }
            box(x, y + 32, z + 6, length, 4, 2, H.canopy, .metal)
        }
        hospitalPlant()
    }

    mutating func hospitalPlant() {
        let z = H.plantZ, first = H.plantX[0] + 13, lift = Units.texels(1.6)
        // Galvanised return trunk and crimped joints, connected to the two fan cabinets.
        box(first, 0, z, lift - first, 18, 7, Palette.zincDark, .metal)
        box(first, 1, z + 7, lift - first, 14, 2, H.canopy, .metal)
        for x in stride(from: first + 25, to: lift, by: 32) {
            box(x, 0, z + 7, 3, 18, 3, H.mast, .metal)
        }
        for x in H.plantX {
            let y = H.plantY, top = z + H.plantHeight
            box(x + 13, y + 29, z, 16, -y - 29, 9, Palette.zinc, .metal)
            box(x - 2, y - 2, z, 47, 33, 3, Palette.slate, .metal)
            box(x, y, z + 3, 43, 29, H.plantHeight - 5, Palette.zinc, .metal)
            for h in stride(from: 6, through: 15, by: 4) {
                for side in [y, y + 28] { box(x + 4, side, z + h, 35, 1, 2, H.hoop, .metal) }
            }
            box(x, y, top - 2, 43, 29, 2, H.canopy, .metal)
            box(x + 11, y + 4, top, 20, 20, 1, H.hoop, .metal)
        }
        // Ribbed lift overrun stays below the existing fan caps.
        box(lift - 3, -38, z, 110, 76, 3, Palette.slate, .metal)
        box(lift, -35, z + 3, 104, 70, 13, H.stone)
        for y in [-35, 34] {
            for x in [lift + 8, lift + 58] {
                box(x, y, z + 5, 38, 1, 9, H.hoop, .metal)
                box(x, y, z + 8, 38, 1, 2, Palette.zinc, .metal)
            }
        }
        box(lift, -35, z + 16, 104, 70, 2, Palette.zincDark, .metal)
        box(lift + 2, -32, z + 18, 100, 64, 2, H.canopy, .metal)
        for x in stride(from: lift + 10, to: lift + 100, by: 14) {
            box(x, -32, z + 20, 3, 64, 1, Palette.zinc, .metal)
        }
    }

    mutating func hospitalLantern() {
        // Lantern: a 1.2 u cube centred at z 5.4 u with a lit red cross on all four faces and the top, so every quarter-turn view sees one.
        let side = H.lanternSide, lx = Units.texels(5) - side / 2, ly = Units.texels(3) - side / 2, lz = Units.texels(5.4) - side / 2
        let arm = Units.texels(0.9), bar = Units.texels(0.3), a0 = (side - arm) / 2, b0 = (side - bar) / 2
        box(lx, ly, lz, side, side, side, H.crossWhite, .glass, emission: 150)
        func cross(_ place: (_ a: Int, _ b: Int, _ w: Int, _ h: Int) -> Void) { place(a0, b0, arm, bar); place(b0, a0, bar, b0 - a0); place(b0, b0 + bar, bar, a0 + arm - b0 - bar) }
        // The five crosses (±y, ±x, top) sit on disjoint outer faces, so one pass per stroke is order-independent.
        cross { a, b, w, h in
            for y in [ly + side, ly - 1] { box(lx + a, y, lz + b, w, 1, h, H.crossRed, .glass, emission: 230) }
            for x in [lx + side, lx - 1] { box(x, ly + a, lz + b, 1, w, h, H.crossRed, .glass, emission: 230) }
            box(lx + a, ly + b, lz + side, w, h, 1, H.crossRed, .glass, emission: 230) } } }
extension CityVoxelCivic {
    /// The shattered landmark of one dead machine: its own silhouette, cut by a slanted break, with the fallen half beside it.
    static func relic(_ kind: CivicLandform.Kind, _ relic: IslandRelic) -> Voxels { .sculpt(.init(silhouetteInk: false)) { s in
        let r = Units.texels(relic.radius), order = relic.order, tall = [100, 62, 84, 48, 74, 92, 56, 70][order % 8], fall = Double(order) * 2.399
        let step = 8
        func ash(_ tone: UInt32) -> UInt32 { mix(tone, 0x5B5D62, 0.36) }
        /// Hollow round or square shell whose rim falls away toward `fall`.
        func shell(_ cx: Int, _ cy: Int, _ outer: Int, _ height: Int, square: Bool = false, taper: Int = 0, _ tone: (Int, Int) -> UInt32) {
            for y in stride(from: -outer, to: outer, by: step) { for x in stride(from: -outer, to: outer, by: step) {
                let mx = Double(x + step / 2), my = Double(y + step / 2), distance = square ? max(abs(mx), abs(my)) : hypot(mx, my), wall = Double(outer - max(10, outer / 5))
                guard distance <= Double(outer) else { continue }
                let slant = 0.5 + 0.5 * (mx * cos(fall) + my * sin(fall)) / Double(outer), chip = abs(x * 31 + y * 17 + order * 13) % 5
                let top = distance < wall ? 10 : max(12, (Int(Double(height) * (0.34 + 0.66 * slant)) / 12) * 12 - chip * 5)
                for z in stride(from: 0, to: top, by: 24) {
                    // Pull the shell in with height, on whole courses.
                    let pull = taper * z / max(1, height), px = x - x * pull / max(1, outer), py = y - y * pull / max(1, outer)
                    s.paint(cx + px, cy + py, z, step, step, min(24, top - z), .stone(distance < wall ? 0x3B3A3D : ash(tone(z / 24, chip)))) } } } }
        func rubble(_ colors: [UInt32]) { for i in 0..<14 {
            let a = fall + Double(i % 5 - 2) * 0.32, d = Double(r) * (0.72 + 0.06 * Double(i)), size = 9 + (i * 7 + order * 5) % 13
            s.paint(Int(cos(a) * d) - size / 2, Int(sin(a) * d) - size / 2, 0, size, size, 6 + (i * 11) % 15, .stone(ash(colors[i % colors.count]))) } }
        func height(_ world: CGFloat) -> Int { Units.texels(world) * tall / 100 }
        switch kind {
        case .cascade:
            shell(0, 0, r, height(8.2), taper: r / 4) { row, chip in row % 4 == 3 ? 0x77746B : chip < 2 ? 0x9B978B : 0xA9A598 }
            rubble([0x9B978B, 0x77746B, 0x8A867B])
        case .mesa:
            let lean = r / 2, dark: UInt32 = 0x74382B, warm: UInt32 = 0x843F2F
            func brick(_ row: Int, _ chip: Int) -> UInt32 { row == 5 ? 0xB3A894 : chip < 2 ? dark : warm }
            switch order % 4 {
            case 0: // one tall stack and its stump of a twin
                shell(-lean / 2, -lean / 2, r * 11 / 20, height(9), taper: 8, brick); shell(lean, lean, r * 2 / 5, height(3.4), brick)
            case 1: // both stacks down, lying in drums across the deck
                for k in 0..<6 { let t = k * r * 2 / 5 - r, bow = (k * 7 + order) % 3 * 5
                    s.paint(t, -r / 2 + bow, 0, r * 2 / 5 - 6, r / 2, r / 2, .stone(ash(k % 2 == 0 ? dark : warm)))
                    s.paint(t + 4, -r / 2 + bow + r / 2, r / 8, r * 2 / 5 - 14, 2, r / 4, .stone(0x2A2220)) }
                shell(-lean, lean, r * 9 / 20, height(2.2), brick)
            case 2: // the gas holder: an empty ring of steel posts
                for post in 0..<10 { let a = Double(post) * .pi / 5, up = Units.texels(5.4) * (post * 7 % 10 < 3 ? 2 : 5) / 5
                    let px = Int(cos(a) * Double(r - 8)), py = Int(sin(a) * Double(r - 8))
                    s.paint(px - 5, py - 5, 0, 10, 10, up, .metal(0x6F7C82))
                    if up > 120 { for z in [up / 3, up * 2 / 3, up - 8] { s.paint(px - 14, py - 14, z, 28, 28, 6, .metal(0x8C999E)) } } }
                shell(0, 0, r, Units.texels(0.8)) { _, _ in 0x5E6A70 }
            default: // a single fat kiln, split open
                shell(0, 0, r * 9 / 10, height(6), taper: r / 3, brick) }
            rubble([0x74382B, 0x5A3027, 0x8A4634])
        case .bastion:
            shell(0, 0, r * 9 / 10, height(7.4), square: true) { row, chip in row % 3 == 2 ? 0xB9A488 : chip < 2 ? 0x985639 : 0xA8623F }
            rubble([0x985639, 0xB9A488, 0x7C4A35])
        case .atoll:
            // Bare ribs of the dome, half of them gone.
            shell(0, 0, r, Units.texels(0.9)) { _, _ in 0x9AAFA5 }
            for rib in 0..<12 { let a = Double(rib) * .pi / 6, kept = cos(a - fall) > -0.35 ? 1.0 : 0.45
                for k in stride(from: 0.0, to: kept, by: 0.05) { let e = k * .pi / 2, d = Double(r - 6) * cos(e)
                    s.paint(Int(cos(a) * d) - 4, Int(sin(a) * d) - 4, 30 + Int(Double(r) * 1.5 * sin(e)), 8, 8, 14, .metal(rib % 2 == 0 ? 0xA9C4B8 : 0x5E8E7C)) } }
            rubble([0x9AAFA5, 0x5E8E7C, 0x7D9087])
        case .pier:
            shell(0, 0, r * 3 / 4, height(8.6), taper: 14) { row, chip in row / 2 % 2 == 0 ? (chip < 2 ? 0xC9CBC4 : 0xD8DAD3) : 0x3D7F69 }
            rubble([0xD8DAD3, 0x3D7F69, 0xA9ACA5])
        case .crag:
            // The dish has come off its mount and lies on its rim.
            s.paint(-12, -12, 0, 24, 24, height(5), .metal(0x8D949B))
            Voxels.roundRows(r, step: step) { v, a in s.paint(-a, r / 3, r + v, 2 * a, 10, step, .metal(abs(v) > r * 4 / 5 ? 0x6D747C : 0xC3C8CC)) }
            rubble([0x5A4C60, 0x8D949B, 0x3A3244])
        case .survey:
            // A lattice mast, folded where it failed.
            let mast = height(8.4), knee = mast * 3 / 5, dx = cos(fall), dy = sin(fall)
            for z in stride(from: 0, to: mast, by: 10) { let over = Double(max(0, z - knee)), px = Int(dx * over * 1.1), py = Int(dy * over * 1.1), h = z > knee ? knee + Int(over * 0.35) : z
                for (ax, ay) in [(-13, -13), (9, -13), (-13, 9), (9, 9)] { s.paint(px + ax, py + ay, h, 5, 5, 11, .metal(0x7A6A5C)) }
                if z % 30 == 0 { s.paint(px - 13, py - 13, h, 27, 27, 4, .metal(0x9B5B3E)) } }
            rubble([0x6A6F70, 0x7A6A5C, 0x5E6470])
        } } }
}
/// Stocks and lamps have separate stamps: an allocation change never rebuilds a tower.
private extension Mason {
    static let verdigris = Voxels.Paint.metal(0x2E8C6E), frame = Voxels.Paint.metal(0x254941)
    static func works(_ form: CivicLandform, _ group: CivicLandform.Group, fill: Int, heat: Int, cut: Int?) -> Voxels {
        var s = Voxels()
        guard let origin = group.sockets.first?.center else { return s }
        let kind = form.kind, heatGlow = UInt8(clamping: Int(UInt8(clamping: heat)) * 85)
        for (i, site) in group.sockets.enumerated() {
            let x = Units.texels(site.center.x - origin.x), y = Units.texels(site.center.y - origin.y)
            let r = Units.texels(site.radius), z = Units.texels(site.height)
            func drum(_ radius: Int, _ bottom: Int, _ h: Int, _ ink: Voxels.Paint, ring: Int = 0) {
                Voxels.roundRows(radius, step: 4) { v, a in
                    let d = min(4, radius-v), b = ring == 0 ? 0 : max(0, (radius-ring)*(radius-ring) - (v+d/2)*(v+d/2))
                    let hole = Int(sqrt(Double(b)))
                    if hole == 0 { s.paint(x-a, y+v, bottom, 2*a, d, h, ink) }
                    else { s.paint(x-a, y+v, bottom, a-hole, d, h, ink); s.paint(x+hole, y+v, bottom, a-hole, d, h, ink) } } }
            func cap(_ radius: Int, _ base: Int, _ height: Int, _ color: UInt32) {
                for k in pitches(0, height, 5) { drum(max(2, radius * (height-k) / height), base+k, min(5,height-k), .metal(color)) } }
            switch (kind, site.role) {
            case (.atoll, .landmark):
                drum(r, 0, 15, .stone(0xBCD5C9)); drum(r, 15, 7, .metal(0x2E8C6E))
                let glow = UInt8(200 * fill / 6)
                for k in pitches(0, r, 4) {
                    let a = Int(sqrt(Double(r*r - k*k))), lit = k*6 < r*fill
                    drum(a, 22+k, 4, k%28 == 0 ? .metal(0xD9F5EC) : .glass(lit ? 0x36E0C8 : 0x2FA383, lit ? glow : 0))
                    for rib in 0..<16 { let angle = Double(rib) * .pi / 8
                        let u = Int(Double(a-2)*cos(angle)), v = Int(Double(a-2)*sin(angle))
                        s.paint(x+u-2, y+v-2, 22+k, 4, 4, 5, .metal(0xD9F5EC)) } }
                drum(17, r+18, 10, .metal(0x2E8C6E)); drum(9, r+28, z-r-50, .metal(0xD9F5EC))
                for k in pitches(r+33, z-28, 17) { drum(12, k, 4, .glass(0x36E0C8, glow)) }
            case (.atoll, .units):
                drum(r, 0, z-8, .metal(0x2E8C6E)); drum(r,z-8,8,.glass(0xD9F5EC,120))
            case (.cascade, _):
                for k in pitches(0, z-14, 6) {
                    let delta = Double(k) / Double(z) - 0.7, waist = 38 + Int(Double(r-38)*delta*delta/0.49)
                    drum(waist, k, min(6,z-14-k), .stone(k % 42 == 0 ? 0x9C9789 : 0xB8B3A6)) }
                drum(43, z-15, 3, .stone(0x5E5A52)); drum(36,z-12,1,.stone(0x413D39))
            case (.bastion, .landmark):
                s.paint(x-r, y-r, 0, r*2, r*2, 79, .stone(0xC9754A))
                for k in [0,58,74] { s.paint(x-r, y-r, k, r*2, r*2, 5, .stone(0xF2DDC2)) }
                cap(29,79,z-89,0xBE5235); drum(6,z-10,10,.glass(0xF0CA72,245))
            case (.bastion, .reservoir):
                drum(r-2,0,58,.metal(0xB5673F)); drum(r,fill*54/7,4,.glass(0xACDFE3,135)); cap(r,58,z-58,0xBE5235)
            case (.bastion, .units):
                drum(r,0,58,.stone(0xD98A5E)); cap(r,58,z-58,0xBE5235)
                s.paint(x-3,y+r-2,31,6,3,17,.glass(0xFFB547,heat > 0 ? 205 : 0))
            case (.pier, .landmark):
                drum(23,0,180,.stone(0xF4F6F2))
                for k in [54,137] { drum(24,k,29,verdigris) }
                drum(r,180,Units.PierLens.sill-180,frame)
            case (.pier, .reservoir):
                s.paint(x-r, y-r, 0, 2*r, 2*r, z, .metal(0x2E8C6E))
                s.paint(x-r+4, y+r, 4, 2*r-8, 2, z-8, .glass(0x36E0C8,i*7 < form.banks*fill ? 200 : 0))
            case (.mesa, .landmark):
                for k in pitches(0,z,6) { let a = r - 9*k/z
                    let color: UInt32 = k >= z-7 ? 0x2A2220 : k >= 216 ? 0xE8DCC8 : k % 30 == 0 ? 0x793827 : 0x8E3B2A
                    s.paint(x-a,y-a,k,a*2,a*2,min(6,z-k),.stone(color)) }
                s.paint(x-14,y-14,z-2,28,28,2,.glass(heat == 0 ? 0x2A2220 : 0xFF9A5A, heatGlow))
            case (.mesa, .reservoir):
                let bell = Int((Double(z)-14) * (0.35 + 0.65*Double(fill)/7))
                drum(r-6,0,bell,.metal(0x7D8A90)); drum(r-5,bell-4,4,.metal(0xB6C5CB))
                for k in [0,z-6] { drum(r,k,6,.metal(0x5E6A70),ring:5) }
                for n in [1,-1] { s.paint(x+n*(r-3)-2,y-2,0,4,4,z,.metal(0x5E6A70)); s.paint(x-2,y+n*(r-3)-2,0,4,4,z,.metal(0x5E6A70)) }
            case (.mesa, .units):
                for k in pitches(0,z,4) { drum(r - (r-4)*k*k/(z*z),k,min(4,z-k),.stone(0xA0553A)) }
                s.paint(x-8,y+r-3,0,16,4,17,.glass(heat == 0 ? 0x412B21 : 0xFF9A5A, heatGlow))
            case (.crag, .landmark):
                drum(16,0,166,.metal(0xC8CDD2)); drum(25,0,11,.stone(0x4A4A58)); drum(19,154,14,.metal(0x566275))
            case (.crag, .units):
                for v in pitches(-r,r,3) { let a = r - abs(v)/2
                    s.paint(x-a,y+v,0,2*a,3,z-5,.stone(0x2E2E38)); s.paint(x-a,y+v,z-5,2*a,3,5,.stone(0x4A4A58)) }
            default: break
            }
        }
        if let cut { let span = Units.texels(max(form.w,form.d))
            s.carve(x: -span, y: -span, z: cut, w: 2*span, d: 2*span, h: Units.texels(form.top)) }
        return s
    }
    static func signal(_ kind: CivicLandform.Kind, _ color: UInt32, _ glow: UInt8, towers: Int, bands: Int) -> Voxels {
        .sculpt(.init(silhouetteInk: false)) { s in
            let lamp = Voxels.Paint.glass(color, glow)
            switch kind {
            case .survey: s.paint(-4,-4,0,9,9,86,.metal(0xF4ECDB)); s.paint(-11,-11,86,22,22,22,lamp)
            case .atoll: s.paint(-11,-11,223,22,22,22,lamp)
            case .bastion: s.paint(-12,-12,194,24,24,15,lamp)
            case .mesa: s.paint(-23,-23,202,46,46,14,lamp)
            case .pier:
                // The lens, mullions and projecting hood share one depth stamp:
                // a separate emissive overlay would paint over its own roof.
                let r = Units.PierLens.radius, rib = Units.PierLens.rib, sill = Units.PierLens.sill
                let top = Units.texels(Units.PierLens.height), eave = top - 3 * rib
                func course(_ radius: Int, _ z: Int, _ h: Int, _ paint: Voxels.Paint) {
                    Voxels.roundRows(radius, step: rib) { y, a in
                        s.paint(-a, y, z, 2*a, min(rib, radius-y), h, paint)
                    }
                }
                // A hooded lantern, not a red fault beacon. Louvres open from the bottom up.
                course(r-rib, sill, eave-sill, .glass(color, glow / 3))
                for tier in 0..<bands {
                    let pitch = (eave - sill) / SiteState.lensBands
                    course(r-rib, sill + tier * pitch, pitch - 1, lamp)
                }
                for side in [-1, 1] {
                    let u = side * (r-rib) - rib/2
                    s.paint(u, -rib/2, sill, rib, rib, eave-sill, frame)
                    s.paint(-rib/2, u, sill, rib, rib, eave-sill, frame)
                    for sign in [-1, 1] {
                        s.paint(side*r/2-rib/2, sign*r/2-rib/2, sill, rib, rib, eave-sill, frame)
                    }
                }
                course(r+rib, eave, rib, frame)
                course(r, eave+rib, rib, verdigris)
                course(r/2, top-rib, rib, frame)
            case .cascade:
                for i in 0..<towers { let y = Units.texels(4.6*CGFloat(i))
                    Voxels.roundRows(43,step:3) { v,a in
                        let edge = abs(v) > 35 ? a : min(7,a)
                        s.paint(-a,y+v,187,edge,3,15,lamp); s.paint(a-edge,y+v,187,edge,3,15,lamp) } }
            case .crag:
                // A tilted parabolic reflector. Rotating the stamp changes both rim and cup together.
                Voxels.roundRows(61,step:4) { v,a in
                    for x in pitches(-a,a,4) { let r2 = x*x + v*v, z = 178 + r2/146 + v*57/100
                        s.paint(x,v*82/100,z,4,4,5,r2 > 52*52 ? lamp : .metal(0xE9ECEF)) } }
                s.paint(-3,-3,178,6,6,41,.metal(0x475362)); s.paint(-6,-6,218,12,12,9,.glass(0xFFEDB2,glow))
            }
        }
    }
}
extension CityRenderer {
    private func landmark(_ context: inout CityInk, _ plot: CityPlot, _ sample: CityPalette.Sample,
                          _ group: CivicLandform.Group, shadow: Bool, cut: Int?) {
        guard let first = group.sockets.first else { return }
        let form = plot.civicLandform, role = group.role, kind = form.kind, at = first.center.cityProjection
        let liveRAM = role == .reservoir || kind == .atoll, liveHeat = kind == .mesa || (kind == .bastion && role == .units)
        let fill = liveRAM ? Int(((plot.facts.ramFraction ?? 0) * (kind == .atoll ? 6 : 7)).rounded()) : 0
        let heat = liveHeat ? Int((sitePose(for: plot).theta * 3).rounded()).clamped(to: 0...3) : 0
        let key = "foundry.\(kind.rawValue).\(role.rawValue).b\(form.banks).m\(group.sockets.count).f\(fill).t\(heat).c\(cut ?? -1)"
        let economy = power.economy(plot.id)
        func build() -> Voxels { .sculpt(Mason.works(form,group,fill:fill,heat:heat,cut:cut)) {
            $0.tenancy(economy)
        } }
        let surface = key + economy.key
        if shadow { return drawVoxelShadow(context: &context,key:key,at:at,modelKey:surface,build:build) }
        drawVoxel(context:&context,key:surface,at:at,build:build)
        if role == .landmark && cut == nil { drawCivicSignal(&context,plot,sample,at:at) }
    }
    func drawCivicSignal(_ context: inout CityInk, _ plot: CityPlot, _ sample: CityPalette.Sample, at: CGPoint) {
        let form = plot.civicLandform, kind = form.kind, status = plot.facts.outage ?? plot.facts.localCode
        let dark = plot.facts.outage == nil && power.economy(plot.id).dark
        let color = dark ? SiteState.Mill.unlit : status.scene.pigment.enamel, active = status == .active || status == .partial
        let bands = active ? SiteState.louvres(plot.facts.scheduledFill) : 0
        let glow = dark ? 0 : SiteState.beacon(status, night: sample.night > 0.5)
        let time = voxelFrame?.time ?? 0, turning = power.economy(plot.id).powered && !reduceMotion && active
        let phase = turning && kind == .crag ? Int(time / (6 - 4 * min(1,plot.facts.cpuFraction ?? 0))) & 7 : 1
        let key = "landmark.\(kind.rawValue).\(color).\(glow).\(bands).\(form.sockets.count)"
        drawVoxel(context:&context,key:key,at:at,angle:kind == .crag ? phase * 2 : 0,nearbyLights:false) {
            Mason.signal(kind,color,glow,towers:form.sockets.count,bands:bands) }
        if kind == .pier && active && !reduceMotion {
            var beam = context; beam.opacity *= 0.35
            drawVoxel(context:&beam,key:"landmark.pier.beam",at:at,angle:(Int(time) & 7) * 2,nearbyLights:false) {
                .sculpt(.init(silhouetteInk:false)) { s in
                    for i in 0..<12 { let r = i + 3
                        s.paint(Units.PierLens.radius+i*9,-r,Units.PierLens.beam-r/2,9,2*r,r,.glass(0xFFE9A8,UInt8(240-i*15))) } } }
        }
    }
}
private struct Mason: CityVoxelMason {
    typealias Doorway = (door: Civic.Door, along: Int)
    var stack = Voxels()
    let look: Civic.Look, seed: Int, inset = Civic.inset
    var weathering: MasonryGrammar.Weathering { .init(ruin: look.ruin, decay: look.decay, unknown: look.state == .unknown, palette: .civic) }
    private mutating func shell(_ part: Part, quoins: Bool) { let s = part.s, eave = s.z
        courses(s, (0, 0, 5, Palette.plinth), (1, 5, 1, Palette.plinthCap), (inset, 6, eave - 6, part.facade), baseAO: 70)
        for side in [false, true] { masonry(part, side: side) }
        if quoins { self.quoins(s, color: Civic.mix(part.facade, Palette.paper, 0.55)) }
        courses(s, (1, eave - 6, 3, Civic.mix(part.facade, Palette.paper, 0.3)), (0, eave - 3, 3, Palette.cornice))
        for side in [false, true] { crackWall(s, side, bottom: 6, seed: UInt32(truncatingIfNeeded: seed + s.x), relief: inset) } }
    private mutating func masonry(_ part: Part, side: Bool) {
        let s = part.s, margin = inset, length = (side ? s.d : s.w) - 2 * margin
        let brick = part.facade == Civic.hex(DistrictStyle.Civic.clayBrick) || look.foundry?.patina == 3
        let course = Civic.mix(part.facade, brick ? Palette.paper : Palette.ink, brick ? 0.22 : 0.1)
        for z in stride(from: 12, to: s.z - 8, by: brick ? 6 : 9) { face(s, side, margin, z, length, 1, course) }
        let wall = facade(s, side, 0), finish = weathering, stream = seed &+ s.x &* 7 &+ s.y &* 13 &+ (side ? 1 : 0)
        MasonryGrammar.bond(&stack, wall, seed: stream, flecks: length * s.z / 700) { i, roll in
            let k = i * 4, width = 4 + Int(roll(k) * 7), u = margin + Int(roll(k + 1) * Double(max(1, length - width)))
            let z = 8 + Int(roll(k + 2) * Double(max(1, s.z - 18))), shade = Civic.mix(part.facade, roll(k + 3) < 0.5 ? Palette.ink : Palette.paper, 0.1)
            return (u, z, width, 2, finish.tone(shade, .stone)) } }
    private mutating func quoins(_ s: Span, color: UInt32) {
        for (i, z) in stride(from: 6, through: s.z - 12, by: 7).enumerated() {
            let a = i % 2 == 0 ? 10 : 6, b = 16 - a
            for (side, x, w) in [(false, s.w - inset - a, a), (true, s.d - inset - b, b), (true, inset, a), (false, inset, b)] { face(s, side, x, z, w, 6, color) } } }
    mutating func window(_ s: Span, _ o: MasonryInventory.Opening, arched: Bool, shutters: Bool) {
        let side = o.side, center = s.along(o.position, side: side), z = o.sill, width = o.width, height = o.height, group = o.group, a = center - width / 2
        if shutters && !dark {
            let width = Int((7 * Curve.ss(0.35, 0.15, look.decay)).rounded())
            for x in [center - 13 - width, center + 13] where width > 0 {
                face(s, true, x, 17, width, 34, depth: 2, Palette.shutterGreen, .wood) } }
        if boardedWindow(s, side, a, z, width, height, sequence: center + z, relief: inset) { return }
        casement(s, side, a, z, width, height, Palette.coolGlass, Palette.trim, Palette.trimLight, group, rise: arched ? 5 : 0) }
    private mutating func panel(_ center: Int, y: Int, z: Int, width: Int, height: Int) {
        let x = center - width / 2
        box(x, y, z, width, 1, height, Palette.leaf, .wood)
        for k in stride(from: 4, to: width - 2, by: 5) { box(x + k, y, z, 1, 1, height, Palette.leafDark, .wood) }
        box(center, y, z, 1, 1, height, Palette.ink, .wood)
        for u in [center - 3, center + 2] { box(u, y + 1, z + height * 45 / 100, 2, 1, 4, Prop.brass, .metal) } }
    mutating func door(_ s: Span, _ doorway: Doorway) {
        let door = doorway.door, center = doorway.along, w = door.width, h = door.height, a = center - w / 2, z = Civic.sill
        face(s, false, a - 1, z, w + 2, h + 2, Palette.ink, ao: 80)
        casement(s, false, a, z + h + 1, w, 6, Palette.skyGlass, Palette.trim, Palette.trimLight, Mask.transom, rise: door.style == .arch ? 5 : 0)
        let open = look.entrance == .open && !dark
        if open { face(s, false, a, z, w, h, Palette.interior, .matte, ao: 90) }
        if door.style == .roller { let lift = open ? h * 2 / 3 : 0
            for k in stride(from: lift, to: h, by: 4) { face(s, false, a, z + k, w, min(4, h - k), (k - lift) % 8 == 0 ? Palette.slat : Palette.slatDark, .metal) }
            if !open { face(s, false, center - 4, z + 6, 8, 2, out: 1, Palette.ink, .metal) }
        } else if open { for x in [a, a + w - 3] { face(s, false, x, z, 3, h, out: 1, Palette.leaf, .wood) } }
        else { panel(s.x + center, y: s.maxY - inset, z: z, width: w, height: h) }
        if dark { for row in 1...2 { face(s, false, a - 2, z + h * row / 3, w + 4, 4, out: 1, Palette.board, .wood) } }
        face(s, false, a, z + h, w, 1, depth: 2, Palette.trim)
        for x in [a - 4, a + w + 1] { face(s, false, x, z, 3, h + 7, depth: 2, Palette.trim) }
        face(s, false, a - 2, 4, w + 4, 2, depth: 3, Palette.plinthCap) }
    mutating func oculus(_ s: Span, center: Int, z: Int, radius: Int) {
        let layers: [(Int, UInt32, CityVoxelMaterial)] = [(radius, Palette.trim, .stone), (radius - 3, Palette.ink, .stone), (radius - 4, Palette.coolGlass, .glass)]
        for (r, color, material) in layers { Voxels.roundRows(r, step: 2) { dz, c in face(s, false, center - c, z + dz, 2 * c, 2, depth: 2, color, material) } }
        let inner = radius - 4
        face(s, false, center - 1, z - inner, 2, 2 * inner, depth: 3, Palette.trim, .wood)
        face(s, false, center - inner, z - 1, 2 * inner, 2, depth: 3, Palette.trim, .wood) }
    // Both pitched silhouettes advance in six-texel courses. A sawtooth leaves the last four texels for its glazed riser.
    private mutating func pitched(_ part: Part, teeth: Int? = nil) {
        let slate = look.foundry?.roof ?? Palette.slate
        let seam = look.foundry.map { Civic.mix($0.roof, $0.seam, 0.5) } ?? Palette.slateLight
        let s = part.s, eave = s.z, rise = part.top - eave, gable = teeth == nil, count = teeth ?? 1
        let length = gable ? s.d : s.w, along = gable ? s.w : s.d, segment = (s.d - 36) / 3, width = (s.w - 2 * inset) / 4
        for tooth in 0..<count {
            let start = along * tooth / count, end = along * (tooth + 1) / count - (gable ? 0 : 4), run = end - start, tilt = Float(gable ? 2 * rise : rise) / Float(run)
            for u in stride(from: 0, to: run, by: 6) {
                let band = min(6, run - u), mid = 2 * u + band, offset = start + u, gauge = max(1, rise * (gable ? 12 : band) / run)
                let h = gable ? max(0, rise - abs(mid - run) * rise / run) : rise * mid / (2 * run), z = eave + h - 2
                let lo = gable ? max(offset, inset) : offset, hi = gable ? min(offset + band, s.w - inset) : offset + band
                let normal = gable ? SIMD3<Float>(mid < run ? -tilt : tilt, 0, 1) : SIMD3<Float>(0, -tilt, 1)
                strip(s, !gable, inset, lo, eave - 2, length - 2 * inset, hi - lo, h + 2, part.facade, .stone)
                strip(s, !gable, 0, offset, z, length, band, gauge + 2, u % 12 == 0 ? slate : seam, .slate, normal: normal)
                strip(s, !gable, length - 2, offset, z - 1, 2, band, gauge + 4, Palette.zinc, .metal, normal: gable ? normal : nil)
                if gable && abs(mid - run) < 28 { for bay in 0..<3 { strip(s, false, 10 + bay * (segment + 8), u, z + 1, segment, band, gauge + 2, Palette.skyGlass, .glass, normal: normal) } }
            }
            if gable { return box(s.x + run / 2 - 4, s.y, part.top - 1, 8, s.d, 3, Palette.zincDark, .metal) }
            let y = s.y + end
            box(s.x + inset, y, eave - 2, s.w - 2 * inset, 4, rise, Palette.zincDark, .metal)
            for pane in 0..<4 { let x = s.x + inset + pane * width
                box(x + 3, y + 1, eave + 1, width - 6, 3, rise - 5, Palette.coolGlass, .glass)
                box(x + 8, y + 3, eave + rise / 2, 3, 1, rise / 3, Palette.glint, .glass)
                for seam in stride(from: x + 17, to: x + width - 8, by: 14) { box(seam, y + 2, eave + 1, 2, 2, rise - 5, Palette.zinc, .metal) } }
            box(s.x, y - 1, part.top - 3, s.w, 5, 3, Palette.zinc, .metal)
            box(s.x, y + 1, eave - 3, s.w, 3, 3, Palette.zincDark, .metal) } }
    mutating func flatLid(_ part: Part, openEnds: Bool = false) {
        let s = part.s, z = s.z - 3, h = part.top - z, cut = openEnds ? 0 : inset, across = s.w >= s.d
        box(s.x + cut, s.y + cut, z, s.w - 2 * cut, s.d - 2 * cut, h - 2, look.foundry?.roof ?? Palette.slate, .slate)
        if !openEnds {
            let seam = look.foundry?.seam ?? Palette.slateLight
            for u in stride(from: 16, to: (across ? s.w : s.d) - 8, by: 16) {
                strip(s, across, u, inset, part.top - 2, 1, (across ? s.d : s.w) - 2 * inset, 1, seam, .slate)
                if let f = look.foundry, f.patina > 0 {
                    let offset = (u * 13 + s.w + s.d) % 37
                    strip(s, across, u - 5, inset + offset, part.top - 2, 5, 3 + offset * f.patina / 4, 1, f.seam, .metal)
                }
            }
            for x in [s.x, s.maxX - inset] { box(x, s.y, z, inset, s.d, h, Palette.cornice) } }
        for y in [s.y, s.maxY - inset] { box(s.x, y, z, s.w, inset, h, Palette.cornice) } }
    mutating func chimney(_ part: Part, from: Int) {
        let c = part.s, top = part.top, brick = Civic.mix(part.facade, Palette.ink, 0.2)
        courses(c, (1, from, top - 5 - from, brick))
        let joint = Civic.mix(brick, Palette.paper, 0.2)
        for z in stride(from: from + 4, to: top - 14, by: 6) { mortar(c.x + 1, c.y + 1, z, c.w - 2, c.d - 2, joint) }
        courses(c, (0, top - 12, 2, Civic.mix(part.facade, Palette.paper, 0.15)), (0, top - 5, 5, Civic.mix(Palette.ink, Palette.paper, 0.3)))
        box(c.x + 6, c.y + 6, top - 1, c.w - 12, c.d - 12, 1, Palette.soot, .matte)
        Ruins.crackChimney(&stack, x: c.x, y: c.y, w: c.w, d: c.d, top: top, wear: look.decay) }
    mutating func foundry(_ f: Civic.Foundry, _ part: Part, type: CivicArchetype, primary: Bool) {
        let s = part.s
        courses(s, (0, s.z - 6, 3, f.roof), (0, s.z - 3, 2, f.accent))
        if f.patina > 0 {
            for side in [false, true] {
                let span = side ? s.d : s.w
                for u in stride(from: 12, to: span - 8, by: 38) {
                    let run = f.patina * (3 + (u * 7 + span) % 8)
                    face(s, side, u, s.z - run - 6, 4, run, Civic.mix(f.stone, 0x643C30, 0.48))
                    face(s, side, u + 4, s.z - run / 2 - 6, 2, run / 2, f.seam)
                }
            }
        }
        if type.hasCourt {
            if f.patina == 3 {
                if primary {
                    // A short sooty flue on the end of the crossbar, below the clerestory cap.
                    let flue = Span(x: s.maxX - 65, y: s.y + 30, w: 32, d: 32, z: part.top)
                    chimney((flue, Units.texels(type.maxHeight), f.stone), from: part.top - 3)
                } else {
                    // Overlapping sheets and little rivet heads on the old service wings.
                    for (i, offset) in [108, 160, 249].enumerated() where offset + 42 < s.d {
                        let x = s.x + (i == 0 ? 14 : 36), y = s.y + offset
                        box(x, y, part.top - 2, 44, 42, 2, i == 1 ? f.seam : Palette.zincDark, .metal)
                        for u in [3, 37] { for v in [3, 35] {
                            box(x + u, y + v, part.top, 4, 4, 1, Palette.trim, .metal)
                        } }
                    }
                }
            } else if f.lanes == 2 && !primary {
                for x in [s.x + 10, s.maxX - 19] {
                    box(x, s.y + inset, part.top - 2, 9, s.d - 2 * inset, 2, f.accent, .metal)
                }
            }
        }
        guard primary, f.banks > 0 else { return }
        // The courtyard has a raised clerestory, not a flat central deck.
        let clerestory = type.hasCourt
        let span = clerestory ? Units.texels(8) : s.w, run = clerestory ? Units.texels(1.8) : s.d
        let pitch = type.isAssembly ? 36 : 26
        let n = min(f.banks, (span - 20) / pitch), width = n * pitch + 8
        let depth = min(run - 12, 24 + n * n * (type.isAssembly ? 2 : 1))
        let x = s.x + (s.w - width) / 2, y = s.y + (s.d - depth) / 2
        let z = (clerestory ? Units.texels(type.maxHeight) : part.top) - 5
        // A ribbed memory vault straddles the roof ridge. Parallel bus rails
        // and square matrix tiles distinguish AVX-512 from AMX-capable hosts.
        stack.carve(x: x, y: y, z: z - 1, w: width, d: depth, h: 12)
        if !clerestory { box(x, y, s.z - 4, width, depth, z - s.z + 3, f.roof, .metal) }
        box(x + 2, y + 2, z - 1, width - 4, depth - 4, 1, Palette.ink, .metal)
        for i in 0..<n {
            let a = x + 5 + i * pitch
            box(a, y + 4, z, pitch - 4, depth - 8, 2, f.seam, .metal)
            box(a + 3, y + 7, z + 2, pitch - 10, depth - 14, 1, f.roof, .metal)
            for j in 0..<f.lanes {
                let b = a + (pitch - 4) * (j + 1) / (f.lanes + 1) - 2
                box(b, y + 9, z + 3, 5, depth - 18, 1, f.accent, .metal)
                if f.lanes == 2 {
                    for row in stride(from: y + 10, to: y + depth - 12, by: 8) {
                        box(b - 1, row, z + 4, 6, 5, 1, Palette.skyGlass, .glass)
                    }
                }
            }
        }
        if type.isAssembly {
            // Heat-spreader casing with raised transverse straps over the memory banks.
            for yy in [y + 4, y + depth - 14] {
                box(x, yy, z, width, 10, 5, f.accent, .metal)
                box(x + 3, yy + 2, z + 4, width - 6, 2, 1, Palette.trimLight, .metal)
            }
            for xx in [x, x + width - 6] {
                box(xx, y, z - 2, 6, depth, 7, f.seam, .metal)
            }
        }
    }
    mutating func hallPart(_ type: CivicArchetype, at index: Int, parts: [Part], doors: [Doorway], pivot: CGPoint) {
        let part = parts[index], s = part.s, eave = s.z, top = part.top
        if type == .workshop && index == 2 {
            box(s.x, s.maxY - inset, 0, s.w, inset, 5, Palette.plinth, ao: 70)
            box(s.x, s.y + inset, 5, s.w, s.d - 2 * inset, eave - 5, part.facade)
            masonry(part, side: false)
            return flatLid(part, openEnds: true) }
        let sawmill = type.isAssembly && index == 0
        shell(part, quoins: sawmill || (type == .workshop && index == 1))
        door(s, doors[index])
        if sawmill { let pier = Civic.mix(part.facade, Palette.ink, 0.12), start = parts[1].s.maxX - s.x
            for side in [false, true] {
                let bays = side ? 4 : type.frontBays, a = side ? inset : start, end = side ? s.d - inset : s.w, pitch = (end - a) / bays
                for bay in 1..<bays { face(s, side, a + pitch * bay - 4, 6, 8, eave - 12, depth: 2, pier) } }
            let main = doors[index], z = 19 + main.door.height
            face(s, false, main.along - 18, z, 36, 7, depth: 2, Palette.trimLight)
            face(s, false, main.along - 12, z + 3, 24, 1, out: 2, Palette.ink)
            pitched(part, teeth: type.paneCount)
        } else if type == .workshop {
            pitched(part)
            oculus(s, center: s.w / 2, z: Units.texels(2.7), radius: 16)
        } else if type.isAssembly {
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
            let low = side ? inset : parts[1].s.maxX - s.x, high = side ? s.d - inset : parts[2].s.x - s.x
            let count = max(1, (high - low) / Units.texels(1.5)), pitch = (high - low) / count
            for bay in 0..<count { let center = low + pitch * bay + pitch / 2
                if side || abs(center - doors[0].along) >= pitch / 2 { archway(s, side, center: center, width: 28, height: 40) } }
            if !side { clerestory(part, pivot: pivot, top: Units.texels(type.maxHeight)) } } }
    private mutating func clerestory(_ part: Part, pivot: CGPoint, top: Int) {
        let x = Units.texels(7 - pivot.x), y = Units.texels(3.4 - pivot.y), right = Units.texels(15 - pivot.x), front = Units.texels(5.2 - pivot.y), base = part.top - 2, width = (right - x - 4) / 3
        box(x + 2, y + 2, base, right - x - 4, front - y - 4, top - 4 - base, part.facade)
        let wall = Span(x: x, y: y, w: right - x, d: front - y + 1, z: top)
        for bay in 0..<3 { casement(wall, false, 5 + bay * width, base + 4, width - 6, top - 11 - base, Palette.coolGlass, Palette.trim, Palette.zinc, 0) }
        box(x, y, top - 4, right - x, front - y, 4, look.foundry?.roof ?? Palette.slate, .slate)
        box(x, front - 1, top - 5, right - x, 1, 2, Palette.zinc, .metal) }
    private mutating func archway(_ s: Span, _ side: Bool, center: Int, width: Int, height: Int) {
        let a = center - width / 2, z = 6
        let wall = facade(s, side, a), shade = Voxels.Paint(tone(Palette.interior, .matte))
        wall.lay(&stack, 0, z, width, height, 1, shade, ao: 90)
        MasonryGrammar(stone: tone(Palette.trim, .stone), cap: tone(Palette.trimLight, .stone)).arch(&stack, wall, 0, z + height, width, 5, 4, 1, fill: shade)
        for column in [a - 6, a + width + 1] {
            face(s, side, column, z, 5, height, depth: 2, Palette.trimLight)
            face(s, side, column - 1, z + height - 2, 7, 3, depth: 3, Palette.trim) } }
    private static let doorLamp: [Voxels.Block] = [.init(-1, -3, 6, 2, 3, 2, Prop.iron, .metal), .init(-2, 0, -1, 5, 5, 1, Prop.iron, .metal),
        .init(-2, 0, 0, 5, 5, 7, Palette.coolGlass, .glass, glow: 124, group: Mask.lantern), .init(-1, 1, 1, 3, 4, 5, Palette.glint, .glass, glow: 248, group: Mask.lantern),
        .init(-3, -1, 7, 7, 7, 2, Prop.brass, .metal), .init(-1, 1, 9, 2, 2, 1, Prop.brass, .metal)]
    mutating func silo(_ mass: CivicMass, radius: Int, lanterns: [(x: Int, y: Int, z: Int)]) {
        let body = radius - inset, eave = Units.texels(mass.h), top = Units.texels(mass.roofH)
        let damage = StructuralDamage(span: .init(x: -body, y: -body, w: 2 * body, d: 2 * body, z: eave), bottom: 0, seed: UInt32(seed))
        if StructuralDamage.collapsed(look.ruin, look.decay, crashed: look.crashed) {
            return damage.collapse(&stack, wear: look.decay, cold: look.crashed, round: true) }
        let facade = look.foundry?.stone ?? Civic.hex(mass.facade), stave = Civic.mix(facade, Palette.ink, 0.07)
        cylinder(radius, z: 0, h: 5, lift: 0.6, ao: 70) { _ in Palette.plinth }
        cylinder(body, z: 5, h: eave - 9) { y in (y / 2).isMultiple(of: 2) ? facade : stave }
        let hoop = look.foundry?.roof ?? Palette.hoop
        for z in stride(from: 22, to: eave - 12, by: 24) { cylinder(body + 1, z: z, h: 2, material: .metal) { _ in hoop } }
        cylinder(radius - 1, z: eave - 4, h: 4, lift: 0.5) { _ in Palette.cornice }
        let domeTop = top - 4, dome = domeTop - eave, crown = radius - 2
        for level in stride(from: 0, to: dome, by: 3) {
            let h = min(3, dome - level), f = Float(level + h) / Float(dome + 2)
            let shade = level.isMultiple(of: 6) ? look.foundry?.roof ?? Palette.slate : look.foundry?.seam ?? Palette.slateLight
            let r = max(5, Int((Float(crown) * (1 - f * f).squareRoot()).rounded()))
            cylinder(r, z: eave + level, h: h, material: .slate, lift: 0.4 + 2 * f) { _ in shade } }
        cylinder(4, z: domeTop, h: 4, material: .metal, lift: 1) { _ in Prop.brass }
        let ly = -body * 2 / 5, lx = Civic.chord(body, abs(ly) + 5)
        for rail in [ly - 5, ly + 4] { box(lx, rail, 8, 2, 1, eave - 12, Prop.iron, .metal) }
        for z in stride(from: 12, to: eave - 6, by: 6) { box(lx + 1, ly - 4, z, 1, 8, 1, Prop.ironEdge, .metal) }
        let slitGlass = dark ? Ruins.cavity : Palette.coolGlass
        for (u, v, height, side) in [(93, 37, 55, true), (47, 88, 72, false)] {
            let x = body * u / 100 - (side ? 0 : 1), y = body * v / 100 - (side ? 1 : 0), z = eave * height / 100
            box(x - 1, y - 1, z - 1, side ? 3 : 5, side ? 5 : 3, 13, Palette.trim)
            box(x, y, z, 3, 3, 11, slitGlass, .glass) }
        let dw = Civic.siloDoor.width, dh = Civic.siloDoor.height, portal = Civic.chord(body, dw / 2 + 4) - 2
        box(-dw / 2 - 4, portal, 5, dw + 8, body + 2 - portal, dh + 10, Palette.trim)
        panel(0, y: body + 1, z: 5, width: dw, height: dh)
        for (inset, z, h) in [(0, 6, 5), (3, 11, 2)] { box(-dw / 2 + inset, body + 1, dh + z, dw - 2 * inset, 1, h, Palette.skyGlass, .glass, emission: 200, group: Mask.transom) }
        if dark { for third in 1...2 { box(-dw / 2 - 2, body + 2, 5 + dh * third / 3, dw + 4, 1, 3, Palette.board, .wood) } }
        for jamb in [-dw / 2 - 4, dw / 2 + 1] { box(jamb, body + 2, 5, 3, 1, dh + 10, Palette.trimLight) }
        box(-dw / 2 - 4, body + 2, 5 + dh + 7, dw + 8, 1, 3, Palette.trimLight)
        box(-2, body + 2, 5 + dh + 6, 4, 1, 5, Palette.trim)
        for (x, y, z) in lanterns { fit(Self.doorLamp, x: x, y: y, z: z) }
        damage.finish(&stack, wear: look.decay) }
    private mutating func cylinder(_ radius: Int, z: Int, h: Int, material: CityVoxelMaterial = .stone, lift: Float = 0, ao: UInt8 = 0, color: (Int) -> UInt32) {
        guard radius > 0, h > 0 else { return }
        Voxels.roundRows(radius, step: 2) { y, c in
            box(-c, y, z, 2 * c, 2, h, color(y), material, normal: SIMD3(Float(c), Float(y + 1), lift * Float(radius)), ao: ao) } }
}
extension CityRenderer {
    func civicLampCount(_ plot: CityPlot, _ sample: CityPalette.Sample, powered: Bool) -> Int {
        civicLighting(plot, .init(darkness: sample.night), powered: powered).lamps > 0 ? Civic.siloLanternMounts(plot.civicArchetype).count : 0 }
    func drawVoxelCivicMass(_ context: inout CityInk, _ plot: CityPlot, _ sample: CityPalette.Sample, shadow: Bool, index: Int, mass: BuildingPlan.Mass, look planned: BuildingPlan.Look,
                            accretion: AccretionWord = .zero) {
        let type = plot.civicArchetype, top: Int?
        if case let .scaffold(height) = mass.form { top = height } else { top = nil }
        let silo: Bool, wing: Int?
        switch mass.civicPart ?? Civic.untaggedPart(at: index, for: plot) {
        case .landmark(let group)?:
            return landmark(&context, plot, sample, group, shadow: shadow, cut: top)
        case .silo?:
            (silo, wing) = (true, nil)
        case .hall(let hall)?:
            guard type.halls.indices.contains(hall) else { return }
            (silo, wing) = (false, hall)
        case nil: return
        }
        let pivot = silo ? Civic.siloPivot(type) : Civic.hallPivot(type), powered = sitePose(for: plot).powered
        let at = IsoProjection.project(pivot.x, pivot.y), state = planned.state
        var look = Civic.Look(state: state, entrance: state.acceptsOccupants ? .open : .shut, ruin: planned.ruin, decay: planned.decay)
        look.foundry = Civic.Foundry(plot.node)
        let word = silo ? .zero : accretion, suffix = ".part.\(wing ?? type.halls.count)" + (top.map { ".cut.\($0)" } ?? "") + Civic.accretionSuffix(word) + (look.foundry?.key ?? "")
        let economy = power.economy(plot.id)
        let key = look.key(type, silo: silo) + suffix + economy.key
        func build() -> CityVoxelStack { .sculpt(silo ? Civic.silo(type, look: look) : Civic.hall(type, look: look, courtyardWing: wing, accretion: word)) { stack in
            stack.tenancy(economy)
            if let top { let span = Units.texels(max(plot.w, plot.d))
                stack.carve(x: -span, y: -span, z: top, w: span * 2, d: span * 2, h: Units.texels(type.maxHeight)) } } }
        if shadow { return drawVoxelShadow(context: &context, key: look.silhouetteKey(type, silo: silo) + suffix, at: at, modelKey: key, build: build) }
        let lighting = civicLighting(plot, .init(darkness: sample.night), powered: powered, look: look)
        let lights = Civic.siloLanternLights(type, from: pivot, power: lighting.lamps)
        drawVoxel(context: &context, key: key, at: at, extraLights: lights, nearbyLights: !silo, emission: lighting.mask, build: build) }
    /// Draws the cached hospital model at the site's building centre, turned to face its street. Lantern and canopy lights come from `gatherHospitalLights`.
    func drawHospital(_ context: inout CityInk, site: CityHospitalSite, look: CityVoxelCivic.HospitalLook, sample: CityPalette.Sample,
                      groundZ: CGFloat = 0, powered: Bool = true, load: Double = 0, shadow: Bool) {
        let c = site.buildingCenter, at = IsoProjection.project(c.x, c.y, groundZ)
        func build() -> CityVoxelStack { Civic.hospital(look) }
        if shadow {
            return drawVoxelShadow(context: &context, key: "hospital.shell.d\(look.door)", at: at, angle: site.angle,
                                   elevation: Units.texels(groundZ), modelKey: look.key, build: build)
        }
        drawVoxel(context: &context, key: look.key, at: at, angle: site.angle, surfaceZ: groundZ,
                  emission: Civic.hospitalEmission(night: sample.night, powered: powered), build: build)
        typealias H = Civic.Hospital
        let turns = (voxelFrame?.time ?? 0) * (0.5 + 1.5 * Curve.ss(0, 2, load))
        let spin = reduceMotion || !powered ? 0 : Int((turns.truncatingRemainder(dividingBy: 0.25) * 16).rounded(.down))
        let z = groundZ + Units.world(H.plantZ + H.plantHeight + 1)
        for x in H.plantX {
            let hub = CityVoxelStack.rotated(SIMD3(Float(x + 21), Float(H.plantY + 14), 0), angle: site.angle)
            let p = IsoProjection.project(c.x + CGFloat(hub.x) / Units.groundTexelsPerWorldUnit,
                                          c.y + CGFloat(hub.y) / Units.groundTexelsPerWorldUnit, z)
            drawVoxel(context: &context, key: "hospital.fan", at: p, angle: (site.angle + spin) & 15,
                      surfaceZ: z, nearbyLights: false, build: H.fan)
        }
    }
    private func civicLighting(_ plot: CityPlot, _ light: CityWindowLight, powered: Bool, look: Civic.Look? = nil) -> (mask: Mask, lamps: Float) {
        guard powered, !power.brownout(plot.id), !rebuilding(plot.id), !civicCollapsed(plot) else { return (.empty, 0) }
        let lamps = Civic.lanternPower * Float(light.amount)
        if let ruin = look.map(\.ruin) ?? ruinTier(for: plot) {
            let warning = ruin == .quarantined ? ruinWarning(for: plot) : 0
            return (.init(plan: nil, occupied: [], powered: warning > 0, light: light, material: .init(warning: warning)), lamps * Float(warning) / 8) }
        guard power.economy(plot.id).powered else { return (.empty, 0) }
        let state = look?.state ?? SiteState.buildingUse(plot), active = state.acceptsOccupants
        return (.init(plan: nil, powered: active, light: light, material: .init(running: state == .allocated)), active ? lamps : 0) }
    func gatherCivicLights(into field: CityVoxelFrame, plan: CityRenderPlan) {
        let light = CityWindowLight(darkness: field.sample.night)
        guard light.isOn else { return }
        let density = Float(Units.groundTexelsPerWorldUnit)
        for plot in plan.lightPlots where plot.isCivic { let pose = sitePose(for: plot)
            let economy = self.power.economy(plot.id)
            guard pose.powered, !economy.dark || ruinTier(for: plot) != nil else { continue }
            let load = Float(min(1, plot.facts.cpuFraction ?? 0))
            if economy.powered && !field.directives.shroud { let tap = pose.site.powerAnchor
                field.add(.world(SIMD3(Float(tap.x), Float(tap.y), Float(CanyonTerrain.waterZ + 0.12)), 0x54DCAB, 3.8, (0.35 + 0.54 * load) * Float(light.amount)))
                // A working machine lights the water beneath it, wider and brighter with every busy core.
                let r = pose.site.footprint, reach = Float(r.width + r.height) * 0.5
                field.add(.world(SIMD3(Float(r.maxX - 1), Float(r.maxY + 1), Float(CanyonTerrain.waterZ + 2.5)), 0x5FE8D0, reach * (0.55 + 0.45 * load), (plot.civicLandform.kind == .crag ? 0.5 : 1) * (0.20 + 0.55 * load) * Float(light.amount)))
                field.add(.world(SIMD3(Float(r.midX), Float(r.midY), Float(pose.deckZ + 7)), 0xFFC46B, reach * 0.8, (0.18 + 0.5 * load) * Float(light.amount))) }
            let (mask, power) = civicLighting(plot, light, powered: pose.powered)
            if power > 0, let share = economy.aperture, let rooms = buildingPlans[BuildingID(plotID: plot.id, slot: 0)] {
                var remaining = Float(share) * Float(rooms.apertures.count)
                for room in rooms.apertures {
                    guard remaining > 0 else { break }
                    let p = room.anchor
                    field.add(.world(SIMD3(Float(p.x), Float(p.y), Float(p.z)), mask.material.warm, 56 / density,
                               min(1, remaining) * 0.13 * Float(light.amount)))
                    remaining -= 1
                }
            }
            guard power > 0 else { continue }
            let pivot = Civic.siloPivot(plot.civicArchetype), base = SIMD3(Float(plot.x + pivot.x), Float(plot.y + pivot.y), Float(pose.deckZ)) * density
            for mount in Civic.siloLanternMounts(plot.civicArchetype) {
                let lamp = Civic.lamp(mount, at: base, power: power)
                let p = CGPoint(x: CGFloat(lamp.position.x / density), y: CGFloat(lamp.position.y / density))
                field.add(lamp.offset(SIMD3(0, 0, Float(pose.plane.height(p) - pose.deckZ) * density)))
            } } }
}
enum RuinTier: Int, Comparable, Sendable {
    case quarantined, abandoned, collapsed
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var dark: Bool { self >= .abandoned }
    static func tier(for plot: CityPlot) -> Self? { plot.facts.ruin }
    static func tier(for node: ClusterNode) -> Self? { SiteFacts.outage(for: node)?.tier }
}
extension StructuralDamage {
    static func collapsed(_ ruin: RuinTier?, _ wear: Wear, crashed: Bool = false, integrity: Float = 1) -> Bool {
        crashed || wear.shellLost || (ruin == .collapsed && integrity == 1) }
    func finish(_ stack: inout Voxels, wear: Wear, impacts: [Breach] = [], inventory: MasonryInventory? = nil, root: Pavilion.RoofSpan? = nil) {
        if wear >= 0.10 { breach(&stack, wear: wear, root: root) }
        for impact in impacts { breach(&stack, wear: wear, impact: impact, inventory: inventory, root: root) } }
    var ashMouth: Texel { .init(entrance ?? span.x + span.w / 2, span.maxY - 4, bottom + 14) }
    private func exposeRafters(_ s: inout Voxels, side: Bool, u: Int, rear: Int, z: Int, reach: Int, hot: Bool = false) {
        let dip = min(4, max(1, (z - bottom) / 5))
        for step in 0..<4 {
            let v = rear - 3 + (reach + 3) * step / 4, end = rear - 3 + (reach + 3) * (step + 1) / 4
            let p = span.course(!side, u + step / 2, v, max(2, 7 - step), end - v + 1), level = z - dip * step
            s.box(p.x, p.y, level, p.w, p.d, 6, hot ? 0x492923 : Ruins.burntTimber, material: .wood, ao: 31)
            if step == 3 { s.box(p.x, p.y, level + 2, p.w, p.d, 3, hot ? 0xBB4624 : Ruins.splinter, material: .wood, emission: hot ? 132 : 0) } } }
    /// Remove the *entire* window kit, punch back through the wall and reveal incandescent jambs.
    private func blowOutWindows(_ s: inout Voxels, _ inventory: MasonryInventory, at p: Texel, radius: Int, burn: Int) {
        for o in inventory.openings where abs(o.position.z - p.z) < radius {
            let a = o.position, u = o.side ? a.y : a.x, v = o.side ? a.x : a.y
            guard abs(u - (o.side ? p.y : p.x)) < radius, abs(v - (o.side ? p.x : p.y)) < radius else { continue }
            let face = VoxelSpan(!o.side, u - o.width / 2, v - 15), z = o.sill, w = o.width, h = o.height
            let hole = face.rect(0, width: w, depth: 36)
            carve(&s, hole.x, hole.y, z, hole.w, hole.d, h, soot: 4)
            face.lay(&s, 0, z, w, h, 2, .init(burn == 0 ? Ruins.char : 0x9D3017, .matte, UInt8(142 * burn / 3)))
            face.lay(&s, 0, z, w, 4, 4, .init(burn == 0 ? Ruins.char : Ruins.emberCore, .matte, UInt8(232 * burn / 3))) } }
    static func breachKey(_ breaches: [Breach]) -> String {
        breaches.reduce(into: "") { key, b in key += ":b\(b.texel.x),\(b.texel.y),\(b.texel.z),\(b.radius),\(b.burn >> 6)" } }
    func breach(_ s: inout Voxels, wear: Wear, impact: Breach? = nil, inventory: MasonryInventory? = nil, root: Pavilion.RoofSpan? = nil) {
        let strike = impact.map { Texel(Int($0.texel.x), Int($0.texel.y), Int($0.texel.z)) }, burn = impact.map { Int($0.burn >> 6) } ?? 0
        let blasted = strike != nil, erosion: Float = blasted ? 1 : Curve.ss(0.10, 0.40, wear), wall = root ?? span
        let side = strike.map { span.maxX - $0.x < span.maxY - $0.y } ?? false
        let length = side ? span.d : span.w, depth = side ? span.w : span.d, height = max(12, span.z - bottom)
        let center = strike.map { span.along($0, side: side) } ?? length * (43 + noise(7) % 19) / 100
        let radius = max(9, min(length / 2, impact.map { Int($0.radius) } ?? Int(Float(length) * (0.10 + 0.13 * erosion))))
        let mid = min(length - radius / 2, max(radius / 2, center))
        // Weathered breaches open from nothing: notch drop, recess and jitter all scale with `erosion` (blasts keep erosion 1).
        let fall = Int(Float(min(height / 2, max(24, height / 4))) * erosion), hitZ = min(span.z, strike?.z ?? span.z), top = Int(s.heightRange.upperBound) + 1
        if let strike, let inventory { blowOutWindows(&s, inventory, at: strike, radius: radius + 24, burn: burn) }
        if blasted {
            // Flash-char the exposed shell beyond the lip, including roof trim and glazing.
            let collar = span.course(!side, mid - radius - 10, depth / 5, 2 * radius + 20, depth + 32)
            s.carve(x: collar.x, y: collar.y, z: hitZ - fall, w: collar.w, d: collar.d, h: top - hitZ + fall, char: Ruins.char) }
        // Excavate, temper the surviving rock, then add debris without singeing the new joists.
        let count = 5 + Int(8 * erosion), passes = blasted ? 3 : 2
        for pass in 0..<passes { for i in 0..<count {
            let a = mid - radius + 2 * radius * i / count, b = mid - radius + 2 * radius * (i + 1) / count
            let n = noise(i), edge = abs(2 * i + 1 - count), bowl = 100 - edge * edge * 80 / (count * count)
            let recess = depth * (blasted ? 79 : Int(60 * erosion)) / 100, jitter = blasted ? n % 20 : Int(Float(n % 9) * erosion)
            let rear = max(4, depth - recess * bowl / 100 - jitter)
            let shoulder = (span.z - hitZ) * (100 - bowl) / 100
            let z = max(bottom + 6, hitZ + shoulder - fall * bowl / 100 + n % max(3, fall / 4))
            if pass == 0 { let cut = span.course(!side, a, rear, b - a, depth + 36 - rear)
                carve(&s, cut.x, cut.y, z, cut.w, cut.d, top - z, soot: blasted ? 6 : 2)
                continue }
            if pass < passes - 1 {
                for j in 0..<3 { let chip = noise(i * 19 + j), level = z + (top - z) * j / 3
                    let seam = span.course(!side, a + chip % max(1, (b - a) / 2), rear - 6 - chip % 3, max(3, (b - a) * (3 + chip % 5) / 8), 9 + chip % 4)
                    s.carve(x: seam.x, y: seam.y, z: level, w: seam.w, d: seam.d, h: max(3, (top - z) * (2 + chip % 4) / 16),
                            char: burn == 0 ? Ruins.char : chip % 3 == 0 ? Ruins.ember : 0xA94324, glow: UInt8((chip % 3 == 0 ? 172 : 97) * burn / 3)) }
                continue }
            let floor = span.course(!side, a, rear, b - a, depth - rear)
            s.box(floor.x, floor.y, z - 2, floor.w, floor.d, 3, n % 2 == 0 ? Ruins.char : blasted ? 0x774333 : 0x514346, material: .stone, ao: 41)
            if blasted { for j in 0..<3 {
                let chip = noise(i * 19 + j), glow = chip % 3 == 0 ? UInt8(241 * burn / 3) : 0
                let brick = span.course(!side, a + chip % max(1, b - a), rear + chip % max(1, depth - rear - 4), 5 + chip % 8, 5 + chip % 7)
                s.box(brick.x, brick.y, z + 1, brick.w, brick.d, 2 + chip % 10, glow == 0 ? Ruins.char : Ruins.emberCore, material: .slate, emission: glow) } }
            if erosion > 0.35 && i % 3 == 1 { let reach = max(5, (depth - rear) * (3 + n % 5) / 10)
                exposeRafters(&s, side: side, u: a, rear: rear, z: z + max(8, (span.z - z) * (blasted ? 3 : 2) / 4), reach: reach, hot: burn > 0) } } }
        if !blasted {
            Ruins.tuft(&s, x: wall.x + wall.w / 4, y: wall.maxY + 3, z: bottom, size: 8)
            if erosion == 0 { return }
            for side in [false, true] { for root in [14, 73] {
                for z in stride(from: bottom, to: bottom + Int(Float(wall.z - bottom) * erosion) * (root == 14 ? 7 : 9) / 10, by: 6) {
                    let p = wall.facade(side, along: (side ? wall.d : wall.w) * root / 100 + noise(z) % 6, out: -3, width: 8 + z % 4, depth: 8)
                    s.paint(p.x, p.y, z, p.w, p.d, 8, .leaf(z.isMultiple(of: 12) ? 0x829A53 : Ruins.leaf)) } } } }
        let p = wall.point(side, mid, bottom, out: 6)
        Self.scatterRubble(&s, x: p.x, y: p.y, z: bottom, width: side ? 25 : radius, depth: side ? radius : 25, rise: 14, seed: seed, hot: burn > 0) }
    // Back, left, front, right. Zero is a missing section, including the near corner.
    private static let fractures = [[14, 37, 53, 86, 57, 29, 0, 0, 20, 11],
                                    [11, 10, 0, 0, 19, 48, 30, 15, 0, 0], [31, 19, 0, 6, 0, 0, 11, 17, 0, 0],
                                    [16, 27, 51, 33, 0, 0, 12, 0, 0, 0]]
    static func cutHeight(height: Int, integrity: Float, seed: UInt32, u: Float, storey: Int) -> Int {
        let h = Float(height) * (0.25 + 0.75 * Curve.ss(-0.2, 0.15, integrity))
        let phase = u * 4, edge = (Int(phase) + Int(seed & 3)) & 3
        let slot = (phase - floor(phase)) * 9, i = Int(slot), f = slot - Float(i)
        let row = fractures[edge], v = (Float(row[i]) * (1 - f) + Float(row[min(9, i + 1)]) * f) / 86
        let cut = Int(h * (1 - 0.55 * Curve.ss(0.45, -0.1, integrity) * v))
        let terrace = Curve.ss(0.45, 0.15, integrity) * Curve.ss(0.5, 0.75, v)
        return cut - Int((Float(cut % storey) * terrace).rounded()) }
    func collapse(_ stack: inout Voxels, wear: Wear, cold: Bool = false, round: Bool = false) {
        let x = span.x, y = span.y, w = span.w, d = span.d, h = max(16, span.z - bottom), t = min(15, max(5, min(w, d) / 12))
        if wear.footingsOnly {
            if round { Ruins.siloFootings(&stack, radius: w / 2, x: 0, y: 0, unit: 3, seed: seed) }
            else { Ruins.footings(&stack, x: x, y: y, w: w, d: d, z: bottom, unit: 3, seed: seed) }
            return }
        let floor = bottom + 3, shade: UInt32 = cold ? 0x33343C : 0x51403D
        func rise(_ edge: Int, _ slot: Int) -> Int { let peak = Self.fractures[edge][slot]
            return peak == 0 ? 0 : max(4, h * (peak + noise(edge * 19 + slot) % 9 - Ruins.wallLoss(wear)) / 100) }
        if round {
            Voxels.roundRows(w / 2, step: 3) { v, r in
                let band = min(9, (v + w / 2) * 10 / w), lip = min(r, t)
                stack.box(-r, v, bottom, 2 * r, 3, 3, 0x5E5851, material: .stone)
                stack.box(-r, v, bottom, lip, 3, rise(0, band), shade, material: .stone)
                stack.box(r - lip, v, bottom, lip, 3, rise(3, band), shade, material: .stone) }
        } else {
            for edge in 0..<4 {
                let alongX = edge.isMultiple(of: 2), inset = alongX ? 0 : t, length = (alongX ? w : d) - 2 * inset
                let outer = edge >= 2 ? (alongX ? d : w) - t : 0
                func boundary(_ i: Int) -> Int { inset + length * (i * 10 + (i == 0 || i == 10 ? 0 : noise(77 + edge * 13 + i) % 5 - 2)) / 100 }
                for i in 0..<10 {
                    let height = rise(edge, i), base = boundary(i), run = boundary(i + 1) - base, n = noise(edge * 33 + i)
                    guard height > 0, run > 1 else { continue }
                    let p = span.course(alongX, base, outer, run, t)
                    stack.box(p.x, p.y, bottom, p.w, p.d, height - 2, shade, material: .stone, ao: 28)
                    let tooth = span.course(alongX, base + n % 2, outer + 1, max(1, run * (67 + n % 28) / 100), t - 2)
                    stack.box(tooth.x, tooth.y, bottom + height - 3, tooth.w, tooth.d, 3 + n % 4, n % 3 == 0 ? 0xA2866D : 0x80706A, material: .stone)
                    if height > h / 3 {
                        let face = span.course(alongX, base + n % 3, outer + t - 1, max(1, run - 4), 2)
                        for level in stride(from: 8 + n % 5, to: height - 5, by: 15) {
                            stack.box(face.x, face.y, bottom + level, face.w, face.d, 2, cold ? 0x635D5C : 0x715449, material: .stone) } }
                    if edge == 0 && (i == 2 || i == 3 || i == 8) && height > 12 {
                        exposeRafters(&stack, side: false, u: base + run / 3, rear: t, z: bottom + height - 9, reach: d * (24 + n % 27) / 100) } } }
            // Plates buckle toward the opening; the lowered basin holds water rather than moss.
            for row in 0..<7 { let v = y + d * row / 7, back = y + d * (row + 1) / 7
                MasonryGrammar.bond(0, w, max(10, w / 9), phase: (row & 1) * (w / 18)) { u, run, k in
                    let n = noise(row * 23 + k), wet = cold && row > 1 && abs(2 * u + run - w) < w * (row + 2) / 13
                    if !wet && (u == 0 || u + run == w || row == 6) && n % 3 == 0 { return }
                    let ink: Voxels.Paint = wet ? .glass(n % 4 == 0 ? 0x547B77 : 0x416766) : (Float(n % 7) < Curve.ss(0.20, 0.55, wear) * 2 ? .leaf(CityGround.greens[0]) : .stone(n % 2 == 0 ? 0x696057 : 0x4D4847))
                    stack.paint(x + u, v, bottom, run - (wet ? 0 : 1), back - v - (wet ? 0 : 1), wet ? 2 : 3 + n % 4, ink)
                    if wet && n % 4 == 1 { stack.paint(x + u + run / 4, v + (back - v) / 2, floor - 1, max(2, run / 2), 2, 1, .glass(0x73988C)) } } }
            for lane in 0..<4 {
                let n = noise(300 + lane), u = x + w * (lane % 2 == 0 ? 14 + n % 13 : 66 + n % 16) / 100
                let v = y + d * (lane < 2 ? 16 + n % 14 : 57 + n % 19) / 100, spread = min(w, d) / 5
                Self.scatterRubble(&stack, x: u, y: v, z: floor, width: spread, depth: spread, rise: min(22, h / 9), seed: UInt32(n), hot: false)
                if wear > 0.20 { Ruins.sapling(&stack, x: u, y: v, z: floor, size: max(1, Int(Float(min(28, h / 7 + 9)) * Curve.ss(0.20, 0.55, wear)))) } }
            Self.scatterRubble(&stack, x: span.maxX - 7, y: y + d / 2, z: bottom, width: min(25, w / 3), depth: min(48, d / 4), rise: min(16, h / 7), seed: seed ^ 0x9E37_79B9, hot: false)
        }
        Self.scatterRubble(&stack, x: ashMouth.x + w / 12, y: span.maxY - 3, z: bottom, width: min(62, w / 2), depth: min(36, d / 3), rise: min(19, h / 5), seed: seed, hot: !cold && wear < 0.10) }
    static func scatterRubble(_ s: inout Voxels, x: Int, y: Int, z: Int, width: Int, depth: Int, rise: Int, seed: UInt32, hot: Bool) {
        let w = max(8, width), d = max(8, depth)
        for i in 0..<21 { let n = Int((seed &+ UInt32(i) &* 0x9e3779b9) >> 6), u = x + n % w - w / 2, v = y + (n / 31) % d - d / 2
            let h = 4 + n % max(1, rise), a = 5 + n % 13, b = 4 + (n / 11) % 11
            s.box(u - a / 2, v - b / 2, z, a, b, h, i % 4 == 0 ? Ruins.burntTimber : i % 3 == 0 ? 0x70554C : 0x887363, material: i % 4 == 0 ? .wood : .stone, ao: 38)
            s.paint(u - 2, v - 2, z + h, 5, 5, 2, i % 3 == 0 ? .metal(Ruins.ironFlange) : .stone(0xA58A72))
            if hot && i % 3 != 0 { s.box(u - 1, v - 1, z + h + 2, 4, 4, 3, i % 2 == 0 ? Ruins.ember : Ruins.emberCore, emission: 212) } } }
}
enum CityVoxelRuins {
    static let cavity: UInt32 = 0x282e39, splinter: UInt32 = 0x856447, amberCloth: UInt32 = 0xF4B733, leaf: UInt32 = 0x4b694a
    private static let serviceBox: [Voxels.Course] = [.init(0, 26, 24, 6, 0x464858, .metal), .init(6, 18, 16, 14, 0xF59B35, .glass, emission: 170),.init(20, 20, 18, 3, 0x645D59, .metal)]
    static func serviceBeacon(arc: Bool) -> CityVoxelStack { .sculpt { stack in
        stack.courses(serviceBox)
        guard arc else { return }
        for sign in [-1, 1] { for (i, run) in [6, 6, 18, 18, 30, 30].enumerated() { stack.paint(sign * run - 4, -2, 23 + 5 * i, 9, 5, 6, .glass(0xFFF1B0, 255)) } } } }
    static func apron(of plot: CityPlot) -> CGRect { CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d).insetBy(dx: -3.5, dy: -3.5) }
    private static let barricadeObstacles: Set<WorldSpace.Statics.Tag> = [.road, .avenue, .river, .bridge, .parkingLot, .parkingDriveway, .plot, .building, .shop,
        .tree, .lamp, .intersection, .prop, .parkedCar, .fixture]
    static func barricadeAnchor(for plot: CityPlot, occupancy: WorldSpace.Statics) -> CGPoint? {
        let midX = plot.x + plot.w / 2, half = Units.world(Prop.barricadeLength / 2), back = Units.world(Prop.barricadeDepth / 2)
        let right = Units.world(Prop.barricadeConeX + 6), front = max(back, Units.world(Prop.barricadeConeY + 6)), width = half + right, y = plot.y + plot.d + back + 0.06
        for index in 0..<7 {
            let offset = CGFloat((index + 1) / 2) * (width + 0.04) * (index.isMultiple(of: 2) ? 1 : -1), x = midX + offset
            guard x - half > plot.x, x + right < plot.x + plot.w else { continue }
            let extent = CGRect(x: x - half, y: y - back, width: width, height: back + front)
            if occupancy.isClear(rect: extent, blockedBy: barricadeObstacles) { return CGPoint(x: x, y: y) } }
        return nil }
    static let char: UInt32 = 0x342D2F, burntTimber: UInt32 = 0x614034, ironFlange: UInt32 = 0x976049, ember: UInt32 = 0xEA5D2D, emberCore: UInt32 = 0xFFAD55
    /// Stepped crack down the stack; `wear` grows it one 3-texel step at a time from decay 0.10 (default: fully cracked).
    static func crackChimney(_ stack: inout CityVoxelStack, x: Int, y: Int, w: Int, d: Int, top: Int, wear: Wear = 1) {
        let step = max(2, w / 8), steps = Int((4 * Curve.ss(0.10, 0.40, wear)).rounded(.up))
        for index in 0..<steps { stack.carve(x: x + w * 2 / 3 - index * step, y: y + d - max(3, d / 3), z: top - 4 - 3 * index, w: step + (index == 0 ? 4 : 2), d: d / 2 + 4, h: index == 0 ? 6 : 4) }
    }
    private static func scatter(_ seed: UInt32, _ index: Int) -> UInt32 { seed &+ UInt32(index) &* 0x9e37_79b9 }
    static func footings(_ stack: inout CityVoxelStack, x: Int, y: Int, w: Int, d: Int, z: Int, unit: Int, seed: UInt32) {
        guard w >= 8 * unit, d >= 8 * unit else { return }
        for edge in 0..<4 {
            let alongX = edge.isMultiple(of: 2), length = alongX ? w : d, pieces = min(10, max(3, length / (11 * unit)))
            for piece in 0..<pieces { let roll = scatter(seed, edge * 23 + piece)
                guard (roll >> 20) % 7 < 3 else { continue }
                let start = length * piece / pieces + unit, run = max(2 * unit, (length / pieces) * (50 + Int((roll >> 11) % 36)) / 100)
                let breadth = 2 * unit, px = x + (alongX ? start : edge == 1 ? 0 : w - breadth), py = y + (alongX ? (edge == 0 ? 0 : d - breadth) : start), h = unit * (1 + Int((roll >> 28) % 3))
                stack.box(px, py, z, alongX ? run : breadth, alongX ? breadth : run, h, piece.isMultiple(of: 2) ? 0x817D6C : 0x9A927B, material: .stone, ao: 28)
                stack.paint(px, py, z, alongX ? run / 2 : breadth, alongX ? breadth : run / 2, h + unit, .leaf(0x758052)) } } }
    static func tuft(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, size: Int) {
        stack.place((x - size / 2, y - size / 3, z, size, max(2, size * 2 / 3), 2, .leaf(leaf)), (x, y, z + 1, 2, 2, size, .leaf(0x819958)), (x - 2, y + 1, z + 1, 2, 2, max(2, size * 2 / 3), .leaf(0x6F874B)))
    }
    static func sapling(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, size h: Int) {
        let a = max(2, h / 4)
        stack.place((x, y, z, max(1, h / 9), max(1, h / 9), h, .timber(0x716147)), (x - a, y - a / 2, z + h / 2, 2 * a + 1, a + 1, a, .leaf(0x576F42)),
                    (x - a / 2, y - a, z + 2 * h / 3, a + 1, 2 * a + 1, a, .leaf(0x748B4E)), (x - a / 2, y - a / 2, z + h - a / 2, a + 1, a + 1, a, .leaf(0x92A75E))) }
    static let wallVariants = 8
    /// A concrete frame outlives its brick infill. One coherent breach takes whole bays;
    /// the rest of the wall keeps its piers, floor bands and empty window openings.
    static func wall(_ box: CityWorldBox, cold: Bool, variant: Int = 0) -> CityVoxelStack { .sculpt { stack in
        let w = Units.texels(box.maxX - box.minX), d = Units.texels(box.maxY - box.minY), h = Units.texels(box.maxZ - box.minZ)
        let alongX = w >= d, length = max(w, d), depth = min(w, d), face = VoxelSpan(alongX, 0, 0)
        guard length > 0, depth > 0, h > 0 else { return }
        let concrete: UInt32 = cold ? 0xA9A49B : 0x77696A, band: UInt32 = cold ? 0x8E8A84 : 0x655A5B
        let brick: UInt32 = cold ? 0x7D5E54 : 0x553F3E, brickPale: UInt32 = cold ? 0x937467 : 0x6A4E49
        let seed = UInt32(truncatingIfNeeded: variant &* 7919 &+ length &* 31), pier = 8, storey = CityScale.storeyTexels
        let bays = max(1, Int((Double(length) / 42).rounded())), centre = Double(scatter(seed, 1) >> 8 & 255) / 255
        let reach = 0.26 + 0.26 * Double(scatter(seed, 2) >> 8 & 255) / 255
        func edge(_ bay: Int) -> Int { length * bay / bays }
        // Fraction of the wall still standing over a bay: whole outside the breach, one stepped slope into it.
        func standing(_ bay: Double) -> Double {
            let distance = abs(bay / Double(bays) - (0.12 + 0.76 * centre)) / reach
            return bays < 3 ? 0.5 + 0.5 * min(1, distance) : 0.10 + 0.90 * min(1, distance * distance) }
        func course(_ height: Double) -> Int { max(6, Int(height / 6) * 6) }
        for bay in 0..<bays {
            let from = edge(bay), to = edge(bay + 1), inner = from + pier, clear = to - inner
            let top = min(h, course(Double(h) * standing(Double(bay) + 0.5)))
            guard clear > 0 else { face.lay(&stack, from, 0, to - from, top, depth, .stone(concrete), ao: 24); continue }
            for floor in 0...(top / storey) { let z = floor * storey, limit = min(top, z + storey)
                guard limit > z else { continue }
                let sill = min(limit, z + 17), head = min(limit, z + 45), n = Int(scatter(seed, bay * 17 + floor) >> 9)
                // Brick spandrel, in broken courses.
                face.lay(&stack, inner, z, clear, sill - z, depth, .stone(brick), ao: 30)
                for (i, course) in stride(from: z + 1, to: sill, by: 5).enumerated() {
                    let offset = (i & 1) * 5
                    face.lay(&stack, inner + offset, course, max(1, clear - offset - n % 6), min(4, sill - course), depth, .stone(brickPale), ao: 12) }
                if head > sill {
                    // The opening is a dark recess behind the frame, not a painted square.
                    if n % 5 != 0 { face.lay(&stack, inner, sill, clear, head - sill, max(1, depth - 5), .init(cavity, .matte), ao: 96) }
                    if clear > 14, n % 3 != 0 { face.lay(&stack, inner + clear / 2 - 1, sill, 2, head - sill, max(1, depth - 3), .metal(ironFlange)) } }
                if limit > head { face.lay(&stack, inner, head, clear, limit - head, depth, .stone(brick), ao: 22) }
                if z > 0 { face.lay(&stack, from, z - 5, to - from, 9, depth, .stone(band), ao: 4) } }
            // One to three loose courses on the broken edge.
            let chips = Int(scatter(seed, bay + 91) >> 10)
            if top < h || chips % 3 == 0 {
                let run = max(4, clear * (3 + chips % 4) / 8)
                face.lay(&stack, inner + chips % max(1, clear - run + 1), top, run, min(6 + chips % 3 * 5, max(1, h - top + 6)), depth, .stone(brickPale), ao: 10) } }
        for joint in 0...bays {
            let u = min(length - pier, max(0, joint == bays ? length - pier : edge(joint))), neighbour = max(standing(Double(joint) - 0.5), standing(Double(joint) + 0.5))
            guard u >= 0 else { continue }
            let tall = joint == 0 || joint == bays ? h : min(h, course(Double(h) * neighbour) + 12)
            face.lay(&stack, u, 0, min(pier, length), tall, depth, .stone(concrete), ao: 6)
            if tall < h { face.lay(&stack, u + 1, tall, 1, min(8, h - tall), 1, .metal(ironFlange)) } }
        // The masonry that left the breach lies at its foot.
        let foot = Int(Double(length) * (0.12 + 0.76 * centre)), spread = max(12, Int(Double(length) * reach))
        for i in 0..<9 { let n = Int(scatter(seed, i + 40) >> 7), run = 5 + n % 11, u = foot + n % spread - spread / 2, rise = 3 + n / 13 % 9
            guard u >= 0, u + run <= length else { continue }
            face.lay(&stack, u, 0, run, rise, 4 + n % 6, .stone(i % 3 == 0 ? concrete : i % 3 == 1 ? brick : brickPale), out: depth, ao: 34) } } }
    static func floor(_ rect: CGRect, seed: UInt32) -> CityVoxelStack { .sculpt { stack in
        let w = Units.texels(rect.width), d = Units.texels(rect.height)
        stack.box(0, 0, 0, w, d, 1, 0x4C4A4A, material: .stone, ao: 60)
        for row in 0..<5 { let y = d * row / 5, depth = max(1, d * (row + 1) / 5 - y - 2)
            MasonryGrammar.bond(0, w, max(10, w / 8), phase: (row & 1) * 7) { x, run, i in
                let n = scatter(seed, row * 29 + i) >> 8
                guard n % 5 > 0 else { return }
                stack.box(x, y, 0, run - 1, depth, 1 + Int(n % 3), n % 2 == 0 ? 0x6A625C : 0x555051, material: .stone, ao: 38) } }
        for (x, y) in [(w / 4, d / 3), (w * 4 / 5, d / 2), (w / 2, d / 7)] {
            stack.box(x - w / 9, y - d / 9, 2, w / 5, d / 5, 1, char, material: .slate)
            StructuralDamage.scatterRubble(&stack, x: x, y: y, z: 2, width: w / 5, depth: d / 4, rise: 9, seed: seed &+ UInt32(x), hot: false) } } }
    fileprivate static func wallLoss(_ wear: Wear) -> Int { Int((52 * Curve.ss(0.20, 0.72, wear)).rounded()) }
    static func shellTop(bottom: Int, eave: Int, wear: Wear) -> Int {
        let height = max(16, eave - bottom)
        return bottom + max(18, height * (94 - wallLoss(wear)) / 100 + 3) }
    static func fallout(seed: UInt32, side: Bool, drop: Int, scale: Int) -> CityVoxelStack { .sculpt { stack in
        func fan(_ u: Int, _ v: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ hash: UInt32) {
            let r = VoxelSpan(!side, u, v).rect(0, width: w, depth: d)
            StructuralDamage.scatterRubble(&stack, x: r.x, y: r.y, z: z, width: r.w, depth: r.d, rise: h, seed: hash, hot: true) }
        fan(0, -max(8, scale / 2), 0, scale * 2, scale, scale * 55 / 100, seed)
        if drop > 0 { fan(scale / 3, max(4, scale / 5), -drop, scale, scale / 2, scale / 3, seed ^ 0xBB67_AE85) }
    } }
    static func siloFootings(_ stack: inout CityVoxelStack, radius: Int, x: Int, y: Int, unit: Int, seed: UInt32) {
        for index in 0..<16 { let roll = scatter(seed, index)
            guard (roll >> 20) % 7 < 4 else { continue }
            let angle = Double(index) * .pi / 8, r = Double(radius - unit), px = x + Int((cos(angle) * r).rounded()) - unit
            let py = y + Int((sin(angle) * r).rounded()) - unit, h = unit * (1 + Int((roll >> 28) % 3))
            stack.place((px, py, 0, 3 * unit, 3 * unit, h, .stone(0x8B8470)), (px + unit, py, 0, 2 * unit, 2 * unit, h + unit, .leaf(0x758052))) } }
    private struct Relief { let face: VoxelSpan, z, limit, scale: Int
        func paint(_ stack: inout CityVoxelStack, _ u: Int, _ v: Int, _ w: Int, _ h: Int, _ offset: Int, _ depth: Int, _ color: UInt32, _ material: CityVoxelMaterial, ao: UInt8 = 0) {
            let out = offset * limit / scale, thickness = min(limit - out, max(1, depth * limit / scale))
            face.lay(&stack, u, z + v, w, h, thickness, .init(color, material), out: out, ao: ao) } }
    static func window(_ stack: inout CityVoxelStack, span: CityVoxelBuildings.RoofSpan, side: Bool, x: Int, z: Int, width: Int, height: Int, sequence: Int, relief: Int = 10) {
        guard width >= 3, height >= 4 else { return }
        let patch = Relief(face: span.voxelFace(side, x), z: z, limit: relief, scale: 10)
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
        let patch = Relief(face: span.voxelFace(side, 0), z: 0, limit: relief, scale: 14), width = tier == .abandoned ? 3 : 1, steps = min(10, max(3, height / (tier == .quarantined ? 20 : 7)))
        let jump = min(7, max(2, length / (steps + 4))), root = length * (side ? 58 : 73) / 100, originZ = span.z - min(9, height / 3), extent = height * (tier == .abandoned ? 3 : 1) / 5
        let pigment: UInt32 = tier == .quarantined ? 0x6C625C : cavity
        var previous = root + jump
        for step in 0..<steps {
            let z = originZ - extent * step / steps, foot = originZ - extent * (step + 1) / steps, x = max(0, root - step * jump / 2 + (step.isMultiple(of: 3) ? jump : -jump / 2))
            patch.paint(&stack, min(x, previous), z - width + 1, abs(x - previous) + width, width, 6, 2, pigment, .stone)
            patch.paint(&stack, x, foot, width, z - foot + 1, 6, 2, pigment, .stone)
            if tier.dark && step % 3 == 1 { let tip = max(0, x - jump)
                patch.paint(&stack, tip, foot, x - tip + 2, width, 6, 2, 0x51474b, .stone) }
            previous = x }
        guard tier.dark else { return }
        let vine = min(length - 9, max(4, length * (side ? 24 : 13) / 100)), clusters = min(14, max(2, height / 7))
        for step in 0..<clusters {
            let sway = Int((seed >> (step % 5 * 5)) % 7) - 3, z = bottom + step * 5, x = max(0, min(length - 9, vine + sway + step / 3))
            patch.paint(&stack, x + 2, z, 3, 7, 7, 3, 0x3d523b, .foliage)
            if step % 3 != 1 { patch.paint(&stack, x, z + 2, 9 - step % 4, 5, 8, 5, step.isMultiple(of: 3) ? leaf : 0x648052, .foliage) } } }
    static func ribbon(phase: Int) -> CityVoxelStack { .sculpt { stack in
        stack.paint(-6, -3, -2, 12, 6, 3, .timber(splinter))
        for fold in 0..<6 { let sway = [0, 1, 0, -1][(phase + fold / 2) & 3] * fold / 2
            stack.paint(-5 + sway, 2 + abs(sway), -5 * (fold + 1), 10 - fold, 3, 5, Voxels.Paint(fold % 3 == 1 ? 0xB17B39 : amberCloth)) }
        stack.paint(0, 3, -33, 2, 2, 3, Voxels.Paint(amberCloth))
    } }
    static func rubbleChip(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, seed: UInt32) {
        let w = 6 + Int(seed % 6)
        stack.box(x, y, z, w, 5, 3, 0x70635C, material: .stone, ao: 35)
        stack.paint(x + 1, y + 1, z + 3, w - 3, 3, 2, .stone(0xA29A85)) } }
// One-line doors to the private mason for CityEngineFeed.
extension CityVoxelCivic {
    static func works(_ form: CivicLandform, _ group: CivicLandform.Group, fill: Int, heat: Int, cut: Int?) -> CityVoxelStack { Mason.works(form, group, fill: fill, heat: heat, cut: cut) }
    static func signal(_ kind: CivicLandform.Kind, _ color: UInt32, _ glow: UInt8, towers: Int, bands: Int) -> CityVoxelStack { Mason.signal(kind, color, glow, towers: towers, bands: bands) }
}
extension CityRenderer { func engineCivicMask(_ p: CityPlot, night: Double, powered: Bool, look: CityVoxelCivic.Look? = nil) -> RoomEmissionMask { civicLighting(p, .init(darkness: night), powered: powered, look: look).mask } }
