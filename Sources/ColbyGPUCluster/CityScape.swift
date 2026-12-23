import CoreGraphics
import SwiftUI
struct Tier: Sendable, Equatable { let f0, f1, inset: CGFloat }
struct Tree: Sendable, Equatable { static let plotSizes: ClosedRange<CGFloat> = 0.22...0.46, woodlandSizes: ClosedRange<CGFloat> = 2.7...4.4
    static let landmarkSize: CGFloat = 22
    let x, y, size: CGFloat
    fileprivate(set) var revealStage: Int
    private let naturalSpeciesKey: Int, canBloom: Bool
    /// Which of a species' growth forms stands here, 0...2. The oldest is the rarest.
    let form: Int
    init(x: CGFloat, y: CGFloat, size: CGFloat, revealStage: Int = 0, prefersPine: Bool = false) {
        (self.x, self.y, self.size, self.revealStage) = (x, y, size, revealStage)
        let roll = Int(UInt(bitPattern: cityStableByteHash("\(x)-\(y)-species")) % 100)
        (naturalSpeciesKey, form) = (prefersPine ? 0 : roll % 20, roll / 20 / 2)
        canBloom = !prefersPine && size < 4 && UInt(bitPattern: cityStableByteHash("\(x)-\(y)-blossom")) % 4 == 0 }
    var isGiant: Bool { size >= 10 }
    func speciesKey(lollipop: Bool) -> Int { lollipop ? 19 : naturalSpeciesKey }
    func isBlooming(speciesKey: Int) -> Bool { speciesKey > 10 && canBloom }
    var standardHeightTexels: Int {
        let woodland = size >= Self.woodlandSizes.lowerBound, sizes = woodland ? Self.woodlandSizes : Self.plotSizes
        let heights = woodland ? CityScale.woodlandTreeHeightTexels : CityScale.plotTreeHeightTexels
        let tier = 3 * (size - sizes.lowerBound) / (sizes.upperBound - sizes.lowerBound)
        return tier < 1 ? heights.lowerBound : tier >= 2 ? heights.upperBound : (heights.lowerBound + heights.upperBound) / 2 } }
enum RoofFixture: Sendable, Equatable { case acUnit(dx: CGFloat, dy: CGFloat), antennaMast(height: CGFloat)
    case smokestack(dx: CGFloat, dy: CGFloat), radarDish(dx: CGFloat, dy: CGFloat) }
struct BuildingSpec: Sendable, Equatable { let ox, oy, bw, bd: CGFloat, crackSeed: Bool, facade: RGB, tiers: [Tier]
    private(set) var h: CGFloat
    fileprivate(set) var fixtures: [RoofFixture]
    init(ox: CGFloat, oy: CGFloat, bw: CGFloat, bd: CGFloat, h: CGFloat, crackSeed: Bool, facade: RGB,
         tiers: [Tier] = [.init(f0: 0, f1: 1, inset: 0)], fixtures: [RoofFixture] = []) {
        (self.ox, self.oy, self.bw, self.bd, self.h) = (ox, oy, bw, bd, h)
        (self.crackSeed, self.facade, self.tiers) = (crackSeed, facade, tiers)
        self.fixtures = fixtures }
    func footprint(at origin: CGPoint) -> CGRect { CGRect(x: origin.x + ox, y: origin.y + oy, width: bw, height: bd) }
    func withHeight(_ scale: CGFloat) -> Self { var building = self
        building.h *= scale
        return building } }
extension ClusterNode {
    /// Slurm blocks new allocations on reserved hosts, even when existing jobs are healthy.
    // Scheduler flags such as IDLE+DRAIN survive a normalized idle display status.
    var cityOutage: Bool { RuinTier.tier(for: self) != nil || status == .drain && !plannedMaintenance }
}
enum ShopKind: CaseIterable, Sendable, Equatable { case cafe, market, bakery, records, arcade }
struct ShopSpec: Sendable, Equatable { let kind: ShopKind, x, y: CGFloat, facingX: Bool, accent: Int }
struct CityPlaza: Sendable, Equatable { let blockID: String, x, y: CGFloat
    static var fountainRadius: CGFloat { CityScale.Prop.fountain.width / 2 }
    static var cartRadius: CGFloat { CityScale.Prop.cart.width / 2 }
    let cart: CGPoint }
/// One immutable local-space plate shared by terrain, navigation and the voxel baker.
/// The decorative skirt isn't part of the polygon and can never support a walker.
final class CivicLandform: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case atoll, cascade, bastion, survey, pier, mesa, crag
        init(_ cpu: CPUHardware?) {
            guard let cpu else { self = .survey; return }
            if cpu.vendor == "AuthenticAMD" { self = .bastion; return }
            guard cpu.vendor == "GenuineIntel" else { self = .survey; return }
            let era = cpu.microarchitecture
            if era.hasPrefix("Emerald") { self = cpu.physicalCores >= 32 ? .atoll : .pier }
            else if era.hasPrefix("Cascade") { self = .cascade }
            else if era.hasPrefix("Skylake") { self = .crag }
            else if era.hasPrefix("Broadwell") { self = .mesa }
            else { self = .survey }
        }
        var skirt: CGFloat { switch self { case .atoll, .mesa: 1.2; case .cascade: 0.8; case .pier: 0.4; default: 0 } }
        var crystals: Bool { self != .atoll && self != .pier }
    }
    enum Role: String, CaseIterable, Sendable { case landmark, reservoir, units }
    struct Socket: Equatable, Sendable {
        let role: Role, center: CGPoint, radius, height: CGFloat
        var rect: CGRect { center.citySquare(radius) }
    }
    struct Group: Equatable, Sendable { let role: Role, sockets: [Socket] }
    /// The value a baked civic plan was built from. A plan whose identity
    /// differs from its plot's live landform belongs to another frame.
    struct Identity: Equatable, Sendable { let kind: Kind, banks: Int, modules: Int, groups: [Group] }
    var identity: Identity { .init(kind: kind, banks: banks, modules: modules, groups: groups) }
    let kind: Kind, w, d, top: CGFloat, banks, modules: Int
    let outline: WorldSpace.Statics.Polygon, sockets: [Socket], groups: [Group], vents: [CGPoint]
    static let palletRadius = CityScale.world(27)
    let pallet: CGRect?
    let deckClip: Path
    var lakeRadius: CGFloat { 1.5 + 0.25 * CGFloat(banks) }
    private static let yard = CGRect(x: 1.2, y: 1.7, width: 21.5, height: 14.8)
    private static let serviceGap: CGFloat = 0.6, lanternRadius: CGFloat = 0.85
    init(_ node: ClusterNode, _ w: CGFloat, _ d: CGFloat) {
        let kind = Kind(node.cpuHardware), type = CivicArchetype(node)
        let cores = CGFloat(max(1, node.cpuHardware?.physicalCores ?? node.cpu?.total ?? 4))
        let m = Int(log2(cores / 4).rounded()).clamped(to: 1...5)
        let b = CityVoxelCivic.Foundry.banks(memoryMB: node.memoryMB?.total ?? 0)
        (self.kind, self.w, self.d, banks, modules) = (kind, w, d, b, m)
        let outline = WorldSpace.Statics.Polygon(points: Self.perimeter(kind, w, d), tag: .plot)
        self.outline = outline
        var clip = Path()
        clip.cityFill(outline.points.map(\.cityProjection))
        deckClip = clip
        // Reserve the actual offset polyline, not just the outline. A tower
        // that fits the rock can still turn the promenade into a dead end.
        let promenade = Self.promenade(outline.points)
        var sites: [Socket] = []
        // Reserve loaded facades as well as the floor plan. A future SKU may
        // put a different-sized hall beneath an otherwise valid class socket.
        let buildings = (type.halls + [type.silo]).map { $0.footprint.cityInset(-CivicArchetype.serviceJoint) }
        func add(_ role: Role, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ z: CGFloat) {
            func fits(_ p: CGPoint) -> Bool {
                let box = p.citySquare(r), clearance = box.cityInset(-CityScale.walkerClearance)
                return !Self.yard.intersects(box.cityInset(-Self.serviceGap)) &&
                    !buildings.contains(where: { $0.intersects(box) }) &&
                    !sites.contains(where: { $0.rect.cityInset(-CityScale.world(1)).intersects(box) }) &&
                    box.cityCorners.allSatisfy { outline.contains($0) && Self.level(kind, w, d, b, $0) == 0 } &&
                    !promenade.indices.contains { i in
                        citySegmentIntersects(promenade[i], promenade[(i+1) % promenade.count], clearance) }
            }
            var point = CGPoint(x: x, y: y)
            if !fits(point) {
                var best = CGFloat.infinity
                for a in stride(from: r + 0.6, to: w - r, by: 0.25) {
                    for b in stride(from: r + 0.6, to: d - r, by: 0.25) {
                        let candidate = CGPoint(x: a, y: b), distance = hypot(x-a, y-b)
                        if distance < best && fits(candidate) { best = distance; point = candidate }
                    }
                }
                guard best.isFinite else { return }
            }
            sites.append(.init(role: role, center: point, radius: r, height: z)) }
        let n = CGFloat(b)
        switch kind {
        case .atoll:
            let r = 0.6 + 0.2 * n
            add(.landmark, w - 7.5, 12.6, r, 6.8)
            // Clear the square reservation of the dome, even on diagonal spokes.
            let orbit = max(r + 1.2, (r + 0.35 + CityScale.world(2)) * sqrt(2))
            for i in 0..<m { let a = CGFloat.pi / 4 + CGFloat(i) * 2 * .pi / CGFloat(m)
                add(.units, w - 7.5 + orbit * cos(a), 12.6 + orbit * sin(a), 0.35, 3) }
        case .cascade:
            let r = 1.2 + 0.08 * n, x = max(w - 4.6, buildings[0].maxX + r + CityScale.world(1))
            for i in 0..<Int((cores / 48).rounded()).clamped(to: 1...3) { add(.landmark, x, 4.4 + 4.6 * CGFloat(i), r, 5.6) }
        case .bastion:
            add(.landmark, w - 4, d - 4, 1.1, 7)
            add(.reservoir, w - 2.4, 5, 0.6 + 0.09 * n, 2.4)
            for i in 0..<m { add(.units, w - 2 - 2.2 * CGFloat(i), d - 1.1, 0.45, 2.2) }
        case .pier:
            // Split the narrow margin equally between the mass reserve and quay.
            let quay = w - Self.walkwayInset - CityScale.walkerClearance
            add(.landmark, (Self.yard.maxX + Self.serviceGap + quay) / 2, d - 3.8, Self.lanternRadius, CityScale.PierLens.height)
            for i in 0..<b { add(.reservoir, w - 1.4, 5.2 + 1.2 * CGFloat(i), 0.45, 0.9) }
        case .mesa:
            add(.landmark, w - 3.6, d - 4.4, 0.8, 6.6)
            add(.reservoir, w - 3.6, 4.2, 1.3, 1.2 + 0.3 * n)
            for i in 0..<m { add(.units, 10 + 2.2 * CGFloat(i), d - 1.9, 0.7, 1.2) }
        case .crag:
            add(.landmark, w - 3.4, 3.6, 1.7, 6.7)
            for i in 0..<m { add(.units, 4 + 1.6 * CGFloat(i), d - 2.6, 0.45, 1.6 + 0.8 * CGFloat(i)) }
        case .survey: break
        }
        sockets = sites
        groups = Role.allCases.compactMap { role in
            let members = sites.filter { (kind == .atoll ? .landmark : $0.role) == role }
            return members.isEmpty ? nil : Group(role: role, sockets: members) }
        top = max(type.maxHeight, sites.map(\.height).max() ?? 0)
        let count = w < 26 ? 0 : Int((d - 8) / 3.5), apron = type.silo.footprint.maxX, front = w - apron < 6
        var intakes: [CGPoint] = []
        for i in 0..<count {
            let p = CGPoint(x: front ? w * CGFloat(i + 1) / CGFloat(count + 1) : (apron + w) / 2,
                            y: front ? d * 0.78 : 4 + CGFloat(i) * 3.5)
            let fan = CityScale.flightDeckFan, magnification = CityScale.flightDeckFanScale
            let width = fan.length * magnification, depth = fan.width * magnification
            let rect = CGRect(x: p.x - width / 2, y: p.y - depth / 2, width: width, height: depth)
            if rect.cityInset(-0.3).cityCorners.allSatisfy({ outline.contains($0) && Self.level(kind, w, d, b, $0) == 0 }),
               !sites.contains(where: { rect.cityInset(-0.5).intersects($0.rect) }) { intakes.append(p) }
        }
        vents = intakes
        // Cargo is a single physical, pallet-sized obstacle. Reserve it before
        // building the foot graph; prefer the level yard beside the receiver.
        let landing = CivicArchetype.shuttleLanding(on: CGRect(x: 0, y: 0, width: w, height: d))
        let exclusion = buildings + sites.map(\.rect) + intakes.map { $0.citySquare(1) } + [landing.citySquare(1.8)]
        let goal = CGPoint(x: type.silo.x - 2, y: type.silo.footprint.maxY + 1.3)
        var best: CGRect?, cost = CGFloat.infinity
        for y in stride(from: d - 3.5, through: 3.0, by: -0.5) {
            for x in stride(from: CGFloat(3), to: w - 3, by: 0.5) {
                let p = CGPoint(x: x, y: y), distance = p.cityDistance(goal)
                guard distance < cost else { continue }
                let rack = p.citySquare(Self.palletRadius), clear = rack.cityInset(-CityScale.walkerClearance)
                guard !exclusion.contains(where: { clear.intersects($0) }),
                      clear.cityCorners.allSatisfy({ outline.contains($0) && Self.level(kind, w, d, b, $0) == 0 }),
                      !promenade.indices.contains(where: { citySegmentIntersects(promenade[$0], promenade[($0 + 1) % promenade.count], clear) }) else { continue }
                best = rack; cost = distance
            }
        }
        pallet = best
    }
    private static func perimeter(_ kind: Kind, _ w: CGFloat, _ d: CGFloat) -> [CGPoint] {
        var points: [CGPoint] = []
        func p(_ x: CGFloat, _ y: CGFloat) { points.append(.init(x: x, y: y)) }
        switch kind {
        case .atoll, .cascade:
            let steps = kind == .atoll ? 6 : 4
            for (i, r) in (kind == .atoll ? [CGFloat(3.6), 10, 11, 8] : [1, 1, 1, 1]).enumerated() {
                let x = (i == 0 || i == 3) ? r : w - r, y = i < 2 ? r : d - r
                for k in 0...steps { let a = CGFloat.pi * (2 + CGFloat(i) + CGFloat(k) / CGFloat(steps)) / 2
                    p(x + r * cos(a), y + r * sin(a)) } }
        case .pier: p(0,0); p(w-4.4,0); p(w,4.4); p(w,d); p(3.4,d); p(0,d-3.4)
        case .bastion:
            p(0,0); p(23.2,0); p(26,3); p(28.8,0); p(w,0); p(w,d/2-4); p(w-4,d/2); p(w,d/2+4)
            p(w,d); p(13,d); p(9,d-4); p(5,d); p(0,d)
        case .crag:
            for (i,v) in [CGFloat(0),0.8,0.3,1,0.2,0.9,0.4,1.1,0.3].enumerated() { p(w * CGFloat(i) / 9, v) }
            for (i,v) in [CGFloat(0),1.2,0.3,1.4,0.5,1.2,0.2,1,0,0.6].enumerated() { p(w-v, d * CGFloat(i) / 10) }
            p(w-3.2,d)
            for (i,v) in [CGFloat(1.4),0.4,0,0,0,0,0,0.8,0.3].enumerated() { p(w - w * CGFloat(i+1)/10, d-v) }
            for (i,v) in [CGFloat(0),0.5,0.2,0.6,0.1,0.4].enumerated() { p(v, d - d * CGFloat(i)/6) }
        default: p(0,0); p(w,0); p(w,d); p(0,d)
        }
        return points
    }
    private static func level(_ kind: Kind, _ w: CGFloat, _ d: CGFloat, _ banks: Int, _ p: CGPoint) -> CGFloat {
        let a = w - p.x, b = d - p.y
        switch kind {
        case .cascade where a < 9.6 && b < 7.5: return min(floor(a / 3.2), floor(b / 2.5)) - 3
        case .mesa: if (a < 4.4 && abs(p.y - d / 2) < 1.6) || (b < 3.4 && p.x > 4.2 && p.x < 7.6) { return -1.4 }
        case .crag: if hypot(a - 5.6, (b - 5) / 0.78) < 1.5 + 0.25 * CGFloat(banks) { return -0.8 }
        default: break
        }
        return 0
    }
    func level(_ p: CGPoint) -> CGFloat { Self.level(kind, w, d, banks, p) }
    func relief(_ p: CGPoint) -> CGFloat? { outline.contains(p) ? level(p) : nil }
    func plateau(_ p: CGPoint, margin: CGFloat) -> Bool {
        guard relief(p) == 0 else { return false }
        for i in outline.points.indices where cityPointSegmentDistance(p, outline.points[i], outline.points[(i + 1) % outline.points.count]) < margin { return false }
        switch kind {
        case .mesa, .crag, .cascade:
            for v in CityVoxelStack.directions where level(CGPoint(x: p.x + margin * CGFloat(v.x), y: p.y + margin * CGFloat(v.y))) != 0 { return false }
        default: break
        }
        return true
    }
    static let walkwayInset: CGFloat = 0.9
    var promenade: [CGPoint] { Self.promenade(outline.points) }
    private static func promenade(_ v: [CGPoint]) -> [CGPoint] {
        let n = v.count, pitch: CGFloat = 1.6, inset = walkwayInset
        let corners = v.indices.map { i -> CGPoint in
            func normal(_ a: CGPoint, _ b: CGPoint) -> CGVector {
                let r = a.cityDistance(b); return .init(dx: (a.y - b.y) / r, dy: (b.x - a.x) / r) }
            let a = normal(v[(i + n - 1) % n], v[i]), b = normal(v[i], v[(i + 1) % n])
            let t = inset / (1 + a.dx * b.dx + a.dy * b.dy)
            return v[i].cityShift(a, t).cityShift(b, t) }
        var rail: [CGPoint] = []
        for i in corners.indices { let a = corners[i], b = corners[(i + 1) % n]
            let steps = max(1, Int(ceil(a.cityDistance(b) / pitch)))
            for k in 0..<steps { let t = CGFloat(k) / CGFloat(steps)
                rail.append(.init(x: a.x + (b.x-a.x)*t, y: a.y + (b.y-a.y)*t)) } }
        return rail
    }
}
/// What is left of a dead machine's own landmark, and where it still stands. Shape only: it claims no measurement.
struct IslandRelic: Equatable, Sendable {
    let center: CGPoint, radius: CGFloat, order: Int
    /// The halls that fell completely, so the floor beneath them could break away too.
    let razed: Set<Int>
    var rect: CGRect { center.citySquare(radius) }
    static let height: CGFloat = 9
    init(plot: CityPlot) {
        let form = plot.civicLandform, order = plot.breakOrder, w = form.w, d = form.d, type = plot.civicArchetype
        let halls = (type.halls + [type.silo]).map { $0.footprint.cityInset(-0.35) }
        var found: (CGPoint, CGFloat)?
        search: for r in [CGFloat(2.7), 2.2, 1.7, 1.2, 0.9] {
            let spots = [CGPoint(x: w - r - 0.7, y: r + 0.9), CGPoint(x: w - r - 0.7, y: d - r - 0.8), CGPoint(x: w * 0.42, y: d - r - 0.6),
                         CGPoint(x: w - r - 0.7, y: d * 0.5), CGPoint(x: r + 0.9, y: d - r - 0.7)]
            for i in spots.indices { let p = spots[(i + order) % spots.count], box = p.citySquare(r)
                if box.cityCorners.allSatisfy({ form.relief($0) == 0 }), !halls.contains(where: { $0.intersects(box) }) { found = (p, r); break search } } }
        (center, radius) = found ?? (CGPoint(x: w - 1.6, y: 1.8), 0.9)
        self.order = order; razed = order % 3 == 0 ? [order % halls.count, (order / 3 + 1) % halls.count] : [order % halls.count] }
}
/// A plot is one share of a host. Compute its static budget before layout;
/// scheduler samples can fill a seat, never resize the site or create a person.
struct SiteCapacity: Equatable, Sendable {
    let cores: Int, ramMB, vramGB: Double, size: CGSize
    let residents, stations, waitingPlaces: Int
    let civic: CivicArchetype?
    static func population(_ ramMB: Double) -> Double { 160 * ramMB / 1_048_576 }
    init(_ node: ClusterNode, slots: Int, resource: GPUResource?, fallback: CGSize) {
        let divisor = max(1, slots), cpu = node.kind == .cpu
        cores = max(0, node.cpu?.total ?? 0) / divisor
        ramMB = Double(max(0, node.memoryMB?.total ?? 0)) / Double(divisor)
        vramGB = resource.flatMap { $0.vramGB.isFinite ? max(0, $0.vramGB) : nil } ?? 0
        civic = cpu ? CivicArchetype(node) : nil
        // Main memory includes OS and file cache; dedicated VRAM is the
        // working set. Use the same lot interpolation for both kinds of site.
        size = Self.lot(cpu ? ramMB / 1024 : vramGB, cpu ? Self.campuses : Self.accelerators, fallback)
        let area = size.width * size.height
        let compute = max(Double(cores) / 3, vramGB / 6)
        let demand = Int(ceil(compute + log2(1 + ramMB / 65_536)))
        stations = max(1, min(Int(area / 22), demand))
        waitingPlaces = max(1, Int((size.width + size.height) / 5))
        if ramMB > 0 { residents = max(1, Int(Self.population(ramMB).rounded())) }
        else if vramGB > 0 { residents = Self.deviceCapacity(vramGB) }
        else { residents = max(stations + 1, Int(area / 16)) }
    }
    private typealias Lot = (gb: Double, w: CGFloat, d: CGFloat)
    private static let campuses: [Lot] = [(0, 22, 16), (59, 27, 20), (122, 30, 22), (181, 33, 24), (352, 36, 26), (498, 38, 28), (1465, 44, 32)]
    private static let accelerators: [Lot] = [(0, 12, 9), (24, 19, 14), (48, 21, 16), (80, 25, 18), (96, 30, 20), (141, 38, 26)]
    private static func lot(_ memory: Double, _ lots: [Lot], _ fallback: CGSize) -> CGSize {
        guard memory > 0 else { return fallback }
        let i = lots.firstIndex { $0.gb >= memory } ?? (lots.count - 1), a = lots[i-1], b = lots[i]
        let t = CGFloat(Curve.extend((memory - a.gb) / (b.gb - a.gb), headroom: 1))
        return CGSize(width: (a.w + t * (b.w - a.w)).rounded(), height: (a.d + t * (b.d - a.d)).rounded())
    }
    private static func deviceCapacity(_ gb: Double) -> Int { max(1, Int(min(gb, 256) / 6)) }
    func roomLimit(_ installed: Int) -> Int {
        guard ramMB == 0, civic == nil, vramGB > 0 else { return installed }
        return min(installed, residents)
    }
}
/// Two progressions within a site, not new availability states. Visible
/// figures are a sample of the conserved population, not extra job claims.
extension SiteState {
    enum Era: Int, CaseIterable, Comparable, Hashable, Sendable {
        case idle, kickoff, settling, campus, thriving, citadel
        init(elapsedSeconds: Int?) { guard let seconds = elapsedSeconds, seconds > 0 else { self = .idle; return }
            self = switch seconds {
            case ..<600: .kickoff
            case ..<3_600: .settling
            case ..<14_400: .campus
            case ..<43_200: .thriving
            default: .citadel } }
        init(node: ClusterNode) { self.init(elapsedSeconds: Self.runningSeconds(of: node).map { max(1, $0) }) }
        private static func runningSeconds(of node: ClusterNode) -> Int? {
            node.jobs.lazy.filter { $0.state == "RUNNING" }.map { $0.elapsedSeconds ?? 0 }.max() }
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
        var title: String { switch self {
            case .idle: "Idle"; case .kickoff: "Kickoff"
            case .settling: "Settling"; case .campus: "Campus"
            case .thriving: "Thriving"; case .citadel: "Citadel" } }
        var stages: ClosedRange<Int> { switch self {
            case .idle: 0...CityDensity.stageCount; case .kickoff: 0...3
            case .settling: 2...5; case .campus: 4...7
            case .thriving: 6...9; case .citadel: 8...CityDensity.stageCount } }
        static func label(for node: ClusterNode) -> String? { guard let seconds = runningSeconds(of: node) else { return nil }
            let era = Era(elapsedSeconds: max(1, seconds))
            return seconds > 0 ? "\(DurationText.compact(seconds)) · \(era.title)" : era.title } }
}
extension SiteState {
    // Each condition describes real equipment and activity. Exact distinctions stay in the inspector.
    enum Pigment: Sendable {
        case available, work, haze, gold, queue, reserve, wait, fault
        var inks: (paper: UInt32, dark: UInt32) {
            switch self {
            case .available: (0x25694D, 0x79DDB1)
            case .work: (0x235987, 0x6ABFEB)
            case .haze: (0x445064, 0xB4BDCA)
            case .gold: (0x865309, 0xF9CE63)
            case .queue: (0x006574, 0x6FE4EE)
            case .reserve: (0x604791, 0xC2ABF7)
            case .wait: (0x944702, 0xFFB457)
            case .fault: (0xAE263F, 0xFF7791)
            }
        }
        var enamel: UInt32 { inks.dark }
        var color: Color { Color(hex: enamel) }
    }
    /// One node owns the frontage, jobs and accounting. GPU plots share its
    /// circuit but each contributes only its own pane; CPU halls share one bank.
    struct Economy: Equatable, Sendable {
        struct Units: Equatable, Sendable {
            let allocated, total: Int
            var share: Double { Double(allocated) / Double(total) }
        }
        static let none = Self()
        var units, panes: Units?
        var operational = false
        var frontage = false
        var boards, verge, fade: Double?
        var visitors: Int?
        var dark: Bool { units?.allocated == 0 }
        var powered: Bool { (units?.allocated ?? 0) > 0 }
        var aperture: Double? { frontage ? units?.share : nil }
        var key: String {
            guard let panes else { return "" }
            return ".units.\(panes.allocated).\(panes.total).\(fade ?? 0)"
        }
        static func measured(_ units: Units, local: Units, frontage: Bool, history: AllocationHistory?,
                             vacantSince: Date?, operational: Bool) -> Self {
            let day = history?.day.complete, week = history?.week.complete
            let vacant = operational && units.allocated == 0 && history.map { $0.asOf > (vacantSince ?? .distantPast) } == true
            func share(_ seconds: Int?, _ length: Int) -> Double? {
                seconds.map { min(1, max(0, Double($0) / Double(length))) }
            }
            let working = units.allocated == 0 ? Units(allocated: 0, total: local.total) : local
            return .init(units: units, panes: working, operational: operational, frontage: frontage && operational,
                         boards: vacant ? share(day?.idleSeconds, AllocationHistory.daySeconds) : nil,
                         verge: vacant ? share(week?.idleTailSeconds, AllocationHistory.weekSeconds) : nil,
                         fade: operational ? share(week?.idleSeconds, AllocationHistory.weekSeconds) : nil,
                         visitors: day?.users)
        }
    }
    enum Mill {
        static let amber: UInt32 = 0xffd78e, unlit: UInt32 = 0x1e2527, ply: UInt32 = 0xad8555
        static let thicket: UInt32 = 0x35452c, reed: UInt32 = 0x888944
        static let shopGlow: UInt8 = 196
        static func weather(_ rgb: UInt32, by amount: Double) -> UInt32 {
            let r = Double(rgb >> 16 & 255), g = Double(rgb >> 8 & 255), b = Double(rgb & 255)
            let gray = (r + 2 * g + b) / 4
            func blend(_ c: Double) -> UInt32 { UInt32((c + (gray - c) * amount).rounded()) }
            return blend(r) << 16 | blend(g) << 8 | blend(b)
        }
    }
    enum Code: Int, CaseIterable, Sendable {
        // Declaration order is priority order for both hover text and the legend.
        case failed, down, fault, wreck, maintenance, draining, drained
        case stale, limited, hot, stalled, stageError, jobError, starting, ending, reserved, upcoming
        case held, locked, boarding, queued, preparing, closing, relay, lease, completed, cancelled
        case mine, other, unattributed, running, active, partial, reopening, idle, unknown
        var mask: UInt64 { 1 << rawValue }
        var scene: (pigment: Pigment, label: String, reading: String) {
            switch self {
            case .idle: (.available, "Idle · no units allocated",
                "Unallocated slots collapse into cold ruins and wear down to overgrown footings from measured 7d idle history.")
            case .reopening: (.work, "Reopening",
                "The first arriving job opens the workshop. Shutters and lights follow live allocation immediately.")
            case .active: (.work, "Allocated",
                "Occupied rooms light up and crews arrive. Open loading bays follow scheduler fill, not measured utilization.")
            case .unknown: (.haze, "Not reported",
                "Unreported usage. A veiled site has no reliable fill estimate; it is not necessarily idle.")
            case .mine: (.gold, "My job",
                "A gold pennant flies above work assigned to you. On a stalled site it hangs still.")
            case .other: (.work, "Other user",
                "Workshops are occupied without your pennant. Check the inspector for the assigned user.")
            case .unattributed: (.haze, "Owner unknown",
                "Occupied space without a confirmed owner looks like other allocated space. Hover for the attribution.")
            case .queued: (.queue, "Queued",
                "One waiting party per pending scheduler row. Only an explicitly required destination gets a local queue.")
            case .held: (.queue, "Held",
                "A hold delays entry. Side rails stay up, and crates wait at the staging area.")
            case .locked: (.queue, "Long queue",
                "The lead ticket is over two hours old. A double rail and shelter indicate a long wait, not a fault.")
            case .boarding: (.queue, "Boarding",
                "Passengers and freight gather by the gate for imminent entry. Look for the loading ramp.")
            case .upcoming: (.reserve, "Reservation due",
                "A broken indigo rail marks a future reservation. Hover for the schedule.")
            case .reserved: (.reserve, "Reserved",
                "An unbroken rail closes off reserved space. Long reservations also reinforce the perimeter.")
            case .maintenance: (.reserve, "Maintenance",
                "A clean work cordon keeps residents clear of planned repairs. It does not signal failure.")
            case .stalled: (.wait, "Stalled",
                "Lights dim and the flag goes limp, but the allocated space remains occupied.")
            case .stale: (.haze, "Stale reading",
                "Fog or the last known scene replaces a fresh reading. The inspector distinguishes missing readings from zero.")
            case .hot: (.wait, "Hot",
                "Exhaust and deck lift respond to heat. A hot tower can attract the thermal beast.")
            case .limited: (.wait, "Throttling",
                "Cooling equipment stays busy as clocks fall behind demand. Hover distinguishes throttling from heat.")
            case .fault: (.fault, "Hardware warning",
                "A red fault strobe warns of device trouble. Host evidence alone cannot identify the affected board.")
            case .draining: (.reserve, "Draining",
                "Entrances close while existing shifts finish. New jobs cannot enter.")
            case .drained: (.reserve, "Drained",
                "The site stops admitting work. Shuttered rooms can weather until service returns.")
            case .down: (.haze, "Down",
                "An offline host goes dark. Prolonged outages damage the shell; the inspector distinguishes the cause.")
            case .failed: (.fault, "Failed",
                "A failed machine goes dark and may trigger emergency activity. Hover distinguishes failure from an offline host.")
            case .wreck: (.fault, "Structural damage",
                "A damaged roof or collapsed structure records a simulated impact, not necessarily a scheduler failure.")
            case .starting: (.work, "Starting",
                "A scaffold and crew prepare the first work site while the job starts.")
            case .ending: (.gold, "Completing",
                "Freight waits for pickup as work winds down. A release estimate alone is not a confirmed job exit.")
            case .running: (.work, "Running",
                "Active crews and lit rooms share the allocation scene. Hover separates running jobs from held space.")
            case .completed: (.available, "Job finished",
                "A successful final departure can bring a meteor. Hover shows a recent exit even after new work arrives.")
            case .cancelled: (.haze, "Job cancelled",
                "A cancelled job leaves quietly. Check recent departures on hover; no failure is implied.")
            case .jobError: (.wait, "Job error",
                "An unsuccessful job exit can bring an outbreak. Hover distinguishes a job failure from machine trouble.")
            case .preparing: (.reserve, "Lease preparing",
                "A lease is acquiring resources. The yard keeps its actual occupancy until admission.")
            case .relay: (.reserve, "Lease relay",
                "A successor waits for handoff. Incoming freight does not mean a second worker is running.")
            case .closing: (.reserve, "Lease ending",
                "The lease is retiring or has less than thirty minutes left without a successor. Hover for its actual expiry.")
            case .stageError: (.wait, "Step error",
                "The last step exited unsuccessfully. The workshop keeps its allocation; check the exit on hover.")
            case .lease: (.reserve, "Lease",
                "A retained workshop can hold space without running work. Hover for the lease stage.")
            case .partial: (.work, "Partly free",
                "Some resources remain available. The open bays and occupied rooms follow the allocated share.")
            }
        }
        static func status(_ value: NodeStatus) -> Self {
            switch value {
            case .idle: .idle; case .partial: .partial; case .busy: .active
            case .drain: .drained; case .unknown: .unknown
            }
        }

        static func ticket(_ wait: QueueLedger.Wait?) -> Self {
            switch wait { case .held: .held; case .locked: .locked; case .boarding: .boarding; default: .queued }
        }
    }
    static func leasePhase(_ entry: CityLeaseLedger.Entry, at date: Date, lastExit: Int?) -> Code {
        if let lastExit, lastExit != 0 { return .stageError }
        if entry.isAcquiring || entry.row.state?.lowercased() == "preparing" { return .preparing }
        if entry.hasSuccessor { return .relay }
        if entry.warning(at: date) != nil || ["retiring", "closing", "releasing"].contains(entry.row.state?.lowercased() ?? "") { return .closing }
        return .lease
    }
    static func terminal(_ event: ClusterWorldEvent) -> (sites: [String], code: Code)? {
        switch event {
        case let .jobCompleted(_, ids, true, _, _): return (ids, .completed)
        case let .jobFailedOrCancelled(_, ids, state): return (ids, state.hasPrefix("CANCEL") ? .cancelled : .jobError)
        default: return nil
        }
    }
    static let audienceLimit = 4
    /// Report all simultaneous facts in urgency order, not just the one visible at this distance.
    struct Marks: Hashable, Sendable {
        private var bits: UInt64 = 0
        mutating func add(_ code: Code) { bits |= code.mask }

        func contains(_ code: Code) -> Bool { bits & code.mask != 0 }
        var first: Code { Code.allCases.first(where: contains) ?? .unknown }
        var text: String { Code.allCases.compactMap { contains($0) ? $0.scene.label : nil }.joined(separator: " · ") }
    }
    static func marks(_ plot: CityPlot, _ frame: CityFrameState) -> Marks {
        let facts = plot.facts, id = plot.id, directives = frame.directives, ledger = directives.telemetry.ledger
        let site = directives.sites[id], sample = directives.telemetry[id]
        var result = Marks()
        let local = facts.localCode
        if local != .idle { result.add(local) }
        else if site?.occupancy == .free || site?.economy.dark == true && site?.occupancy != .reserved { result.add(.idle) }
        else if site?.occupancy != .reserved { result.add(.unknown) }
        if site?.openingJob != nil { result.add(.reopening) }
        if let outage = facts.outage { result.add(outage) }
        if let p = frame.sitePoses[id], p.wreck > 0.5 { result.add(.wreck) }
        if site?.uncertain == true || sample?.isStale == true { result.add(.stale) }
        if sample?.isStalled == true { result.add(.stalled) }
        if sample?.activity.isHot == true { result.add(.hot) }
        if (site?.deep.fault ?? 0) > 0 { result.add(.fault) }
        if (site?.deep.throttle ?? 0) > 0 { result.add(.limited) }
        if let reservation = ledger.reservations[id] { result.add(reservation.phase == .upcoming ? .upcoming : .reserved) }
        else if site?.fortified == true || directives.telemetry.queueReservationPlotIDs.contains(id) { result.add(.reserved) }
        if let sample { for lease in sample.leases { result.add(lease.phase) } }
        if let terminal = frame.terminalSigns[id] { result.add(terminal) }
        if facts.jobs.contains(where: { $0.state == "RUNNING" }) { result.add(.running) }
        if sample?.isOwn == true { result.add(.mine) }
        else if facts.occupied { result.add(facts.jobs.isEmpty ? .unattributed : .other) }
        if plot.hasStartingJob { result.add(.starting) }
        if facts.jobs.contains(where: { $0.state == "COMPLETING" }) { result.add(.ending) }
        if ledger.stagingDepth(id) > 0 { result.add(.ticket(ledger.stagingLeads[id].flatMap { lead in frame.observed.map { lead.wait(at: $0) } })) }
        return result
    }

    enum Enamel {
        static let fan = Code.active.scene.pigment.enamel, heat = Code.hot.scene.pigment.enamel
        static let owner = Code.mine.scene.pigment.enamel, stalled = Code.stalled.scene.pigment.enamel
        static let door = Code.active.scene.pigment.inks.paper
        static func diode(_ state: SiteState.BuildingUse, stalled: Bool, heat: Float) -> Color? {
            switch state {
            case .free: Code.idle.scene.pigment.color
            case .building: Code.starting.scene.pigment.color
            case .allocated: stalled ? Code.stalled.scene.pigment.color :
                RGB.mix(cityRGB(Int(fan)), cityRGB(Int(Self.heat)), Double(min(1, max(0, heat)))).color
            case .drained, .unknown: nil
            }
        }
    }
    static let lensBands = 4
    static let compactNameScale: CGFloat = 0.65
    static func louvres(_ fill: Double) -> Int { max(1, Int((min(1, max(0, fill)) * Double(lensBands)).rounded())) }
    static func beacon(_ code: Code, night: Bool) -> UInt8 {
        switch code {
        case .unknown: 0
        case .active, .partial: night ? 220 : 160
        default: night ? 180 : 120
        }
    }
    enum Gate: String, CaseIterable, Sendable {
        case waiting, blocked, held, boarding, reservationDue, reserved, fortified, caution, paused, relief
        var pigment: Pigment {
            switch self {
            case .reservationDue, .reserved, .fortified: .reserve
            case .waiting, .blocked, .held, .boarding: .queue
            case .caution, .paused: .wait; case .relief: .haze
            }
        }
        var lamp: Bool { self != .relief && self != .caution }
        var double: Bool { self == .blocked || self == .fortified }
        var dashed: Bool { self == .reservationDue || self == .caution }
        init(_ wait: QueueLedger.Wait) {
            switch wait { case .locked: self = .blocked; case .held: self = .held
            case .boarding: self = .boarding; default: self = .waiting }
        }
    }
    enum Page: String, CaseIterable, Sendable {
        case status = "Signals", hardware = "Hardware", activity = "Activity", events = "Events"
    }
    struct Reading: Identifiable, Sendable {
        let page: Page, title, field, meaning: String
        var id: String { field + title }
        init(_ page: Page, _ title: String, _ field: String, _ meaning: String) {
            self.page = page; self.title = title; self.field = field; self.meaning = meaning
        }
    }
    static let readings: [Reading] = [
        .init(.hardware, "GPU districts", "GPUTier",
              "H200 towers, RTX Pro industrial blocks, A100 or L40S mid-rises, L4 towns and small MIG or unclassified lots. VRAM scales each plot. Hover for the slot."),
        .init(.hardware, "CPU islands", "CivicLandform.Kind",
              "AMD bastion; large Emerald atoll or smaller lantern pier; Cascade terraces; Skylake crater; Broadwell mesa; unknown survey raft. Deck size follows RAM and cores, not current use."),
        .init(.hardware, "Rooms and berths", "SiteCapacity",
              "The hardware fixes the space on site. Outdoor figures are only part of its workforce. A room may hold several workers."),
        .init(.activity, "Jobs and cranes", "ClusterJob.progress",
              "Hardware sets the footprint. The longest wall limit scales height; rebuilds rise in eighths. The hoist cycles while crews work. Hover separates elapsed and remaining time."),
        .init(.activity, "Active crew", "Progression.crew",
              Progression.crew.precision),
        .init(.activity, "Waiting parties", "QueueLedger",
              "One party per pending row at the shared stop unless a single destination is required. Forecasts are not placements."),
        .init(.activity, "Vehicles and freight", "QueueLedger.Entry",
              "A ticket can send a car, convoy or boat. Multi-host jobs need more trailer space. Only jobs that require one named host stage there."),
        .init(.activity, "Shuttles and ferries", "QueueLedger.moorings",
              "Passenger crossings serve floating sites. A ferry carries a party, not one job. Excursions, docking and traffic can all delay a crossing."),
        .init(.activity, "Windows and shutters", "SiteFacts.units",
              "One working pane per GPU or Slurm CPU. Lit area and open frontage show the allocated share, rounded to visible pixels. GPU positions are anonymous unless confirmed."),
        .init(.activity, "Customers and power", "AllocationLedger",
              "One customer per distinct active job on the host, even across multiple GPUs. Site lamps and motors run when work is allocated. Small figures can overlap or disappear at distance."),
        .init(.activity, "Boards, verge and finishes", "allocation_history.windows",
              "When empty, plywood covers the share of the past day unallocated. The verge shows uninterrupted vacancy up to a week. Finishes lose colour by the past week's unallocated share. Incomplete measurements are hidden."),
        .init(.activity, "Couriers and scouts", "Census.queueParty",
              "Each waiting party stands for one pending job. Each customer at a workshop stands for one job assigned to that host."),
        .init(.activity, "Camps and packing", "Camps.reconcile",
              "Tents house displaced crews. A packing tent is leaving. Failed jobs separately add visitor demand in pairs over the last day. Count the residents in hover, not the tents."),
        .init(.activity, "Onlookers", "SiteState.audienceLimit",
              "At most \(audienceLimit) people per active spectacle. They come from nearby residents, not a separate population."),
        .init(.activity, "Fans, vaults and cables", "SlotEvidence",
              "Cooling, memory, transfers and links accumulate from device evidence. Bigger fittings mean sustained pressure, not an exact bandwidth."),
        .init(.activity, "Host readings", "HostTelemetry",
              "Slurm load average is not CPU utilization. OS free MB and configured memory are separate from RAM allocated. These readings never change a site's size or job count."),
        .init(.activity, "Board power and memory temperature", "SlotTelemetry",
              "Draw is measured in watts. Heat uses the reported power limit when available. Host readings are aggregates, not a device binding. Memory temperature: unavailable (not collected) unless the feed supplies a separate sensor."),
        .init(.activity, "Heat and deck lift", "SiteLoad",
              "CPU demand raises a deck. GPU heat combines thermometers and power when available. Lifts ease into place, so the exact height can differ from current demand."),
        .init(.activity, "Shift fatigue", "DurationBank",
              "Sustained verified work under heat builds soot, steam and tired crews. Months of strain can still change a site; recovery takes time."),
        .init(.activity, "Wear and recovery", "SiteState.Observation",
              "Structural wear follows outages, not idle time. Hover for the latest wear."),
        .init(.activity, "Recent visitors", "allocation_history.windows.24h.users",
              "One parked visitor car per distinct scheduler user in the last day, limited to this host's legal bays. Hover for the number shown."),
        .init(.activity, "Cars and garage", "CityVehicleSystem",
              "Traffic follows commutes and freight. Added parking decks mean demand has outgrown the available stalls. These are simulated vehicles."),
        .init(.events, "Kaiju", "KaijuPatrol",
              "The thermal beast favours hot GPU sites. Its patrol, beam and flinches reflect simulated heat and storms. There is no creature per device."),
        .init(.events, "Moss golem", "CityWorldDirector.Golem",
              "The golem responds to CPU load, restoration and threats. Runes indicate its current action; hover for the reason."),
        .init(.events, "Cthulhu and tentacles", "WorldState.cthulhuReason",
              "GPU scarcity and waiting jobs wake the abyss. The rise and reach show pressure over time, not queue length alone."),
        .init(.events, "Yellow King", "CityCarcosaCourt",
              "Outages feed the court. Dread spreads as trouble persists. This is separate from waiting for a busy node."),
        .init(.events, "Meteors, dragons and stars", "CityFantasyFrame",
              "Job starts, endings and personal milestones trigger brief flights, impacts or stars. The same job can have more than one effect."),
        .init(.events, "UFOs and crop circles", "CityWorldDirector.UFOEvent",
              "A retained lease or a visit can bring a craft and scouts. Hover distinguishes the event from an ordinary shuttle."),
        .init(.events, "Fairy ring and fireflies", "CityFantasyFrame.FairyRing",
              "More spare GPUs brighten the ring. The glow levels off; the exact free count is in the header."),
        .init(.events, "Zombies and cordons", "WorldState",
              "Failures can trigger a simulated outbreak. Injuries, remains and responders are consequences of the simulation, not extra job failures."),
        .init(.events, "Hospital and triage", "WorldSnapshot.medicine",
              "Doctors and ambulances answer simulated injuries. Tents mark overflow. Patients are people, not a measure of failed nodes."),
        .init(.events, "Fire and smoke", "WorldField",
              "Tall flames and emergency lamps mark a spreading incident. Soot and exhaust show long-term load. A small camp hearth is not an alarm."),
        .init(.events, "Weather and lightning", "SiteState.queue",
              "Pressure builds storms. Light, season and temperature influence rain, snow, puddles and ice. These are not observations of local weather."),
        .init(.events, "Birds, ducks and pets", "CityWildlife",
              "Ambient life follows the time, habitat and weather. It carries no scheduler status. Small details disappear before buildings and warning signs."),
    ]

    enum Progression: CaseIterable {
        case crew
        var source: String {
            switch self {
            case .crew: "SiteFacts.cpu.allocated and holding jobs"
            }
        }
        var precision: String {
            switch self {
            case .crew: "One per 3 allocated cores rounded up, plus one per holding job; limited by stations and available workers. One inspector at rest."
            }
        }

        func count(_ capacity: SiteCapacity, _ amount: Int, jobs: Int = 0) -> Int {
            switch self {
            case .crew: min(capacity.stations, max(0, amount + 2) / 3 + jobs)
            }
        }
    }
    struct Duty {
        let role: AgentArchetype, activity: AgentState, label: String
    }
    static let inspection = Duty(role: .researcher, activity: .studyInspect, label: "Inspecting")
    static let service = Duty(role: .worker, activity: .workRepair, label: "Servicing")

    static let rail: UInt32 = 0xACB8B2, railBase: UInt32 = 0x52636C, railShoe: UInt32 = 0xAFB4A5, stringer: UInt32 = 0x7B8987
    static let wood: UInt32 = 0xB98F5F, hardwood: UInt32 = 0x624936, board: UInt32 = 0x749D8D
    static let brass: UInt32 = 0x977854, cap: UInt32 = 0xBDA37A, docked: UInt32 = 0xAFC2D0, airborne: UInt32 = 0x36E0C8
}
/// Live lift and heat are a pair. The site's geometry and simulated
/// equilibrium are not a source of current allocation telemetry.
struct SiteLoad: Sendable, Equatable {
    let h, u, wreck: CGFloat
    static let grounded = SiteLoad(h: 0, u: 0, wreck: 1)
}
/// Values shared by hover, motion and attendance. A zero reading and missing
/// telemetry are intentionally different, including on an empty host.
struct SiteFacts: Sendable {
    static func outage(for node: ClusterNode) -> (code: SiteState.Code, tier: RuinTier)? {
        // Preserve Slurm suffixes, including IDLE+DRAIN and a non-responding host (*).
        let state = (node.schedulerState ?? node.state).lowercased()
        let label = node.stateLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["failed", "failing"].contains(label) { return (.failed, .collapsed) }
        var down = state.contains("*") || ["down", "not responding", "not_responding"].contains(label)
        var dark = ["drained", "powered down", "offline"].contains(label), drain = label == "drain" || label == "draining"
        for token in state.split(whereSeparator: { $0 == "+" || $0 == "," }) {
            switch token.drop(while: \.isWhitespace).prefix(while: { $0.isLetter || $0 == "_" }) {
            case "fail", "failed", "failing": return (.failed, .collapsed)
            case "down", "not_responding", "no_resp": down = true
            case "drained", "drned", "power_down", "powered_down", "offline": dark = true
            case "drain", "drng", "draining": drain = true
            default: break
            }
        }
        if down { return (.down, .collapsed) }
        if dark { return (.drained, .abandoned) }
        guard drain, !node.plannedMaintenance else { return nil }
        return node.jobs.contains { $0.state == "RUNNING" } ? (.draining, .quarantined) : (.drained, .abandoned)
    }
    let ruin: RuinTier?, outage: SiteState.Code?
    var localCode: SiteState.Code {
        switch mode {
        case .vacant: .idle; case .lit: .active; case .half: .partial
        case .unknown: .unknown; case .closed: outage ?? .drained
        }
    }

    let load: SiteLoad
    let cpu, memory: SchedulerAllocation?
    let hostTelemetry: HostTelemetry?
    let cpuFraction, ramFraction: Double?
    let jobs: [ClusterJob], status: NodeStatus, chip: CPUHardware?
    // Host allocation is a scheduler summary, never a per-device utilization reading.
    let hostAllocation, allocatedCompute: Double?
    let mode: SiteState.Mode
    var occupied: Bool { mode == .lit || mode == .half }
    var scheduledFill: Double { allocatedCompute ?? 0 }
    static func units(_ node: ClusterNode) -> SiteState.Economy.Units? {
        if node.kind == .cpu {
            guard let total = node.cpu?.total, total > 0, let used = node.cpu?.allocated,
                  (0...total).contains(used) else { return nil }
            return .init(allocated: used, total: total)
        }
        var used = 0, total = 0
        for g in node.gres {
            guard g.profile != "mig", g.count > 0, g.count <= Int.max - total,
                  let count = g.used, (0...g.count).contains(count) else { return nil }
            total += g.count; used += count
        }
        return total > 0 ? .init(allocated: used, total: total) : nil
    }
    var occupiedRAM: Double { occupied ? (cpuSite ? ramFraction ?? allocatedCompute : allocatedCompute) ?? 0 : 0 }
    private let cpuSite: Bool
    static func fraction(_ value: SchedulerAllocation?) -> Double? {
        guard let a = value?.allocated, let t = value?.total, a >= 0, t > 0 else { return nil }
        return min(1, Double(a) / Double(t))
    }
    /// Only a binding on this slot can light it. A sibling's jobs and their
    /// host RAM allocation are not evidence that this GPU is occupied.
    static func mode(for node: ClusterNode, slotUsed: Bool? = nil, jobsHeld: Bool = false) -> SiteState.Mode {
        if node.cityOutage { return .closed }
        guard node.status != .unknown else { return .unknown }
        let compute = node.kind == .cpu ? fraction(node.cpu) : slotUsed.map { $0 ? 1.0 : 0 }
        let memory = node.kind == .cpu ? fraction(node.memoryMB) : nil
        let peak = max(compute ?? -1, memory ?? -1)
        if peak <= 0 && !jobsHeld { return peak < 0 ? .unknown : .vacant }
        return peak >= 0.95 ? .lit : .half
    }
    init(_ node: ClusterNode, mode: SiteState.Mode? = nil) {
        (cpu, memory, jobs, status, chip) = (node.cpu, node.memoryMB, node.jobs, node.status, node.cpuHardware)
        hostTelemetry = node.hostTelemetry
        let condition = Self.outage(for: node)
        ruin = condition?.tier
        outage = condition?.code ?? (node.plannedMaintenance ? .maintenance : node.status == .drain ? .drained : nil)
        cpuSite = node.kind == .cpu
        cpuFraction = Self.fraction(cpu)
        ramFraction = Self.fraction(memory)
        let held = jobs.contains(where: \.holdsAllocation)
        self.mode = mode ?? Self.mode(for: node, jobsHeld: held)
        if cpuSite {
            hostAllocation = cpuFraction
            allocatedCompute = cpuFraction
        } else {
            hostAllocation = Self.units(node)?.share
            allocatedCompute = switch self.mode { case .lit: 1; case .vacant: 0; default: nil }
        }
        let used = CGFloat(allocatedCompute ?? 0), ram = CGFloat(cpuSite ? ramFraction ?? 0 : 0)
        let spare = (1 - used) * (1 - ram)
        load = SiteLoad(h: 1 - spare * spare, u: 0.7 * used + 0.3 * ram, wreck: 0)
    }
}
struct CityPlot: Identifiable, Sendable {
    fileprivate(set) var facts: SiteFacts
    let capacity: SiteCapacity
    fileprivate(set) var node: ClusterNode, bindingConfidence: BindingConfidence, gres: GPUResource?
    let gpuIndex, gpuCount: Int, plotID: String, x, y, w, d: CGFloat
    let landform: CivicLandform?
    var civicLandform: CivicLandform { landform! }
    var mode: SiteState.Mode { facts.mode }
    fileprivate(set) var buildings: [BuildingSpec]
    /// Which way this machine's island breaks when it dies.
    fileprivate(set) var breakOrder = 0
    let hasCrane: Bool, trees: [Tree], shops: [ShopSpec], isOODCivic, isDebugCivic: Bool
    init(node: ClusterNode, bindingConfidence: BindingConfidence = .hostOnly, gres: GPUResource? = nil,
         gpuIndex: Int, gpuCount: Int, plotID: String? = nil, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
         mode: SiteState.Mode, buildings: [BuildingSpec], hasCrane: Bool, trees: [Tree] = [], shops: [ShopSpec] = [], capacity: SiteCapacity? = nil) {
        facts = SiteFacts(node, mode: mode)
        self.capacity = capacity ?? SiteCapacity(node, slots: gpuCount, resource: gres ?? node.gres.first, fallback: CGSize(width: w, height: d))
        (self.node, self.bindingConfidence, self.gres) = (node, bindingConfidence, gres ?? node.gres.first)
        (self.gpuIndex, self.gpuCount) = (gpuIndex, gpuCount)
        let civic = node.kind == .cpu
        self.plotID = plotID ?? (civic ? CityAtlasLayout.civicPlotID(for: node)
            : gpuCount == 1 ? node.id : "\(node.id)-gpu\(gpuIndex)")
        (self.x, self.y, self.w, self.d) = (x, y, w, d)
        let form = civic ? CivicLandform(node, w, d) : nil
        landform = form
        (self.buildings, self.hasCrane, self.shops) = (buildings, hasCrane, shops)
        if let form { self.trees = trees.filter { tree in
            let p = CGPoint(x: tree.x - x, y: tree.y - y)
            return form.plateau(p, margin: 1) && !form.sockets.contains { $0.center.cityDistance(p) < $0.radius + 1.2 } }
        } else { self.trees = trees }
        isOODCivic = civic && Self.nodeMentions("ood", node)
        isDebugCivic = civic && Self.nodeMentions("debug", node) }
    private static func nodeMentions(_ word: String, _ node: ClusterNode) -> Bool {
        node.partitions.contains { $0.localizedCaseInsensitiveContains(word) } || node.name.localizedCaseInsensitiveContains(word) }
    var id: String { plotID }
    var isCivic: Bool { node.kind == .cpu }
    var footprint: CGRect { CGRect(x: x, y: y, width: w, height: d) }
    var civicArchetype: CivicArchetype { capacity.civic ?? CivicArchetype(node) }
    var civicCrystalCount: Int { Self.civicCrystalCount(node) }
    static func civicCrystalCount(_ node: ClusterNode) -> Int {
        let cores = (node.cpu?.total ?? 0) / 32, ram = (node.memoryMB?.total ?? 0) / 131_072
        return min(7, max(2, 2 + max(cores, ram))) }
    var wallLimitHeight: CGFloat { Self.wallLimitHeight(node.jobs) }
    fileprivate static func wallLimitHeight(_ jobs: [ClusterJob]) -> CGFloat {
        guard let limit = jobs.lazy.filter(\.holdsAllocation).compactMap(\.limitSeconds).filter({ $0 > 0 }).max() else { return 1 }
        // Three-hour time constant; continue past a twelve-hour reservation
        // without a tier jump or an unbounded roof over the neighboring lot.
        let scale = log1p(Double(limit) / 10_800) / log(5.0)
        return CGFloat(0.37 + 1.08 * Curve.extend(scale, headroom: 0.25)) }
    var lotCorner: (x: CGFloat, y: CGFloat) { (x + w - 1.2, y + d - 2.8) }
    var leaseCourt: CGPoint {
        let fractions: [CGFloat] = [0.68, 0.5, 0.82, 0.32, 0.18], origin = footprint.origin, courtY = y + d - min(4.8, d * 0.26)
        return fractions.cityFirst { u in
            let p = CGPoint(x: x + w * u, y: courtY), pad = p.citySquare(2.5)
            return buildings.contains { $0.footprint(at: origin).intersects(pad) } ? nil : p
        } ?? CGPoint(x: x + w * 0.53, y: y + d - 1.6) }
    var projectedRoofs: CGRect {
        buildings.reduce(CGRect.null) { $0.union(CityVoxelBuildings.worldBounds(plot: self, building: $1).projectedBounds) } }
    func screenBounds() -> CGRect { screenBounds(roofs: projectedRoofs) }
    func screenBounds(roofs: CGRect) -> CGRect { footprint.cityBox(0, CityScale.plotSlabHeight).projectedBounds.union(roofs) }
    func screenBounds(camera: CityCamera) -> CGRect { camera.placing(screenBounds()) } }
extension Array where Element == CGRect {
    mutating func appendParking(_ lots: [CityParkingLot], drivewayClearance: CGFloat = 0) {
        reserveCapacity(count + lots.count * 2)
        for lot in lots { append(lot.rect); append(lot.drivewayRect.cityInset(-drivewayClearance)) } } }
private extension AllocationLedger.Site {
    func scoped(_ node: ClusterNode) -> ClusterNode { var scoped = node
        scoped.jobs = jobs
        return scoped } }
struct CityBlock: Identifiable, Sendable {
    var facts: SiteFacts { SiteFacts(node) }
    fileprivate(set) var node: ClusterNode
    let district: CityDistrict, plotIDs: [String], bounds: (x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat)
    var id: String { district == .civic ? CityAtlasLayout.civicPlotID(for: node) : node.id }
    var footprint: CGRect { CGRect(x: bounds.x, y: bounds.y, width: bounds.w, height: bounds.d) } }
enum CityAtlasLayout { static let buildingHeightScale: CGFloat = 1.2
    private static let streetWidth = CityLocalStreetRole.width + 0.02
    fileprivate static let firstRowY: CGFloat = 94, firstBlockX: CGFloat = 84
    static let baselineBuildingCount = 3, baselineTreeCount = 3
    // Uniform lots permit an alley after the first row or column without a collision pass.
    private struct Grid { let columns, rows: Int, w, d, gap: CGFloat
        var width: CGFloat { CGFloat(columns) * w + CGFloat(columns - 1) * gap }
        var depth: CGFloat { CGFloat(rows) * d + CGFloat(rows - 1) * gap }
        func origin(_ i: Int, in row: CGPoint) -> CGPoint { CGPoint(x: row.x + CGFloat(i % columns) * (w + gap), y: row.y + CGFloat(i / columns) * (d + gap)) }
        func lanes(in block: CityBlock) -> [CityLine] {
            let r = block.footprint, x = r.minX + w + gap / 2, y = r.minY + d + gap / 2
            var lanes: [CityLine] = []
            if columns > 1 { lanes.append([(x, r.minY), (x, r.maxY)]) }
            if rows > 1 { lanes.append([(r.minX, y), (r.maxX, y)]) }
            return lanes.count == 2 && CityRandom.stringHash(block.id) & 1 != 0 ? [lanes[1]] : lanes } }
    static func place(snapshot: ClusterSnapshot) -> CityScape {
        let ledger = AllocationLedger(snapshot: snapshot), tiers = Dictionary(grouping: snapshot.nodes) { GPUTier(rawValue: $0.profile) }
        let ordered = (GPUTier.allCases.map(Optional.some) + [nil]).flatMap { tiers[$0, default: []].sorted(by: ClusterNode.nameOrder) }
        let groups = Dictionary(grouping: ordered, by: kind(for:))
        var plots: [CityPlot] = [], blocks: [CityBlock] = [], lanes: [String: [CityLine]] = [:], rows: [Range<Int>] = [], y = firstRowY, end: CGFloat?
        typealias Unit = (id: String, resource: GPUResource, style: DistrictStyle, capacity: SiteCapacity)
        typealias Lot = (node: ClusterNode, district: CityDistrict, gap: CGFloat, units: [Unit], grid: Grid)
        func reach(_ row: ArraySlice<Lot>) -> (depth: CGFloat, gap: CGFloat) {
            row.reduce((0, 0)) { (max($0.0, $1.grid.depth), max($0.1, $1.gap)) } }
        let lots: [Lot] = CityDistrict.allCases.filter { $0 != .civic }.flatMap { district in
            groups[district, default: []].map { node -> Lot in
                let hardware = gpuUnits(for: node), style = DistrictStyle.style(for: district)
                let units = hardware.map { id, resource -> Unit in
                    let base = DistrictStyle.style(for: kind(for: resource.profile))
                    let capacity = SiteCapacity(node, slots: hardware.count, resource: resource, fallback: base.size)
                    return (id, resource, base.sized(capacity.size), capacity) }
                let count = units.count, columns = count <= 1 ? 1 : count <= 4 ? 2 : 4
                return (node, district, style.rowGap, units, Grid(columns: columns, rows: max(1, (count + columns - 1) / columns),
                    w: units.lazy.map { $0.style.width }.max() ?? style.width, d: units.lazy.map { $0.style.depth }.max() ?? style.depth, gap: streetWidth)) } }
        // Neighbouring tiers share a boulevard, so the machines read as one downtown rather than a ladder of single lots.
        let alley = CityRoad.crossStreetVerge * 2
        func avenues(_ limit: CGFloat) -> (rows: [Range<Int>], width: CGFloat, depth: CGFloat) {
            var rows: [Range<Int>] = [], start = 0, used: CGFloat = 0, widest: CGFloat = 0, deep: CGFloat = 0
            func close(_ end: Int) { guard end > start else { return }
                let r = reach(lots[start..<end]); deep += r.depth + r.gap
                rows.append(start..<end); start = end; used = 0 }
            for (i, lot) in lots.enumerated() {
                if i > start, used + alley + lot.grid.width > limit { close(i) }
                used += (i > start ? alley : 0) + lot.grid.width; widest = max(widest, used) }
            close(lots.count)
            return (rows, widest, deep - (rows.last.map { reach(lots[$0]).gap } ?? 0)) }
        var run: CGFloat = -alley
        let limits = lots.map { lot -> CGFloat in run += alley + lot.grid.width; return run }
        let plan = limits.map { limit -> (rows: [Range<Int>], span: CGFloat) in let plan = avenues(limit + 0.001)
            return (plan.rows, bay(snapshot.cpuNodes, below: CGSize(width: plan.width, height: plan.depth)).span) }.min { $0.span < $1.span }?.rows ?? []
        for row in plan {
            let first = blocks.count
            var origin = CGPoint(x: firstBlockX, y: y), depth: CGFloat = 0
            for (node, district, _, units, grid) in lots[row] {
                let count = units.count, block = CityBlock(node: node, district: district, plotIDs: units.map { $0.id }, bounds: (origin.x, y, grid.width, grid.depth))
                for (i, unit) in units.enumerated() {
                    let (id, resource, style, capacity) = unit, site = ledger.sites[id]!, p = grid.origin(i, in: origin)
                    let scale = CityPlot.wallLimitHeight(site.jobs), base = buildings(style, id)
                    let masses = scale == 1 ? base : base.map { $0.withHeight(scale) }
                    plots.append(.init(node: site.scoped(node), bindingConfidence: site.binding, gres: resource,
                        gpuIndex: i + 1, gpuCount: count, plotID: id, x: p.x, y: p.y, w: style.width, d: style.depth, mode: site.mode, buildings: masses, hasCrane: style.hasCrane,
                        trees: trees(style, id, p, masses), shops: shops(style, id, p, base), capacity: capacity)) }
                blocks.append(block)
                if count > 1 { lanes[block.id] = grid.lanes(in: block) }
                origin.x += grid.width + alley
                depth = max(depth, grid.depth) }
            rows.append(first..<blocks.count)
            end = y + depth
            y += depth + reach(lots[row]).gap }
        placeRadar(in: &plots)
        let gate = placeCivicQuarter(nodes: snapshot.cpuNodes, allocations: ledger, gpuRowsEndY: end, plots: &plots, blocks: &blocks)
        let gpu = blocks.flatMap { lanes[$0.id] ?? [] }, civic = civicStreets(blocks: blocks, worksGate: gate)
        return CityScape(plots: plots, blocks: blocks, allocations: ledger, streets: (gpu, civic),
                         grid: roadGrid(rows.map { blocks[$0] }, lanes, end, gate != nil), worksGate: gate) }
    fileprivate typealias RoadGrid = (roads: [CityRoad], boulevardYs: [CGFloat], loops: [CityLine])
    private static func roadGrid(_ rows: [ArraySlice<CityBlock>], _ lanes: [String: [CityLine]], _ end: CGFloat?, _ civic: Bool) -> RoadGrid {
        guard let end else { return ([], [], []) }
        let spine = CityBridge.centerX, south = end + (civic ? 3 : CityRoad.boulevardVerge)
        let ys = rows.map { $0.first!.footprint.minY - CityRoad.boulevardVerge } + [south]
        let eastEdges = [spine] + rows.map { $0.last!.footprint.maxX + CityRoad.crossStreetVerge } + [spine]
        var roads: [CityRoad] = [], perimeter: CityLine = [(spine, ys[0])], loops: [CityLine] = []
        func road(_ a: CityPair, _ b: CityPair, _ half: CGFloat, _ kind: CityRoad.Kind) { roads.append(.init(points: [a, b], halfWidth: half, kind: kind)) }
        let boulevard = CityRoad.boulevardHalfWidth, lane = CityLocalStreetRole.block.halfWidth
        for (i, y) in ys.enumerated() { let half = civic && i == rows.count ? CityRoad.civicSouthHalfWidth : boulevard
            road((spine, y), (max(eastEdges[i], eastEdges[i + 1]), y), half, .boulevard) }
        road((spine, ys[0]), (spine, south), boulevard, .boulevard)
        for (i, row) in rows.enumerated() { var west = spine
            let north = ys[i], south = ys[i + 1]
            for block in row { let r = block.footprint, east = r.maxX + CityRoad.crossStreetVerge
                road((east, north), (east, south), CityRoad.crossStreetHalfWidth, .crossStreet)
                loops.append([(west, north), (east, north), (east, south), (west, south), (west, north)])
                for line in lanes[block.id] ?? [] {
                    let (x, y) = line[0], vertical = x == line[1].0, start = vertical ? (x, north) : (west, y), finish = vertical ? (x, south) : (east, y)
                    road(start, line[0], lane, .connector)
                    road(line[1], finish, lane, .connector)
                    loops.append([start, finish, (east, south), vertical ? (east, north) : (west, south), start]) }
                west = east }
            perimeter += [(west, north), (west, south)] }
        return (roads, ys, [perimeter + [(spine, south), (spine, ys[0])]] + loops) }
    private typealias Bay = (sites: [(node: ClusterNode, capacity: SiteCapacity)], corners: [CGPoint], span: CGFloat)
    /// The city stands on a headland and its islands gather around the shore, down both flanks and out in front.
    /// `span` is the camera distance the whole arrangement needs.
    private static func bay(_ nodes: [ClusterNode], below city: CGSize) -> Bay {
        let style = DistrictStyle.style(for: .civic)
        let sites = nodes.sorted(by: ClusterNode.nameOrder).map {
            (node: $0, capacity: SiteCapacity($0, slots: 1, resource: nil, fallback: style.size)) }
        // Under inverse projection a change in height shifts BOTH ground axes by raySlope * dz.
        // A risen island's halls must clear the deck of a grounded one behind it.
        let skirt = sites.lazy.map { CivicLandform.Kind($0.node.cpuHardware).skirt }.max() ?? 0
        let ranked = sites.indices.sorted { a, b in let p = sites[a].capacity.size, q = sites[b].capacity.size
            return p.height != q.height ? p.height > q.height : p.width != q.width ? p.width > q.width : a < b }
        let town = CGRect(x: firstBlockX, y: firstRowY, width: city.width, height: city.height), inland = town.cityInset(-CityBay.headland)
        // A machine is hidden only along the sightline, so neighbours on either side of it may stand close.
        let sight = LandingSite.sightline * IsoProjection.raySlope, eaves = 7 * IsoProjection.raySlope
        func blocks(_ a: CGRect, _ b: CGRect, _ toward: CGFloat, _ away: CGFloat) -> Bool {
            max(b.minX - a.maxX, b.minY - a.maxY, -away) < min(b.maxX - a.minX, b.maxY - a.minY, toward) }
        let axis = town.midX - town.midY, step: CGFloat = 3
        var placed: [CGRect] = [], corners = [CGPoint](repeating: .zero, count: sites.count)
        var left = town.minX - town.maxY, right = town.maxX - town.minY, foot = town.maxX + town.maxY
        for i in ranked { let size = sites[i].capacity.size
            func swept(_ p: CGPoint) -> CGRect { CGRect(x: p.x - skirt - 1, y: p.y - skirt - 1,
                width: size.width + skirt + 2 + max(skirt, LandingSite.eastReach), height: size.height + skirt + 2 + max(skirt, LandingSite.southReach)) }
            var best = CGPoint.zero, score = CGFloat.infinity
            for row in 0..<110 { for column in 0..<110 {
                let p = CGPoint(x: firstBlockX + CGFloat(column) * step, y: firstRowY + CGFloat(row) * step), r = swept(p)
                guard r.minX >= inland.maxX || r.minY >= inland.maxY || town.isEmpty else { continue }
                let l = min(left, r.minX - r.maxY), h = max(right, r.maxX - r.minY), f = max(foot, r.maxX + r.maxY)
                // Grow the picture evenly, then keep to the city's own shore, balanced about its axis.
                let frame = max((h - l) * IsoProjection.s, (f - town.minX - town.minY + 34) * IsoProjection.fy * 1.13)
                let cost = frame + 0.9 * town.cityDistance(to: r.cityCenter) + 0.25 * abs(r.midX - r.midY - axis) + abs(max(h - axis, 0) - max(axis - l, 0)) * 0.6
                guard cost < score, town.isEmpty || !blocks(r, town, 0, eaves), !placed.contains(where: { blocks($0, r, sight, sight) }) else { continue }
                (best, score) = (p, cost) } }
            corners[i] = best
            let r = swept(best)
            placed.append(r)
            (left, right, foot) = (min(left, r.minX - r.maxY), max(right, r.maxX - r.minY), max(foot, r.maxX + r.maxY)) }
        let best = (corners: corners, span: max((right - left) * IsoProjection.s, (foot - town.minX - town.minY + 34) * IsoProjection.fy * 1.13))
        return (sites, best.corners, best.span) }
    private static func placeCivicQuarter(nodes: [ClusterNode], allocations: AllocationLedger, gpuRowsEndY: CGFloat?,
                                          plots: inout [CityPlot], blocks: inout [CityBlock]) -> CGPoint? {
        guard !nodes.isEmpty else { return nil }
        let width = (blocks.lazy.map { $0.footprint.maxX }.max() ?? firstBlockX) - firstBlockX
        let (sites, corners, _) = bay(nodes, below: CGSize(width: width, height: gpuRowsEndY.map { $0 - firstRowY } ?? 0))
        let y = gpuRowsEndY.map { $0 + DistrictStyle.style(for: .civic).rowGap } ?? firstRowY
        for (index, siteSpec) in sites.enumerated() {
            let node = siteSpec.node, capacity = siteSpec.capacity, x = corners[index].x, y = corners[index].y
            let w = capacity.size.width, d = capacity.size.height
            let id = civicPlotID(for: node), site = allocations.sites[id]!, archetype = capacity.civic!
            // On small decks the silo reaches the promenade. Keep the tree in
            // the opposite corner rather than planting through the silo wall.
            let right = CGPoint(x: w - 2, y: d - 1.5)
            let treeY = archetype.silo.footprint.cityInset(-1).contains(right) ? 1.5 : right.y
            var trees = [Tree(x: x + 2, y: y + right.y, size: 0.4), Tree(x: x + right.x, y: y + treeY, size: 0.4)]
            if archetype.hasCourt { trees.append(.init(x: x + 11, y: y + 8.5, size: Tree.plotSizes.upperBound)) }
            let buildings = (archetype.halls + [archetype.silo]).map {
                BuildingSpec(ox: $0.x, oy: $0.y, bw: $0.w, bd: $0.d, h: $0.h + CivicArchetype.slabHeight, crackSeed: false, facade: $0.facade) }
            plots.append(.init(node: site.scoped(node), gpuIndex: 1, gpuCount: 1, plotID: id, x: x, y: y, w: w, d: d,
                                  mode: site.mode, buildings: buildings, hasCrane: false, trees: trees, capacity: capacity))
            blocks.append(.init(node: node, district: .civic, plotIDs: [id], bounds: (x, y, w, d))) }
        return CGPoint(x: CityBridge.centerX, y: y - 4) }
    private static func civicStreets(blocks: [CityBlock], worksGate: CGPoint?) -> [CityLine] { guard let worksGate else { return [] }
        let entries = blocks.lazy.filter { $0.district == .civic }.map { b in let y = max(b.bounds.y, worksGate.y + 4)
            return (b.bounds.x + b.bounds.w / 2, y - (y - 4 != worksGate.y ? streetWidth : 4)) }
        let streets = Dictionary(grouping: entries, by: { $0.1 }).sorted { $0.key < $1.key }.map { y, row in
            [(worksGate.x, y)] + row.sorted { $0.0 < $1.0 } }
        return streets.count > 1 ? streets + [streets.map { $0[0] }] : streets }
    fileprivate static func lampPositions(_ roads: [(polyline: CityLine, halfWidth: CGFloat)], _ arterials: [CityRoad],
                                      _ plots: [CityPlot], _ network: CityRoadNetwork, _ parkingLots: [CityParkingLot], _ world: CityWorldLayout) -> CityLine {
        let foot = CityWorldLayout.lampFootprint(.zero).width / 2 + 0.05, slabs = plots.map(\.footprint)
        var keepouts = network.crosswalks.map { $0.band.cityInset(-0.9) }
        keepouts.appendParking(parkingLots, drivewayClearance: 0.8)
        keepouts.append(CityBridge.natureClearance)
        let crossing = CityBridge.crossing
        var lamps: [CGPoint] = []
        func clearance(_ p: CGPoint, arterial: Bool) -> CGFloat {
            let point = p.cityPair, distance = slabs.lazy.map { $0.cityDistance(to: p) }.min() ?? .infinity
            guard distance >= 0.4, !keepouts.contains(where: { $0.contains(p) }), world.surface(for: CityWorldLayout.lampFootprint(p)) == .activeSidewalk,
                  cityPolylineDistance(point, crossing) >= CityBridge.halfWidth + foot,
                  roads.allSatisfy({ cityPolylineDistance(point, $0.polyline) >= $0.halfWidth + foot }),
                  !arterial || lamps.allSatisfy({ $0.cityDistance(p) >= 4 }) else { return -1 }
            return distance }
        func place(_ center: CGPoint, _ normal: CGVector, _ side: CGFloat, arterial: Bool) {
            let a = center.cityShift(normal, side), d0 = clearance(a, arterial: arterial)
            if arterial && d0 >= 0 { lamps.append(a); return }
            let b = center.cityShift(normal, -side), d1 = clearance(b, arterial: arterial)
            if max(d0, d1) >= 0 { lamps.append(d0 >= d1 ? a : b) } }
        let localStreets = roads.dropLast(arterials.count)
        for (i, street) in localStreets.enumerated() { let reach = street.halfWidth + 0.33
            cityRoadStations(street.polyline, spacing: 6, endClearance: 1) { center, normal in
                place(center, normal, i.isMultiple(of: 2) ? -reach : reach, arterial: false) } }
        let junctions = arterials.flatMap(\.points) + localStreets.compactMap { $0.polyline.first }
        var index = 0
        for road in arterials where road.kind != .connector {
            for (a, b) in road.points.cityEdges where hypot(b.0 - a.0, b.1 - a.1) > 14 {
                cityRoadStations([a, b], spacing: 14, first: 7, endClearance: 7) { center, normal in
                    index += 1
                    guard junctions.allSatisfy({ hypot($0.0 - center.x, $0.1 - center.y) >= road.halfWidth + 3 }) else { return }
                    let reach = road.halfWidth + 0.33
                    place(center, normal, index.isMultiple(of: 2) ? reach : -reach, arterial: true) } } }
        lamps.append(contentsOf: parkingLots.lazy.flatMap(\.lampPositions).filter { world.surface(for: CityWorldLayout.lampFootprint($0)) == .activePlaza })
        return lamps.map(\.cityPair) }
    static func kind(for node: ClusterNode) -> CityDistrict { node.kind == .cpu ? .civic : kind(for: node.profile) }
    private static func kind(for profile: String) -> CityDistrict {
        switch GPUTier(rawValue: profile) {
        case .h200: .metropolis; case .rtxpro6000: .large
        case .a100, .l40s: .mid
        case .l4: .town
        case .mig, .other, nil: .hamlet } }
    fileprivate static func civicPlotID(for node: ClusterNode) -> String { "\(node.id)-cpu" }
    static func firstPlotID(for node: ClusterNode) -> String? { if node.kind == .cpu { return civicPlotID(for: node) }
        guard let resource = node.gres.first(where: { $0.count > 0 }) else { return nil }
        return plotID(for: node, resource: resource, ordinal: 1) }
    fileprivate static func gpuUnits(for node: ClusterNode) -> [(String, GPUResource)] {
        node.gres.flatMap { resource in
            (0..<max(0, resource.count)).map { (plotID(for: node, resource: resource, ordinal: $0 + 1), resource) } } }
    static func plotIDs(for node: ClusterNode) -> [String] { node.kind == .cpu ? [civicPlotID(for: node)] : gpuUnits(for: node).map { $0.0 } }
    fileprivate static func plotID(for node: ClusterNode, resource: GPUResource, ordinal: Int) -> String {
        if let first = node.gres.first, resource == first { return node.gres.count == 1 && resource.count == 1 ? node.id : "\(node.id)-gpu\(ordinal)" }
        return "\(node.id)-\(resource.gpuType)-gpu\(ordinal)" }
    private static func tiers(for height: CGFloat) -> [Tier] {
        guard height >= 6.5 else { return [.init(f0: 0, f1: 1, inset: 0)] }
        let first: CGFloat = 0.54, second: CGFloat = height >= 9 ? 0.84 : 1
        let inset = CityScale.world(CityScale.humanShoulderTexels), top = inset * 2
        var tiers = [Tier(f0: 0, f1: first, inset: 0), Tier(f0: first, f1: second, inset: inset)]
        if height >= 9 { tiers.append(.init(f0: second, f1: 1, inset: top)) }
        return tiers }
    private static func trees(_ style: DistrictStyle, _ plotID: String, _ p: CGPoint, _ buildings: [BuildingSpec]) -> [Tree] {
        let footprints = buildings.map { $0.footprint(at: p) }, sizes = Tree.plotSizes
        var random = CityRandom.Mulberry32(seed: CityRandom.stringHash(plotID) ^ 0x5452_4545)
        let target = style.treeTarget.lowerBound + Int(random.next() * Double(style.treeTarget.count))
        var result: [Tree] = []
        for _ in 0..<(target * 24) where result.count < target {
            let x = p.x + 0.25 + CGFloat(random.next()) * (style.width - 0.5), y = p.y + 0.25 + CGFloat(random.next()) * (style.depth - 0.5)
            guard !footprints.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) else { continue }
            let size = sizes.lowerBound + CGFloat(random.next()) * (sizes.upperBound - sizes.lowerBound)
            let tree = Tree(x: x, y: y, size: size)
            // A trunk between two close facades must leave a body-wide
            // passage beside it. Keep sampling the plot for an open site.
            let clearance = CityVoxelTree.model(for: tree).trunkRadius(tree) + 2 * CGFloat(Locomotion.Kind.civilian.trait.radius)
            if footprints.count(where: { $0.cityDistance(to: CGPoint(x: x, y: y)) < clearance }) < 2 {
                result.append(tree)
            }
        }
        for i in result.indices { result[i].revealStage = CityDensity.revealStage(index: i, baseline: baselineTreeCount, total: result.count) }
        return result }
    private static func buildings(_ style: DistrictStyle, _ id: String) -> [BuildingSpec] {
        let cellW = (style.width - 2) / CGFloat(style.columns), cellD = (style.depth - 2) / CGFloat(style.rows)
        let seed = CityRandom.stringHash(id), facades = style.facadeFamilies
        func origin(_ index: Int, _ cell: CGFloat, _ size: CGFloat, _ draw: Double) -> CGFloat {
            let start = 1 + CGFloat(index) * cell, jitter = CGFloat((draw - 0.5) * 0.30) * cell
            return min(max(start, start + (cell - size) / 2 + jitter), start + cell - size) }
        var result = (0..<style.count).map { i -> BuildingSpec in
            var rng = CityRandom.Mulberry32(seed: (seed ^ UInt32(i)) &* 0x9E37_79B9)
            // The plant, service wing and office have fixed envelopes for identical hardware.
            // A job can grow a building; renaming a host or moving the camera cannot.
            let rank = CGFloat((i + 1) % baselineBuildingCount) / CGFloat(baselineBuildingCount - 1)
            let w = cellW * (0.79 + 0.08 * rank), d = cellD * (0.84 - 0.08 * rank)
            let x = origin(i % style.columns, cellW, w, rng.next()), y = origin(i / style.columns, cellD, d, rng.next())
            let h = (style.low + rank * (style.high - style.low)) * buildingHeightScale
            let crack = rng.next() < 0.25, levels = tiers(for: h), facade = facades[Int(rng.next() * Double(facades.count))]
            return BuildingSpec(ox: x, oy: y, bw: w, bd: d, h: h, crackSeed: crack, facade: facade, tiers: levels) }
        let shortest = result.indices.min { result[$0].h < result[$1].h }
        let tallest = result.indices.max { result[$0].h < result[$1].h }
        for i in result.indices { let b = result[i], prefix = "\(id)-fixture-\(i)"
            func draw(_ key: String) -> Double { fixtureSeed("\(prefix)-\(key)") }
            func mount(_ key: String, _ gap: CGFloat, _ make: (CGFloat, CGFloat) -> RoofFixture) {
                let inset = b.tiers.last?.inset ?? 0
                result[i].fixtures.append(make(fixtureOffset(key, "x", b.bw / 2 - inset - gap),
                                               fixtureOffset(key, "y", b.bd / 2 - inset - gap))) }
            if i == tallest, b.h >= CityScale.roofMast.threshold {
                result[i].fixtures.append(.antennaMast(height: CityScale.roofMast.height)) }
            if draw("ac") < 0.55 { for n in 0..<(draw("ac-count") < 0.5 ? 1 : 2) { mount("\(prefix)-ac-\(n)", 0.45, RoofFixture.acUnit) } }
            let stack = "\(id)-smokestack"
            if i == shortest, i != tallest { mount(stack, 0.4, RoofFixture.smokestack) } }
        return result }
    private static func fixtureOffset(_ key: String, _ axis: String, _ reach: CGFloat) -> CGFloat {
        CGFloat(fixtureSeed("\(key)-\(axis)") * 2 - 1) * max(0, reach) }
    private static func fixtureSeed(_ input: String) -> Double {
        let seed = CityRandom.stringHash(input), mix = (seed ^ (seed >> 16)) &* 0x85EB_CA6B, hash = (mix ^ (mix >> 13)) &* 0xC2B2_AE35
        return Double(hash ^ (hash >> 16)) / Double(UInt32.max) }
    private static func shops(_ style: DistrictStyle, _ id: String, _ p: CGPoint, _ buildings: [BuildingSpec]) -> [ShopSpec] {
        let kinds = ShopKind.allCases
        var shops: [ShopSpec] = []
        for (i, b) in buildings.enumerated() where b.h <= 6 && fixtureSeed("\(id)-shop-\(i)") < style.shopChance {
            func draw(_ key: String) -> Double { fixtureSeed("\(id)-shop-\(key)-\(i)") }
            let face = draw("face") < 0.5, t = CGFloat(draw("door")), kind = kinds[Int(draw("kind") * Double(kinds.count)) % kinds.count]
            shops.append(.init(kind: kind, x: p.x + b.ox + (face ? b.bw : t * b.bw), y: p.y + b.oy + (face ? t * b.bd : b.bd), facingX: face, accent: Int(draw("accent") * 4)))
            if shops.count == 2 { break } }
        return shops }
    static func plazas(plots: [CityPlot], blocks: [CityBlock], roads: [(polyline: CityLine, halfWidth: CGFloat)]) -> [CityPlaza] {
        let strips = CitySceneStaticPaths.ProjectedCullIndex(bounds: roads.flatMap { road in
            road.polyline.cityEdges.map { CGRect.citySpan(CGPoint(city: $0), CGPoint(city: $1)).cityInset(-road.halfWidth - 0.3) }
        }, cellSize: 12)
        let basin = CityPlaza.fountainRadius, cart = CityPlaza.cartRadius, pitch = basin + cart + 0.12
        let offsets: [CityPair] = [(pitch, 1.05), (-pitch, 1.05), (1.05, pitch), (1.05, -pitch)], byID = Dictionary(uniqueKeysWithValues: plots.map { ($0.id, $0) })
        return blocks.compactMap { block in
            guard block.district != .civic else { return nil }
            return block.plotIDs.sorted().cityFirst { id in
                guard let plot = byID[id], plot.node.id == block.node.id, plot.w > 5, plot.d > 5 else { return nil }
                let slab = plot.footprint
                let obstacles = plot.buildings.map { $0.footprint(at: slab.origin).cityInset(-0.3) } + strips.indices(intersecting: slab).map { strips.bounds[$0] }
                let candidates = cityGrid(0...6, around: slab.cityCenter) { i, j in
                    CGPoint(x: plot.x + 1.8 + (plot.w - 3.6) * CGFloat(i) / 6, y: plot.y + 1.8 + (plot.d - 3.6) * CGFloat(j) / 6) }
                return candidates.lazy.filter { !obstacles.contains(where: $0.citySquare(basin).intersects) }.cityFirst { p in
                    offsets.cityFirst { dx, dy in
                        let center = CGPoint(x: p.x + dx, y: p.y + dy), rect = center.citySquare(cart)
                        return slab.contains(rect) && !obstacles.contains(where: rect.intersects)
                            ? CityPlaza(blockID: block.id, x: p.x, y: p.y, cart: center) : nil } } } } }
    private static func placeRadar(in plots: inout [CityPlot]) {
        var best: (plot: Int, building: Int, key: (CGFloat, String, Int))?
        for (i, plot) in plots.enumerated() { for (j, building) in plot.buildings.enumerated() { let key = (-building.h, plot.id, j)
                if best == nil || key < best!.key { best = (i, j, key) } } }
        guard let (i, j, _) = best else { return }
        let roof = plots[i].buildings[j], inset = (roof.tiers.last?.inset ?? 0) + 0.6, prefix = "\(plots[i].id)-radar"
        plots[i].buildings[j].fixtures.append(.radarDish(dx: fixtureOffset(prefix, "x", roof.bw / 2 - inset),
                                                        dy: fixtureOffset(prefix, "y", roof.bd / 2 - inset))) } }
struct CityScape: Sendable { let layoutID = UUID()
    private(set) var observationID = UUID()
    private(set) var plots, sortedPlots: [CityPlot], allocations: AllocationLedger
    private let drawOrder: [Int]
    func groundZ(x: CGFloat, y: CGFloat) -> CGFloat { worldLayout.podiumContains(CGPoint(x: x, y: y)) ? CityScale.plotSlabHeight : 0.05 }
    var runningJobs: [ClusterJob] { allocations.jobs }
    var hostRAM_MB: Int {
        var seen = Set<String>()
        return plots.reduce(0) { sum, plot in
            seen.insert(plot.node.name).inserted ? sum + max(0, plot.facts.memory?.total ?? 0) : sum
        }
    }

    private(set) var blocks: [CityBlock]
    let localStreets: [CityLine], localStreetRoles: [CityLocalStreetRole], arterials: [CityRoad], roadNetwork: CityRoadNetwork, parkingLots: [CityParkingLot]
    let parkingLotSpots, parkingBays: [CityParkingSpot], lamps: CityLine, avenue: CityLine, worksGate: CGPoint?
    let ambientTraffic: CityVehicleSystem.AmbientTraffic, trafficControl: CityTrafficControl
    var bridgeDeck: CGRect { CityBridge.deck }
    // The lintel spans both piers in projection, not at walking height.
    var worksGateBox: CityWorldBox? { worksGate.map { .init(x: $0.x - 1.6, y: $0.y - 0.25, w: 3.2, d: 0.5, z1: 3) } }
    var river: CityLine { Self.riverPolygon() }
    let plazas: [CityPlaza], worldLayout: CityWorldLayout, groundBounds: CGRect
    private let entryPaths: [String: CityLine]
    fileprivate init(plots: [CityPlot], blocks: [CityBlock], allocations: AllocationLedger, streets: (gpu: [CityLine], civic: [CityLine]),
                     grid: CityAtlasLayout.RoadGrid, worksGate: CGPoint?) {
        // Machines of one model break differently. Their order within the model picks the break, so no two neighbours repeat.
        var plots = plots, seen: [CivicLandform.Kind: Int] = [:]
        for i in plots.indices.filter({ plots[$0].isCivic }).sorted(by: { ClusterNode.nameOrder(plots[$0].node, plots[$1].node) }) {
            let kind = plots[i].civicLandform.kind, order = seen[kind, default: 0]
            seen[kind] = order + 1
            plots[i].breakOrder = order + CivicLandform.Kind.allCases.firstIndex(of: kind)! * 2 }
        (self.plots, self.blocks, self.allocations, self.worksGate) = (plots, blocks, allocations, worksGate)
        let depths = plots.lazy.map { IsoProjection.sortKey(x: $0.x, y: $0.y) }
        let order = depths.indices.sorted { depths[$0] < depths[$1] }
        (drawOrder, sortedPlots) = (order, order.map { plots[$0] })
        let lines = streets.gpu + streets.civic
        let roles = Array(repeating: CityLocalStreetRole.block, count: streets.gpu.count) + Array(repeating: .civic, count: streets.civic.count)
        (localStreets, localStreetRoles, arterials) = (lines, roles, grid.roads)
        var spine = CityBridge.crossing + grid.boulevardYs.dropFirst().map { (CityBridge.centerX, $0) }
        if let worksGate, worksGate.y > (spine.last?.1 ?? 0) { spine.append(worksGate.cityPair) }
        avenue = spine
        let network = CityRoadNetwork(avenue: spine, arterials: grid.roads, localStreets: lines, localStreetRoles: roles)
        (roadNetwork, trafficControl, ambientTraffic) = (network, .init(network: network),
            .init(routes: [spine + spine.reversed().dropFirst()] + grid.loops, network: network))
        let valley = CityBay(plots: plots, gate: worksGate, streets: grid.boulevardYs), ground = CitySceneStaticPaths.groundBounds(plots: plots, bay: valley)
        let lots = CityParkingGeometry.lots(blocks: blocks, plots: plots, roads: grid.roads, network: network, terrain: ground, chasm: valley)
        let routes = CityPathGraph.RoadTree(network: network, origin: CityBridge.join)
        (parkingLots, parkingLotSpots, parkingBays) = (lots, CityParkingGeometry.stalls(in: lots, routes: routes),
            CityParkingGeometry.bays(network: network, lots: lots, routes: routes, chasm: valley))
        let world = CityWorldLayout(plots: plots, network: network, lots: lots, river: Self.riverPolygon(), valley: valley)
        let roads = zip(lines, roles).map { ($0.0, $0.1.halfWidth) } + grid.roads.map { ($0.points, $0.halfWidth) }
        (groundBounds, worldLayout) = (ground, world)
        lamps = CityAtlasLayout.lampPositions(roads, grid.roads, plots, network, lots, world)
        plazas = CityAtlasLayout.plazas(plots: plots, blocks: blocks, roads: roads)
        entryPaths = Dictionary(uniqueKeysWithValues: plots.compactMap { plot in
            Self.entryPath(to: plot, routes: routes).map { (plot.id, $0) } }) }
    func entryPath(for plotID: String) -> CityLine? { entryPaths[plotID] }
    func localStreetHalfWidth(_ index: Int) -> CGFloat { localStreetRoles.indices.contains(index) ? localStreetRoles[index].halfWidth : CityLocalStreetRole.civic.halfWidth }
    struct RiverStation: Sendable { let s, x, y, west, east: CGFloat }
    static let riverStationCount = 61
    static let riverIslandRange: ClosedRange<CGFloat> = 0.66...0.75, riverLagoonRange: ClosedRange<CGFloat> = 0.76...0.93

    private static func riverCalm(_ s: CGFloat) -> CGFloat { Curve.ss(0.31, 0.22, s) + Curve.ss(0.66, 0.74, s) }
    private static func riverEndTaper(_ s: CGFloat) -> CGFloat { Curve.ss(0, 0.06, s) * Curve.ss(1, 0.94, s) }
    static func riverIslandHalfLens(_ s: CGFloat) -> CGFloat { let range = riverIslandRange
        guard range.contains(s) else { return 0 }
        return 2.5 * sin(.pi * (s - range.lowerBound) / (range.upperBound - range.lowerBound)) }
    static let riverIslandLateral: CGFloat = 5
    static func riverCenter(_ s: CGFloat) -> (x: CGFloat, y: CGFloat) { let y = 28 + 112 * s, wave = 6 * sin(2 * .pi * 1.5 * s + 0.9) + 2.5 * sin(2 * .pi * 3.3 * s + 2.1)
        return (158 - y + wave * riverCalm(s) * riverEndTaper(s) - 6 * CityBridge.narrows(atRiverY: y), y) }
    static func riverHalfWidth(_ s: CGFloat) -> CGFloat { let shaped = riverCalm(s) * riverEndTaper(s), braid = 2.5 * Curve.ss(0.66, 0.69, s) * Curve.ss(0.75, 0.72, s)
        return 10 + (2.2 * sin(2 * .pi * 2.6 * s + 4.0) + braid) * shaped
            - 4 * CityBridge.narrows(atRiverY: 28 + 112 * s) }
    static func riverLagoonBulge(_ s: CGFloat) -> CGFloat { 8 * Curve.ss(0.76, 0.82, s) * Curve.ss(0.93, 0.88, s) }
    static func riverEastBank(_ s: CGFloat) -> CGFloat { riverHalfWidth(s) + riverLagoonBulge(s) }
    static let riverStations: [RiverStation] = (0..<riverStationCount).map { index in
        let s = CGFloat(index) / CGFloat(riverStationCount - 1), center = riverCenter(s), half = riverHalfWidth(s)
        return RiverStation(s: s, x: center.x, y: center.y, west: -half, east: half + riverLagoonBulge(s)) }
    static func riverPoint(_ s: CGFloat, lateral: CGFloat) -> (x: CGFloat, y: CGFloat) { let center = riverCenter(s)
        return (center.x + lateral, center.y) }
    private static let banks = riverStations.cityRibbon({ ($0.x + $0.west, $0.y) }, { ($0.x + $0.east, $0.y) })
    static func riverPolygon() -> CityLine { banks }
    private static let island: CityLine = {
        let samples = riverStations.compactMap { station -> (x: CGFloat, y: CGFloat, half: CGFloat)? in
            let half = riverIslandHalfLens(station.s)
            return half > 0.15 ? (station.x + riverIslandLateral, station.y, half) : nil }
        return samples.cityRibbon({ ($0.x - $0.half, $0.y) }, { ($0.x + $0.half, $0.y) }) }()
    static func riverIslandPolygon() -> CityLine { island }
    // Activity updates reuse all of the atlas geometry.
    static func geometrySignature(of snapshot: ClusterSnapshot) -> String {
        (snapshot.nodes + snapshot.cpuNodes).sorted(by: ClusterNode.nameOrder).map { node in if node.kind == .cpu { let cores = node.cpu?.total
                let chip = node.cpuHardware.map { "\($0.vendor)|\($0.microarchitecture)|\($0.physicalCores)|\($0.isa.joined(separator: ","))" } ?? ""
                return "\(node.name)|cpu|c\(cores ?? -1)|m\(node.memoryMB?.total ?? -1)|\(CivicArchetype(node).rawValue)|\(chip)" }
            let resources = node.gres.map { "\($0.gpuType):\($0.vramGB):\($0.count)" }.joined(separator: ",")
            return "\(node.name)|\(node.profile)|\(resources)|\(node.memoryMB?.total ?? 0)|\(node.cpu?.total ?? 0)"
        }.joined(separator: "\n") }
    func updatingActivity(from snapshot: ClusterSnapshot) -> CityScape { var city = self
        city.observationID = UUID()
        city.allocations = AllocationLedger(snapshot: snapshot, previous: allocations)
        let nodes = Dictionary(uniqueKeysWithValues: (snapshot.nodes + snapshot.cpuNodes).lazy.map { ($0.id, $0) })
        precondition(city.allocations.sites.count == plots.count && nodes.count == blocks.count, "CityScape activity updates require matching topology.")
        for i in plots.indices { var plot = plots[i]
            let site = city.allocations.sites[plot.id]!
            let scale = plot.isCivic ? 1 : CityPlot.wallLimitHeight(site.jobs) / plot.wallLimitHeight
            (plot.node, plot.bindingConfidence, plot.gres) = (site.scoped(nodes[plot.node.id]!), site.binding, site.resource)
            plot.facts = SiteFacts(plot.node, mode: site.mode)
            if scale != 1 { plot.buildings = plot.buildings.map { $0.withHeight(scale) } }
            city.plots[i] = plot }
        city.sortedPlots = drawOrder.map { city.plots[$0] }
        for i in blocks.indices { city.blocks[i].node = nodes[blocks[i].node.id]! }
        return city }
    static func build(snapshot: ClusterSnapshot) -> CityScape { CityAtlasLayout.place(snapshot: snapshot) }
    private static func entryPath(to plot: CityPlot, routes: CityPathGraph.RoadTree) -> CityLine? {
        var options: [(rank: (CGFloat, Int, CGFloat, CGFloat), road: CGPoint, curb: CGPoint)] = []
        let slab = plot.footprint, center = slab.cityCenter, layer: CityRoadNetwork.Layer = plot.isCivic ? .civic : .city
        for road in routes.network.segments where road.isGrid && road.layer == layer {
            let along = road.station(center), gap = road.gap(to: slab)
            guard road.range.contains(along), gap >= road.half - 0.001, gap <= (road.isHorizontal ? CityRoad.boulevardVerge : CityAtlasLayout.firstBlockX - CityBridge.centerX) + 0.05 else { continue }
            let p = road.point(along: along), side = road.cross(road.a) < road.cross(slab.origin)
            options.append(((gap, road.isHorizontal ? 0 : 1, p.y, p.x), p, road.point(along: along, offset: side ? road.half : -road.half))) }
        return options.sorted { $0.rank < $1.rank }.cityFirst { option in
            routes.path(to: option.road).map { ($0 + [option.curb]).map(\.cityPair) } } } }
private let vehiclePigments: [RGB] = [
    .init(r: 84, g: 125, b: 155), .init(r: 139, g: 158, b: 132), .init(r: 218, g: 205, b: 179), // steel blue, sage, cream
    .init(r: 92, g: 102, b: 120), .init(r: 175, g: 103, b: 82), .init(r: 90, g: 109, b: 74), // slate, terracotta, forest olive
]
func carColorRGB(for key: String) -> RGB { vehiclePigments[Int(cityStableByteHash(key).magnitude % UInt(vehiclePigments.count))] }
struct CityWorldBuildGate: Equatable, Sendable {
    private(set) var generation = 0
    mutating func begin() -> Int {
        generation += 1
        return generation }
    func accepts(_ token: Int) -> Bool { token == generation } }
struct CityWorldBuildResult: @unchecked Sendable {
    let generation: Int, scape: CityScape, staticPaths: CitySceneStaticPaths, geometrySignature: String, agentSystem: CityAgentSystem }
enum CityWorldBuild {
    static func build(snapshot: ClusterSnapshot, generation: Int, geometrySignature: String) -> CityWorldBuildResult {
        let city = CityScape.build(snapshot: snapshot), paths = CitySceneStaticPaths(scape: city)
        return .init(generation: generation, scape: city, staticPaths: paths, geometrySignature: geometrySignature,
                     agentSystem: CityWorldSimulation.makeAgentSystem(scape: city, staticPaths: paths)) } }
extension CitySceneStaticPaths: @unchecked Sendable { static let empty = CitySceneStaticPaths(scape: CityScape.build(snapshot: .empty)) }
public enum CityDistrict: String, CaseIterable, Sendable { case metropolis, large, mid, town, hamlet, civic }
struct DistrictStyle: Sendable { let accent: RGB, facadeFamilies: [RGB], treeTarget: ClosedRange<Int>, shopChance: Double, rowGap: CGFloat
    let hasCrane: Bool, width: CGFloat, depth: CGFloat, columns: Int, rows: Int, count: Int, low: CGFloat, high: CGFloat
    enum Civic { static let limestone = cityRGB(0xE2D4BA), clayBrick = cityRGB(0xB46E58)
        static let duskStone = cityRGB(0x989AAA), plazaTop = cityRGB(0xE2D8C2) }
    private static let styles: [CityDistrict: Self] = {
        func district(_ w: CGFloat, _ d: CGFloat, _ cols: Int, _ rows: Int, _ count: Int, _ low: CGFloat, _ high: CGFloat,
                      _ trees: ClosedRange<Int>, _ shops: Double, _ gap: CGFloat, _ colors: [RGB], accent: RGB? = nil, crane: Bool = false) -> Self {
            Self(accent: accent ?? colors[0], facadeFamilies: colors, treeTarget: trees, shopChance: shops, rowGap: gap,
                 hasCrane: crane, width: w, depth: d, columns: cols, rows: rows, count: count, low: low, high: high) }
        return [
            .metropolis: district(38, 26, 4, 3, 10, 5, 14, 2...4, 0.85, 14, [0xB0BECE, 0xC2CCD4, 0x9EB0C6].map(cityRGB), accent: cityRGB(0x607A9E), crane: true),
            .large: district(30, 20, 4, 2, 8, 4.5, 11, 3...5, 0.7, 12, [0xC46A4E, 0xD0805E, 0xB2604E].map(cityRGB)),
            .mid: district(25, 18, 3, 2, 6, 4, 9, 3...6, 0.5, 12, [0xD6AC68, 0xE0BC7E, 0xC89E68].map(cityRGB)),
            .town: district(19, 14, 2, 2, 4, 3, 6.5, 4...7, 0.4, 10, [0x96AE98, 0xAABCA4, 0x8AA496].map(cityRGB)), .hamlet: district(14, 10, 2, 2, 3, 2.5, 4.5, 4...8, 0.3, 10,
                [0xAA968A, 0xBAA896, 0x9C8E7C].map(cityRGB), accent: cityRGB(0xAA968C)), .civic: district(22, 16, 1, 1, 0, 0, 0, 2...2, 0, 10,
                [Civic.limestone, Civic.clayBrick, Civic.duskStone], accent: Civic.clayBrick)]
    }()
    static func style(for district: CityDistrict) -> DistrictStyle { styles[district]! }
    var size: CGSize { CGSize(width: width, height: depth) }
    fileprivate func sized(_ size: CGSize) -> Self {
        let w = size.width, d = size.height
        return .init(accent: accent, facadeFamilies: facadeFamilies, treeTarget: treeTarget, shopChance: shopChance, rowGap: rowGap,
            hasCrane: hasCrane, width: w, depth: d, columns: columns, rows: rows, count: count, low: low, high: high) } }
struct CivicMass: Sendable { let x, y, w, d: CGFloat, h, roofH: CGFloat, facade: RGB
    var footprint: CGRect { CGRect(x: x, y: y, width: w, height: d) } }
enum CivicArchetype: String, CaseIterable, Sendable { case assembly, longAssembly, workshop, courtyard, compactCourt
    static let slabHeight: CGFloat = 0.7
    /// Front-promenade socket shared by the deck, passenger graph and Works flights.
    static func shuttleLanding(on slab: CGRect) -> CGPoint {
        CGPoint(x: slab.midX + 3.5, y: slab.maxY - 1.6)
    }
    init(_ node: ClusterNode) {
        let cores = node.cpu?.total ?? 0, demand = max(cores, (node.memoryMB?.total ?? 0) / 4096)
        // RAM can justify a full foundry but only a second line of compute
        // racks needs the long hall. Keep unprobed sites on the neutral plan.
        let physical = node.cpuHardware.map { min(cores, $0.physicalCores) }
        if demand >= 96 { self = (physical ?? 0) >= 96 ? .longAssembly : .assembly }
        else if demand >= 48 { self = .workshop }
        else if let physical, (1...16).contains(physical) { self = .compactCourt }
        else { self = .courtyard }
    }
    var isAssembly: Bool { self == .assembly || self == .longAssembly }
    var hasCourt: Bool { self == .courtyard || self == .compactCourt }
    var frontBays: Int { self == .longAssembly ? 9 : 5 }
    var halls: [CivicMass] { geometry.halls }
    var silo: CivicMass { geometry.silo }
    var chimney: CivicMass? { geometry.chimney }
    var paneCount: Int { geometry.paneCount }
    var maxHeight: CGFloat { geometry.maxHeight }
    private typealias Geometry = (halls: [CivicMass], silo: CivicMass, chimney: CivicMass?, paneCount: Int, maxHeight: CGFloat)
    private var geometry: Geometry { Self.models[self]! }
    static let serviceJoint = CityScale.world(6 + 8 + CityVoxelCivic.inset + 1)
    private static let models: [Self: Geometry] = {
        let brick = DistrictStyle.Civic.clayBrick, stone = DistrictStyle.Civic.limestone, dusk = DistrictStyle.Civic.duskStone
        func mass(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ d: CGFloat, _ h: CGFloat, _ roof: CGFloat, _ facade: RGB) -> CivicMass {
            .init(x: x, y: y, w: w, d: d, h: h, roofH: roof, facade: facade) }
        // Leave a service joint beyond the deepest facade kit (six-texel rail
        // plus eight-texel crate), masonry trim and a clear voxel. Keep the
        // front doors fixed; only the ends facing another building recede.
        let joint = serviceJoint
        func assembly(width: CGFloat) -> Geometry {
            let main = mass(3, 4, width, 8, 2.4, 3.6, brick), start = main.footprint.maxY + joint
            return ([main, mass(3, start, 6, 15 - start, 1.8, 2, stone)],
             mass(width + 3.2, 12.6, 2, 2, 3, 3.5, stone), mass(width + 1.2, 4.6, 0.8, 0.8, 4.2, 4.2, brick), 4, 4.2)
        }
        func court(inset: CGFloat) -> Geometry {
            let back = mass(3 + inset, 3, 16 - 2 * inset, 2.6, 2, 2.2, stone)
            let start = back.footprint.maxY + joint
            func wing(_ x: CGFloat) -> CivicMass { mass(x, start, 2.6, 12 - inset - start, 2, 2.2, stone) }
            return ([back, wing(back.x), wing(back.footprint.maxX - 2.6)],
             mass(19.8 - inset, 13.6 - inset, 1.6, 1.6, 2.2, 2.7, stone), nil, 3, 2.9)
        }
        return [
            .assembly: assembly(width: 16), .longAssembly: assembly(width: 24),
            .workshop: ([mass(2.5, 3, 7.5, 9.5, 2.2, 3.4, stone), mass(12, 3, 7.5, 9.5, 2.2, 3.4, dusk),
                mass(10 + joint, 6, 2 - 2 * joint, 4, 1.6, 1.8, brick)], mass(19.6, 13.4, 1.8, 1.8, 2.6, 3.1, stone), mass(17.5, 4.8, 0.7, 0.7, 3.9, 3.9, brick), 6, 3.9),
            .courtyard: court(inset: 0), .compactCourt: court(inset: 2.5)]
    }() }
/// A way over the channel, level with the meadow on both sides. Each bay of a crossing stands or falls alone.
struct CityCrossing: Sendable, Equatable { enum Kind: Sendable, Equatable { case stone, timber
        /// Clear width between the parapets or rails: a squad and a crowd on stone, single file on timber.
        var clear: CGFloat { self == .stone ? 5.6 : 1.5 }
        var rail: CGFloat { self == .stone ? CityBridge.parapetDepth : 0.12 } }
    let kind: Kind, deck: CGRect, water: CGFloat
    static let bay: CGFloat = 3
    var count: Int { max(3, Int((deck.width / Self.bay).rounded())) }
    var pitch: CGFloat { deck.width / CGFloat(count) }
    var walkway: CGRect { deck.insetBy(dx: 0, dy: kind.rail) }
    func slice(_ i: Int) -> CGRect { CGRect(x: deck.minX + CGFloat(i) * pitch, y: deck.minY, width: pitch, height: deck.height) }
    /// Tall growth in front of it would hide it.
    var natureClearance: CGRect { deck.insetBy(dx: -2, dy: -1.5).union(deck.offsetBy(dx: 4, dy: 5)) } }
/// The outlet that joins the river to the bay. It leaves the lagoon, winds through the meadow west of the avenue, narrows to a lip
/// and runs down open rapids into the bay. Water flows from the first station to the last.
struct CityChannel: Sendable {
    /// Half the widest wader. Rocks and ledges keep outside it, so whatever can swim the bay can swim to the river.
    static let clearHalf = CityScale.kaijuRadius
    static let depth = CanyonTerrain.waterZ - CanyonTerrain.riverbedZ
    /// No step is as high as the water is deep, so a swimmer never leaves it.
    static let riser: CGFloat = 0.95
    static let source = CGPoint(x: 47, y: 122)
    private static func meander(_ y: CGFloat) -> CGFloat { 43 + 4.5 * sin((y - source.y) * 0.135 + 1.1) }
    /// Rock shelves climb the banks beyond the clear water; the deeper the cut, the wider they are.
    static let shelf: CGFloat = 5.5, rapidsLength: CGFloat = 52
    struct Station: Sendable { let point: CGPoint, along, half: CGFloat }
    let stations: [Station], length: CGFloat
    /// Where the rapids end and the bay's own level begins; the course runs on to open water.
    private(set) var foot: CGFloat
    var brink: CGFloat { foot - Self.rapidsLength }
    /// Water level of each pool from the river down, and how far along the course each step lies.
    private(set) var levels: [CGFloat] = [CityWaterline.surfaceZ], risers: [CGFloat] = []
    init?(turn: CGFloat, shore: some Sequence<CGPoint>, open: some Sequence<CGPoint>) {
        let turn = max(turn, Self.source.y + 28), knee = CGPoint(x: Self.meander(turn), y: turn)
        // Meet the bay at a slant that faces the viewer, clear of the works gate.
        func cost(_ p: CGPoint) -> CGFloat { p.cityDistance(knee) + 4 * max(0, 0.9 * (p.x - knee.x) - (p.y - knee.y)) + 4 * max(0, (p.y - knee.y) - 2.2 * abs(p.x - knee.x)) }
        guard let mouth = shore.min(by: { cost($0) < cost($1) }) else { return nil }
        var line = stride(from: Self.source.y, to: turn, by: 1.5).map { CGPoint(x: Self.meander($0), y: $0) }
        // The bay's rim is shelved with rock, so the course is kept clear until the bay is wide and deep by itself.
        let last = open.min { mouth.cityDistance($0) < mouth.cityDistance($1) } ?? mouth.cityShift(knee.cityUnit(to: mouth), 9)
        let run = knee.cityDistance(mouth), tail = mouth.cityDistance(last), slope = (Self.meander(turn + 0.5) - Self.meander(turn - 0.5)), reach = min(run * 0.9, 34)
        let a = CGPoint(x: knee.x + slope * reach / 2, y: knee.y + reach / 2), b = mouth, steps = max(4, Int((run + tail) / 1.5))
        for i in 0...steps { let t = CGFloat(i) / CGFloat(steps), u = 1 - t
            line.append(CGPoint(x: u * u * u * knee.x + 3 * u * u * t * a.x + 3 * u * t * t * b.x + t * t * t * last.x, y: u * u * u * knee.y + 3 * u * u * t * a.y + 3 * u * t * t * b.y + t * t * t * last.y)) }
        var along: CGFloat = 0, places: [(CGPoint, CGFloat)] = []
        for (i, p) in line.enumerated() { if i > 0 { along += p.cityDistance(line[i - 1]) }; places.append((p, along)) }
        length = along
        let foot = places.min { $0.0.cityDistance(mouth) < $1.0.cityDistance(mouth) }!.1; self.foot = foot
        stations = places.map { p, l in
            // Broad pools and tight necks, then a lip, then the rapids open out.
            let pools = 1.1 * sin(l * 0.13) + 0.7 * sin(l * 0.29 + 1), fall = Curve.ss(foot - Self.rapidsLength - 4, foot - Self.rapidsLength + 14, l), lip = Curve.ss(foot - Self.rapidsLength - 22, foot - Self.rapidsLength - 6, l)
            return .init(point: p, along: l, half: Self.clearHalf + 1.6 + (1.9 + pools) * (1 - lip * (1 - fall)) + fall * (1.2 + pools * 0.8)) } }
    /// Spread the drop: low riffles through the meadow, the rest down the rapids that end where the bay begins.
    /// Chutes of uneven steps fall into three long pools; no two steps are alike in height or in the room before them.
    mutating func grade(from out: CGFloat, to foot: CGFloat) {
        self.foot = foot
        let riffle: CGFloat = 0.4, gentle = 3, brink = max(out + 6, foot - Self.rapidsLength), rest = CityWaterline.surfaceZ - CGFloat(gentle) * riffle - CanyonTerrain.waterZ
        for i in 0..<gentle { risers.append(out + (brink - out) * (CGFloat(i) + [0.45, 0.9, 0.55][i]) / CGFloat(gentle)); levels.append(CityWaterline.surfaceZ - riffle * CGFloat(i + 1)) }
        func grain(_ i: Int, _ salt: String) -> CGFloat { CGFloat(cityStableByteHash("channel-\(salt)-\(i)") & 15) / 15 }
        let count = Int((rest / Self.riser).rounded(.up)), stride: CGFloat = 2.4
        var heights = (0..<count).map { 0.72 + 0.5 * grain($0, "height") }, rooms = (0..<count).map { i in [3, 8, 12].contains(i) ? 5 + 2 * grain(i, "room") : 0.5 * grain(i, "room") }
        let tall = rest / heights.reduce(0, +), slack = max(0, foot - brink - stride * CGFloat(count)) / rooms.reduce(0, +)
        for i in 0..<count { heights[i] *= tall; rooms[i] = stride + rooms[i] * slack }
        var at = brink, level = levels[gentle]
        for i in 0..<count { at += rooms[i]; level -= heights[i]; risers.append(min(at, foot)); levels.append(i == count - 1 ? CanyonTerrain.waterZ : level) } }
    /// The pool at a place `along` the course and `across` it, left negative. Steps bend with the current, so none is a straight weir.
    func pool(along: CGFloat, across: CGFloat) -> Int {
        let bow = 2.2 * sin(across * 0.21 + along * 0.11) + 1.1 * sin(across * 0.62 - along * 0.17 + 1.7) - across * across * 0.012
        return risers.reduce(0) { $0 + (along + bow >= $1 ? 1 : 0) } }
    func point(along l: CGFloat, across: CGFloat = 0) -> CGPoint {
        let i = max(1, min(stations.count - 1, stations.firstIndex { $0.along >= l } ?? stations.count - 1)), a = stations[i - 1], b = stations[i]
        let t = ((l - a.along) / max(0.001, b.along - a.along)).clamped(to: 0...1), n = a.point.cityUnit(to: b.point).cityNormal
        return CGPoint(x: a.point.x + (b.point.x - a.point.x) * t, y: a.point.y + (b.point.y - a.point.y) * t).cityShift(n, across) } }
/// The bay is a set of cells, not a rectangle. Water, cliffs, clips, props and walkers all ask this one shape.
/// The same bank vertices bound the cut, the vertical faces and the foreground depth clip.
final class CityBay: Sendable, Equatable {
    /// Land kept between the outermost street and the cliff.
    static let headland: CGFloat = 9
    let bounds: CGRect, east, south: CityCellAxis, contour: [CGPoint], opening, depthClip: Path
    /// The bay proper, and the channel that feeds it.
    let basin, reach: [CGRect]
    var rects: [CGRect] { basin + reach }
    let channel: CityChannel?, crossings: [CityCrossing]
    /// Cells added north and west of the bay for the channel, so its own pattern does not shift with them.
    let shift: SIMD2<Int>
    private let mask: [Bool], sums: [Int32]
    /// Zero in the bay; one more than the pool in the channel. `offset` is the distance from the middle of the course in quarter units.
    private let pools, offsets: [UInt8], open: [Bool]
    static func == (a: CityBay, b: CityBay) -> Bool { a === b || a.bounds == b.bounds && a.mask == b.mask }
    init?(plots: [CityPlot], gate: CGPoint? = nil, streets: [CGFloat] = []) {
        let sites = plots.lazy.filter(\.isCivic).map { LandingSite(plot: $0).sweptFootprint }
        guard let first = sites.first else { return nil }
        let town = plots.lazy.filter { !$0.isCivic }.reduce(CGRect.null) { $0.union($1.footprint) }, near = CityWorldLayout.nearBank
        var hull = sites.reduce(first) { $0.union($1) }.cityInset(-15)
        hull.size.width += near; hull.size.height += near
        var x = CityCellAxis(hull.minX, hull.width, maximum: CanyonGrid.pitch), y = CityCellAxis(hull.minY, hull.height, maximum: CanyonGrid.pitch)
        var columns = x.count, rows = y.count
        let river = WorldSpace.Statics.Polygon(points: CityScape.riverPolygon().map(CGPoint.init(city:)), tag: .river)
        let golem = CityVoxelGolemMeadow.footprint(center: CityVoxelTitan.resting.worldBox(at: CityVoxelTitan.center(in: .zero, civicPlots: plots.filter(\.isCivic))).footprint.cityCenter)
        // Water gathers around the islands like drops running together. `must` holds the bed under every sightline.
        var field = [CGFloat](repeating: 0, count: columns * rows), must = [Bool](repeating: false, count: columns * rows), dry = must
        for j in 0..<rows { for i in 0..<columns { let p = CGPoint(x: x.position(i, 0.5), y: y.position(j, 0.5)), k = j * columns + i
            for r in sites {
                let low = max(p.x - r.maxX - 2, p.y - r.maxY - 2, 0), high = min(p.x - r.minX + 2, p.y - r.minY + 2, near)
                if low <= high { must[k] = true }
                let d = r.cityDistance(to: p)
                if d < 60 { field[k] += exp(-d / 9) } }
            let swell = sin(p.x * 0.075 + 1.3 * sin(p.y * 0.041)) + 0.7 * sin(p.y * 0.11 - 0.9 * sin(p.x * 0.063)) + 0.3 * sin((p.x - p.y) * 0.21)
            field[k] *= 1 + 0.34 * swell
            let shelf = Self.headland - 1.2 + 1.1 * sin(p.x * 0.13) + 1.1 * sin(p.y * 0.17 + 0.8)
            dry[k] = i == 0 || j == 0 || i == columns - 1 || j == rows - 1
                || !town.isNull && p.x < town.maxX + min(Self.headland, shelf) && p.y < town.maxY + min(Self.headland, shelf)
                || p.x < CityBridge.centerX + 2.8 && (town.isNull || p.y < town.maxY + 40)
                || golem.cityInset(-2).contains(p) || river.isWithin(5, of: p) } }
        var wet = [Bool](), level: CGFloat = 0.30
        for _ in 0..<7 {
            wet = (0..<columns * rows).map { !dry[$0] && (must[$0] || field[$0] > level) }
            if Self.settle(&wet, columns, rows, containing: must, except: dry) { break }
            level *= 0.55 }
        // The course runs to the nearest shore of the finished bay and on to where the bay is open. The survey grows by whole cells to hold it.
        var rim = wet.map { $0 ? CGFloat.greatestFiniteMagnitude : 0 }; cityChamfer(&rim, columns, rows)
        func middle(_ k: Int) -> CGPoint { CGPoint(x: x.position(k % columns, 0.5), y: y.position(k / columns, 0.5)) }
        let clearing = wet.indices.filter { rim[$0] * CanyonGrid.pitch > CityChannel.clearHalf + CanyonGrid.shelf }.map(middle).filter { p in !sites.contains { $0.cityDistance(to: p) < CityChannel.clearHalf } }
        var course = CityChannel(turn: (gate?.y ?? 0) + 2, shore: wet.indices.lazy.filter { wet[$0] }.map(middle), open: clearing)
        var pools = [UInt8](repeating: 0, count: columns * rows), offsets = pools, open = [Bool](repeating: false, count: columns * rows), shift = SIMD2<Int>.zero, crossings: [CityCrossing] = []
        if let line = course { let margin = CityChannel.clearHalf + CityChannel.shelf + 6
            let area = line.stations.reduce(CGRect.null) { $0.union($1.point.citySquare(margin)) }
            shift = .init(max(0, Int(((x.base - area.minX) / x.pitch).rounded(.up))), max(0, Int(((y.base - area.minY) / y.pitch).rounded(.up))))
            let more = SIMD2(max(0, Int(((area.maxX - hull.maxX) / x.pitch).rounded(.up))), max(0, Int(((area.maxY - hull.maxY) / y.pitch).rounded(.up))))
            let old = (columns, rows, wet, must)
            (columns, rows) = (columns + shift.x + more.x, rows + shift.y + more.y)
            x = CityCellAxis(x.base - CGFloat(shift.x) * x.pitch, count: columns, pitch: x.pitch); y = CityCellAxis(y.base - CGFloat(shift.y) * y.pitch, count: rows, pitch: y.pitch)
            hull = CGRect(x: x.base, y: y.base, width: CGFloat(columns) * x.pitch, height: CGFloat(rows) * y.pitch)
            func grown<T>(_ a: [T], _ empty: T) -> [T] { var b = [T](repeating: empty, count: columns * rows)
                for j in 0..<old.1 { let from = j * old.0, to = (j + shift.y) * columns + shift.x; b.replaceSubrange(to..<to + old.0, with: a[from..<from + old.0]) }
                return b }
            (wet, must) = (grown(wet, false), grown(must, false))
            (pools, offsets, open) = (grown(pools, 0), grown(offsets, 0), grown(open, false))
            Self.dig(&course!, x, y, river: river, avoiding: Array(sites), wet: &wet, pools: &pools, offsets: &offsets, open: &open)
            // The two bodies are one now, so whatever the join pinched off or enclosed belongs to it.
            _ = Self.settle(&wet, columns, rows, containing: must, except: [Bool](repeating: false, count: columns * rows))
            for k in wet.indices { if !wet[k] { pools[k] = 0 } }
            crossings = Self.crossings(course!, x, y, wet, pools, streets: streets) }
        var sums = [Int32](repeating: 0, count: (columns + 1) * (rows + 1))
        for j in 0..<rows { var run: Int32 = 0
            for i in 0..<columns { if wet[j * columns + i] { run += 1 }
                sums[(j + 1) * (columns + 1) + i + 1] = sums[j * (columns + 1) + i + 1] + run } }
        // Merge equal runs on successive rows for the few consumers that index rectangles.
        func merged(_ holds: (Int) -> Bool) -> [CGRect] { var rects: [CGRect] = [], open: [Range<Int>: Int] = [:]
            for j in 0...rows { var next: [Range<Int>: Int] = [:], i = 0
                while j < rows, i < columns { guard holds(j * columns + i) else { i += 1; continue }
                    let start = i
                    while i < columns, holds(j * columns + i) { i += 1 }
                    next[start..<i] = open[start..<i] ?? j }
                for (run, top) in open.sorted(by: { ($0.value, $0.key.lowerBound) < ($1.value, $1.key.lowerBound) }) where next[run] == nil {
                    rects.append(CGRect(x: x.position(run.lowerBound), y: y.position(top), width: CGFloat(run.count) * x.pitch, height: CGFloat(j - top) * y.pitch)) }
                open = next }
            return rects }
        (basin, reach) = (merged { wet[$0] && pools[$0] == 0 }, merged { wet[$0] && pools[$0] != 0 })
        (channel, self.crossings, self.shift, self.pools, self.offsets, self.open) = (course, crossings, shift, pools, offsets, open)
        let contour = Self.trace(wet, columns, rows).map { CGPoint(x: x.position($0.x), y: y.position($0.y)) }
        (bounds, east, south, mask, self.sums, self.contour) = (hull, x, y, wet, sums, contour)
        opening = cityClosedPath(contour.map(\.cityProjection))
        // The near bank is the stretch of shore between the leftmost and rightmost points that lies closest to the viewer.
        let turns = contour.indices, west = turns.min { contour[$0].x - contour[$0].y < contour[$1].x - contour[$1].y }!
        let far = turns.max { contour[$0].x - contour[$0].y < contour[$1].x - contour[$1].y }!
        func walk(_ step: Int) -> [CGPoint] { var i = west, path = [contour[west]]
            while i != far { i = (i + step + contour.count) % contour.count; path.append(contour[i]) }
            return path }
        func depth(_ path: [CGPoint]) -> CGFloat { path.reduce(0) { $0 + $1.x + $1.y } / CGFloat(path.count) }
        let a = walk(1), b = walk(-1), bank = depth(a) > depth(b) ? a : b
        var edge: [CGPoint] = [], reach = -CGFloat.infinity
        for p in bank where p.x - p.y >= reach { edge.append(p.cityProjection); reach = p.x - p.y }
        let top = IsoProjection.project(hull.minX, hull.minY, 18).y
        depthClip = cityClosedPath([CGPoint(x: edge[edge.count - 1].x, y: top), CGPoint(x: edge[0].x, y: top)] + edge) }
    /// Cut the course into the meadow, pool by pool. Where it enters the river it covers the river's own beach.
    private static func dig(_ course: inout CityChannel, _ x: CityCellAxis, _ y: CityCellAxis, river: WorldSpace.Statics.Polygon, avoiding sites: [CGRect],
                            wet: inout [Bool], pools: inout [UInt8], offsets: inout [UInt8], open: inout [Bool]) {
        let columns = x.count, rows = y.count, lake = wet
        var near = [CGFloat](repeating: .infinity, count: columns * rows), along = near, room = near, side = near
        for (a, b) in zip(course.stations, course.stations.dropFirst()) { let reach = max(a.half, b.half) + CityChannel.shelf + 1, box = CGRect.citySpan(a.point, b.point).cityInset(-reach), d = CGPoint(x: b.point.x - a.point.x, y: b.point.y - a.point.y), n = d.x * d.x + d.y * d.y
            for j in max(0, y.cell(box.minY))...min(rows - 1, y.cell(box.maxY)) { for i in max(0, x.cell(box.minX))...min(columns - 1, x.cell(box.maxX)) {
                let p = CGPoint(x: x.position(i, 0.5), y: y.position(j, 0.5)), t = (((p.x - a.point.x) * d.x + (p.y - a.point.y) * d.y) / n).clamped(to: 0...1)
                let gap = p.cityDistance(CGPoint(x: a.point.x + d.x * t, y: a.point.y + d.y * t)), k = j * columns + i
                if gap < near[k] { near[k] = gap; side[k] = (p.x - a.point.x) * d.y - (p.y - a.point.y) * d.x < 0 ? 1 : -1; along[k] = a.along + (b.along - a.along) * t; room[k] = a.half + (b.half - a.half) * t } } } }
        // Everything below the brink is done before the bay's own water lies alongside.
        let foot = lake.indices.lazy.filter { lake[$0] && near[$0] < room[$0] }.map { along[$0] }.min().map { $0 - 1.5 } ?? course.length
        let out = course.stations.first { !river.isWithin(2, of: $0.point) }?.along ?? 0
        course.grade(from: out + 3, to: max(out + 20, foot))
        for k in near.indices where near[k].isFinite { let p = CGPoint(x: x.position(k % columns, 0.5), y: y.position(k / columns, 0.5))
            if river.contains(p) { open[k] = true
                if river.contains(p.cityShift(.init(dx: 1, dy: 1), 3.4)) { continue } }
            guard !lake[k], !sites.contains(where: { $0.cityInset(-1).contains(p) }) else { continue }
            let pool = course.pool(along: along[k], across: near[k] * side[k]), cut = -course.levels[pool]
            // The rim wanders, but only outward.
            let rim = room[k] + min(CityChannel.shelf, max(0, cut - 1.6) * 0.45) * (0.75 + 0.35 * sin(p.x * 0.31 + p.y * 0.23)) + 0.7 * max(0, sin(p.x * 0.9) * sin(p.y * 0.8))
            guard near[k] <= rim else { continue }
            (wet[k], pools[k], offsets[k]) = (true, UInt8(pool + 1), UInt8(min(255, near[k] * 4))) }
        // In the bay itself the course only clears the way; ledges there would stand as a reef in open water.
        for k in near.indices where lake[k] && near[k] < CityChannel.clearHalf + 0.6 { let p = CGPoint(x: x.position(k % columns, 0.5), y: y.position(k / columns, 0.5))
            if !sites.contains(where: { $0.cityInset(-1).contains(p) }) { offsets[k] = UInt8(max(1, min(255, near[k] * 4))) } } }
    /// One stone bridge that carries the middle street on over the water, one footbridge at the head of the rapids.
    private static func crossings(_ course: CityChannel, _ x: CityCellAxis, _ y: CityCellAxis, _ wet: [Bool], _ pools: [UInt8], streets: [CGFloat]) -> [CityCrossing] {
        func span(_ kind: CityCrossing.Kind, _ row: CGFloat) -> CityCrossing? { let half = kind.clear / 2 + kind.rail
            var west = CGFloat.infinity, east = -CGFloat.infinity, level: CGFloat = 0
            for j in y.cell(row - half)...y.cell(row + half) { for i in 0..<x.count { let k = j * x.count + i
                guard wet[k], pools[k] != 0 else { continue }
                west = min(west, x.position(i)); east = max(east, x.position(i + 1)); level = min(level, course.levels[Int(pools[k]) - 1]) } }
            return west < east ? .init(kind: kind, deck: CGRect(x: west - 1.2, y: row - half, width: east - west + 2.4, height: 2 * half), water: level) : nil }
        let head = CityChannel.source.y + 14, brink = course.risers.count > 3 ? course.point(along: course.risers[3] - 7).y : head + 14, foot = max(head + 8, brink)
        let middle = (head + foot - 6) / 2, row = streets.filter { (head...max(head, foot - 14)).contains($0) }.min { abs($0 - middle) < abs($1 - middle) } ?? middle
        return [span(.stone, row), span(.timber, foot)].compactMap { $0 } }
    /// The pool a channel cell belongs to, nil in the bay proper.
    func pool(_ i: Int, _ j: Int) -> Int? { holds(i, j) && pools[j * east.count + i] != 0 ? Int(pools[j * east.count + i]) - 1 : nil }
    /// Water level over a cell of the bay or its channel, or of the river where the channel leaves it.
    func water(_ i: Int, _ j: Int) -> CGFloat? {
        if holds(i, j) { return pool(i, j).map { channel!.levels[$0] } ?? CanyonTerrain.waterZ }
        return i >= 0 && j >= 0 && i < east.count && j < south.count && open[j * east.count + i] ? CityWaterline.surfaceZ : nil }
    /// Distance from the middle of the course, for cells the course runs through.
    func offset(_ i: Int, _ j: Int) -> CGFloat? { let n = offsets[j * east.count + i]; return holds(i, j) && (n != 0 || pools[j * east.count + i] != 0) ? CGFloat(n) / 4 : nil }
    func crossing(at p: CGPoint) -> CityCrossing? { crossings.first { $0.deck.contains(p) } }
    /// Fill enclosed land and corner pinches, and keep one body of water. False while any site still lies in a separate pool.
    private static func settle(_ wet: inout [Bool], _ columns: Int, _ rows: Int, containing must: [Bool], except dry: [Bool]) -> Bool {
        func flood(_ seeds: [Int], through value: Bool) -> [Bool] {
            var seen = [Bool](repeating: false, count: wet.count), stack = seeds.filter { wet[$0] == value }
            for k in stack { seen[k] = true }
            while let k = stack.popLast() { let i = k % columns, j = k / columns
                for (x, y) in [(i - 1, j), (i + 1, j), (i, j - 1), (i, j + 1)] where x >= 0 && y >= 0 && x < columns && y < rows {
                    let n = y * columns + x
                    if !seen[n], wet[n] == value { seen[n] = true; stack.append(n) } } }
            return seen }
        let shore = flood((0..<columns).map { $0 } + (0..<columns).map { (rows - 1) * columns + $0 }, through: false)
        for k in wet.indices where !wet[k] && !shore[k] { wet[k] = true }
        var pinched = true
        while pinched { pinched = false
            for j in 0..<rows - 1 { for i in 0..<columns - 1 { let k = j * columns + i, a = wet[k], b = wet[k + 1], c = wet[k + columns], d = wet[k + columns + 1]
                if a && d && !b && !c { let n = dry[k + 1] ? k + columns : k + 1; wet[n] = true; pinched = true }
                else if b && c && !a && !d { let n = dry[k] ? k + columns + 1 : k; wet[n] = true; pinched = true } } } }
        guard let seed = must.indices.first(where: { must[$0] && wet[$0] }) else { return true }
        let body = flood([seed], through: true), whole = must.indices.allSatisfy { !must[$0] || !wet[$0] || body[$0] }
        if whole { for k in wet.indices where !body[k] { wet[k] = false } }
        return whole }
    /// Walk the shore with water on the right hand, emitting only the corners.
    private static func trace(_ wet: [Bool], _ columns: Int, _ rows: Int) -> [SIMD2<Int>] {
        func at(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < columns && y < rows && wet[y * columns + x] }
        guard let k = wet.firstIndex(of: true) else { return [] }
        let start = SIMD2(k % columns, k / columns), steps = [SIMD2(1, 0), SIMD2(0, 1), SIMD2(-1, 0), SIMD2(0, -1)]
        // Cells ahead-left and ahead-right of a corner, for each heading.
        let ahead = [(SIMD2(0, -1), SIMD2(0, 0)), (SIMD2(0, 0), SIMD2(-1, 0)), (SIMD2(-1, 0), SIMD2(-1, -1)), (SIMD2(-1, -1), SIMD2(0, -1))]
        var p = start, heading = 0, corners = [start]
        repeat { p &+= steps[heading]
            let (l, r) = ahead[heading], left = p &+ l, right = p &+ r
            let turn = at(left.x, left.y) ? 3 : at(right.x, right.y) ? 0 : 1
            if turn != 0 { heading = (heading + turn) % 4; if p != start { corners.append(p) } }
        } while p != start
        return corners }
    func holds(_ i: Int, _ j: Int) -> Bool { i >= 0 && j >= 0 && i < east.count && j < south.count && mask[j * east.count + i] }
    func contains(_ p: CGPoint) -> Bool { bounds.contains(p) && holds(east.cell(p.x), south.cell(p.y)) }
    private func count(_ r: CGRect) -> (wet: Int, all: Int) {
        let r = r.intersection(bounds)
        guard !r.isNull else { return (0, 0) }
        let x0 = east.cell(r.minX), x1 = max(x0, east.cell(r.maxX - 1e-6)) + 1, y0 = south.cell(r.minY), y1 = max(y0, south.cell(r.maxY - 1e-6)) + 1, w = east.count + 1
        return (Int(sums[y1 * w + x1] - sums[y0 * w + x1] - sums[y1 * w + x0] + sums[y0 * w + x0]), (x1 - x0) * (y1 - y0)) }
    func intersects(_ r: CGRect) -> Bool { count(r).wet > 0 }
    func contains(_ r: CGRect) -> Bool { let n = count(r); return bounds.contains(r) && n.wet == n.all }
    func isWithin(_ d: CGFloat, of p: CGPoint) -> Bool { intersects(p.citySquare(d)) } }
/// Distance in cells from every positive cell to the nearest zero, by two chamfer sweeps.
func cityChamfer(_ field: inout [CGFloat], _ columns: Int, _ rows: Int) {
    func relax(_ i: Int, _ j: Int, _ steps: [(Int, Int, CGFloat)]) {
        let k = j * columns + i
        guard field[k] > 0 else { return }
        for (di, dj, cost) in steps { let x = i + di, y = j + dj
            field[k] = min(field[k], (x >= 0 && y >= 0 && x < columns && y < rows ? field[y * columns + x] : 0) + cost) } }
    for j in 0..<rows { for i in 0..<columns { relax(i, j, [(-1, 0, 1), (0, -1, 1), (-1, -1, 1.4), (1, -1, 1.4)]) } }
    for j in (0..<rows).reversed() { for i in (0..<columns).reversed() { relax(i, j, [(1, 0, 1), (0, 1, 1), (1, 1, 1.4), (-1, 1, 1.4)]) } } }
// Quarter-unit samples shared by water, rock, lighting and terrain queries.
struct CanyonGrid: Sendable { let rim: CGRect, east, south: CityCellAxis
    /// How far the rock of the rim reaches into the bay.
    static let shelf: CGFloat = 7.4
    static let pitch: CGFloat = 0.85
    /// Height of the few wooded islets that break the open water. They keep clear of every site.
    private static func islet(_ p: CGPoint, _ sites: [LandingSite]) -> CGFloat {
        // A slow third wave gathers them into a few uneven clusters.
        let swell = sin(p.x * 0.17 + 1.1 * sin(p.y * 0.09)) + sin(p.y * 0.19 - 0.7 * sin(p.x * 0.11)) + 0.7 * sin(p.x * 0.047 - p.y * 0.061 + 1) - 1.86
        guard swell > 0 else { return 0 }
        let room = sites.lazy.map { $0.sweptFootprint.cityDistance(to: p) }.min() ?? .infinity
        return min(swell * 9, (room - 2.5) * 1.2) }
    private let levels: [Int8]
    init(_ bay: CityBay, sites: [LandingSite]) {
        let east = bay.east, south = bay.south, columns = east.count, rows = south.count
        (rim, self.east, self.south) = (bay.bounds, east, south)
        var bank = (0..<columns * rows).map { bay.holds($0 % columns, $0 / columns) ? CGFloat.greatestFiniteMagnitude : 0 }
        cityChamfer(&bank, columns, rows)
        var levels = [Int8](repeating: 0, count: columns * rows)
        for j in 0..<rows {
            let y = south.position(j, 0.5), rowSites = sites.filter { y >= $0.footprint.minY - 1 && y <= $0.footprint.maxY + 2.65 }
            for i in 0..<columns { let x = east.position(i, 0.5), point = CGPoint(x: x, y: y)
                guard bay.holds(i, j) else { continue }
                if let offset = bay.offset(i, j) { levels[j * columns + i] = Int8((Self.bed(point, offset: offset, water: bay.water(i, j)!, pool: bay.pool(i, j) ?? 0) * 4).rounded()); continue }
                // Raise only the outer rim. Landing rocks stay submerged and spill channels cut through.
                let fringe = bank[j * columns + i] * Self.pitch
                let ledge = fringe + 1.7 * sin(y * 0.17 + 1.2 * sin(x * 0.08)) + 0.91 * sin(y * 0.36 + x * 0.13) + 0.33 * sin(x * 0.86 - y * 0.68)
                let slope = max(0, 1 - ledge / Self.shelf)
                let islet = Self.islet(point, sites), floor = CanyonTerrain.riverbedZ + (islet > 0 ? 1.5 + min(3, islet) : 0)
                let wall = CanyonTerrain.riverbedZ + 18 * slope * slope
                var z = min(-1.75, (max(floor, wall) * 2).rounded() * 0.5)
                for site in rowSites where x >= site.footprint.minX - 1 && x <= site.footprint.maxX + 2.65 {
                    if site.receivesSpill(point) { z = CanyonTerrain.riverbedZ } else if site.hasLandingRock(at: point) { z = site.bedrockContactZ }
                    else if site.footprint.contains(point) { z = min(site.bedrockContactZ, z) } }
                levels[j * columns + i] = Int8((z * 4).rounded()) } }
        self.levels = levels }
    /// The bed of the channel: deep over the clear water, then ledges and boulders climbing to the meadow.
    private static func bed(_ p: CGPoint, offset: CGFloat, water: CGFloat, pool: Int) -> CGFloat {
        let floor = water - CityChannel.depth, over = offset - CityChannel.clearHalf - 0.6
        guard over > 0 else { return floor }
        let grain = sin(p.x * 1.21 + 1.4 * sin(p.y * 0.83)) + 0.8 * sin(p.y * 1.63 - p.x * 0.47), cut = -water
        if cut < 1.6 { return grain > 1.25 ? water + 0.25 : floor }
        // Each ledge is as wide as the grain lets it be, so the walls step back unevenly.
        let climb = cut * min(1, over / (1.2 + min(CityChannel.shelf, cut * 0.45))) + 0.9 * grain
        return climb < 0.5 ? (grain > 0.9 ? water + 0.5 : floor) : min(-0.75, ((water + climb) * 2).rounded() / 2) }
    func elevation(_ i: Int, _ j: Int) -> CGFloat { guard i >= 0, j >= 0, i < east.count, j < south.count else { return 0 }
        return CGFloat(levels[j * east.count + i]) * 0.25 }
    func bedrock(_ p: CGPoint) -> CGFloat? { guard rim.contains(p) else { return nil }
        let z = elevation(east.cell(p.x), south.cell(p.y))
        return z < 0 ? z : nil } }
/// All open water as one body: where something large may surface, and the lane small craft and birds follow from the river out onto the bay.
struct CityWaterway: Sendable {
    enum Reach: Int, CaseIterable, Sendable { case river, channel, bay }
    struct Berth: Sendable, Equatable { let point: CGPoint, z: CGFloat }
    /// Places deep and wide enough for a tentacle, nearest to the channel first. None hides a machine.
    let berths: [Reach: [Berth]]
    private let lane: [(point: CGPoint, along: CGFloat)]
    var length: CGFloat { lane.last?.along ?? 0 }
    /// Where the lane leaves the island behind and enters the lagoon.
    let lagoon: CGFloat
    static let room: CGFloat = 3.5, pitch: CGFloat = 3
    private static let limbHeight = CityScale.world(30) * 7.4
    init(bay: CityBay, grid: CanyonGrid, sites: [LandingSite]) {
        let river = WorldSpace.Statics.Polygon(points: CityScape.riverPolygon().map(CGPoint.init(city:)), tag: .river), island = WorldSpace.Statics.Polygon(points: CityScape.riverIslandPolygon().map(CGPoint.init(city:)), tag: .terrain)
        let area = bay.bounds.union(river.bounds), columns = Int(area.width / Self.pitch) + 1, rows = Int(area.height / Self.pitch) + 1, pads = sites.map { $0.sweptFootprint }
        func place(_ k: Int) -> CGPoint { CGPoint(x: area.minX + CGFloat(k % columns) * Self.pitch, y: area.minY + CGFloat(k / columns) * Self.pitch) }
        func deep(_ p: CGPoint) -> Bool { let r = Self.room * 0.7
            return [(0, 0), (r, r), (-r, r), (r, -r), (-r, -r), (Self.room, 0), (-Self.room, 0), (0, Self.room), (0, -Self.room)].allSatisfy { dx, dy in let q = CGPoint(x: p.x + dx, y: p.y + dy)
                if let bed = grid.bedrock(q) { return bed <= (bay.water(bay.east.cell(q.x), bay.south.cell(q.y)) ?? CanyonTerrain.waterZ) - 1 }
                return river.contains(q) && !island.isWithin(1, of: q) } }
        let open = (0..<columns * rows).map { k in let p = place(k); return deep(p) && !pads.contains { $0.cityInset(-1.5).contains(p) } }
        let mouth = bay.channel.map { $0.stations.last!.point } ?? bay.bounds.cityCenter
        guard let start = open.indices.filter({ open[$0] }).min(by: { place($0).cityDistance(mouth) < place($1).cityDistance(mouth) }) else { (berths, lane, lagoon) = ([:], [], 0); return }
        var parent = [Int](repeating: -1, count: open.count), order = [start], head = 0
        parent[start] = start
        while head < order.count { let k = order[head], i = k % columns; head += 1
            for n in [i > 0 ? k - 1 : -1, i + 1 < columns ? k + 1 : -1, k - columns, k + columns] where n >= 0 && n < open.count && open[n] && parent[n] < 0 { parent[n] = k; order.append(n) } }
        var berths: [Reach: [Berth]] = [:]
        for k in order { let p = place(k)
            guard !CityBridge.natureClearance.contains(p), !CityRiverLife.isNearBridge(x: p.x, y: p.y), !bay.crossings.contains(where: { $0.deck.cityInset(-3).contains(p) }), p.cityDistance(CityVehicleSystem.ferryDock.mooring) > 8,
                  // Whatever stands behind the limb within its height must not be a machine.
                  !pads.contains(where: { r in max(p.x - r.maxX, p.y - r.maxY, 0) < min(p.x - r.minX, p.y - r.minY, Self.limbHeight * IsoProjection.raySlope) }) else { continue }
            let i = bay.east.cell(p.x), j = bay.south.cell(p.y), inside = bay.contains(p)
            berths[inside ? bay.pool(i, j) == nil ? .bay : .channel : .river, default: []].append(.init(point: p, z: inside ? bay.water(i, j)! : CityWaterline.surfaceZ)) }
        self.berths = berths
        var line = stride(from: CGFloat(0.02), through: 0.80, by: 0.02).map { CGPoint(city: CityScape.riverPoint($0, lateral: CityRiverLife.openLane($0, 1))) }
        let turn = line.count - 1
        if let channel = bay.channel { line += channel.stations.filter { $0.along > 4 }.enumerated().filter { $0.offset % 3 == 0 }.map(\.element.point) }
        // Out onto the bay, as far as a quiet row of about sixty units.
        let goal = order.first { place($0).cityDistance(mouth) > 45 && bay.contains(place($0)) && bay.pool(bay.east.cell(place($0).x), bay.south.cell(place($0).y)) == nil } ?? start
        var way: [CGPoint] = [], k = goal
        while k != start { way.append(place(k)); k = parent[k] }
        line += way.reversed().enumerated().filter { $0.offset % 3 == 2 }.map(\.element)
        // Round the corners the search left.
        for _ in 0..<3 { for i in line.indices.dropFirst(turn).dropLast() { let a = line[i - 1], b = line[i], c = line[i + 1]; line[i] = CGPoint(x: (a.x + 2 * b.x + c.x) / 4, y: (a.y + 2 * b.y + c.y) / 4) } }
        var along: CGFloat = 0, out: [(point: CGPoint, along: CGFloat)] = []
        for (i, p) in line.enumerated() { if i > 0 { along += p.cityDistance(line[i - 1]) }; out.append((p, along)) }
        (lane, lagoon) = (out, out[turn].along) }
    func point(_ l: CGFloat) -> CGPoint { guard let last = lane.last else { return CGPoint(city: CityScape.riverPoint(0.85, lateral: 0)) }
        var lo = 0, hi = lane.count - 1
        guard l > 0, l < last.along else { return l <= 0 ? lane[0].point : last.point }
        while hi - lo > 1 { let m = (lo + hi) / 2; if lane[m].along <= l { lo = m } else { hi = m } }
        return lane[lo].point.cityBlend(lane[hi].point, (l - lane[lo].along) / max(0.001, lane[hi].along - lane[lo].along)) } }
extension CGPoint { func cityBlend(_ b: Self, _ t: CGFloat) -> Self { .init(x: x + (b.x - x) * t, y: y + (b.y - y) * t) } }
struct CachedCGPath: @unchecked Sendable { let cg: CGPath }
struct CanyonTerrain: Sendable { static let riverbedZ: CGFloat = -19, waterZ: CGFloat = -17.5
    private let grid: CanyonGrid
    let bay: CityBay
    var rim: CGRect { grid.rim }
    let landingSites: [String: LandingSite], opening: Path, openingNormCG: CachedCGPath, depthClip: Path, depthClipCG: CachedCGPath, paint: CanyonArtwork, waterway: CityWaterway
    init(bay: CityBay, plots: [CityPlot]) {
        let civic = plots.lazy.filter(\.isCivic), sites = Array(civic.map(LandingSite.init(plot:)))
        self.bay = bay
        landingSites = Dictionary(uniqueKeysWithValues: zip(civic.map(\.id), sites))
        (opening, openingNormCG, depthClip, depthClipCG) = (bay.opening, CachedCGPath(cg: bay.opening.cgPath.normalized(using: .winding)), bay.depthClip, CachedCGPath(cg: bay.depthClip.cgPath))
        grid = CanyonGrid(bay, sites: sites)
        waterway = CityWaterway(bay: bay, grid: grid, sites: sites)
        paint = CanyonArtwork(grid: grid, bay: bay, sites: sites) }
    /// Height of open water anywhere: bay, channel or river.
    func waterline(at p: CGPoint) -> CGFloat { bay.contains(p) ? level(at: p) : CityWaterline.surfaceZ }
    func bedrockZ(at point: CGPoint) -> CGFloat? { grid.bedrock(point) }
    /// The level the water would stand at here, whether or not rock breaks it.
    func level(at p: CGPoint) -> CGFloat { bay.bounds.contains(p) ? bay.water(bay.east.cell(p.x), bay.south.cell(p.y)) ?? Self.waterZ : Self.waterZ }
    func waterSurface(at point: CGPoint) -> CGFloat? { bedrockZ(at: point).flatMap { let level = level(at: point); return $0 < level ? level : nil } }
    static func sitePoses(plots: [CityPlot], ruinTiers: [String: RuinTier], terrain: CanyonTerrain? = nil, reclaimed: Set<String> = []) -> [String: SitePose] {
        var poses: [String: SitePose] = [:]
        poses.reserveCapacity(terrain?.landingSites.count ?? 0)
        for plot in plots where plot.isCivic { let site = terrain?.landingSites[plot.id] ?? LandingSite(plot: plot)
            poses[plot.id] = site.pose(for: plot, ruin: ruinTiers[plot.id], reclaimed: reclaimed.contains(plot.id)) }
        return poses }
    static func auditPlacement(plots: [CityPlot], terrain: CanyonTerrain?) -> Int {
        let civic = plots.filter(\.isCivic)
        guard let terrain else { return civic.count }
        var faults = abs(civic.count - terrain.landingSites.count)
        for (index, plot) in civic.enumerated() {
            guard let site = terrain.landingSites[plot.id] else {
                faults += 1
                continue }
            if !terrain.bay.contains(site.sweptFootprint) || site != LandingSite(plot: plot) { faults += 1 }
            let anchor = site.powerAnchor, bed = site.bedrockContactZ
            if terrain.bedrockZ(at: anchor.cityFoot) != anchor.z || terrain.bedrockZ(at: site.contactPoint) != bed
                || bed >= waterZ || site.restingDeckZ <= waterZ { faults += 1 }
            for powered in [false, true] { let pose = site.pose(powered: powered), socket = pose.tetherSocket
                if pose.undersideZ < bed || (powered ? pose.undersideZ <= anchor.z : pose.undersideZ != anchor.z)
                    || socket.y != site.footprint.maxY || socket.z <= anchor.z || socket.z > pose.deckZ || !site.sweptFootprint.contains(socket.cityFoot)
                    || !site.sweptBounds.projectedBounds.contains(pose.islandBox.projectedBounds) { faults += 1 }
                if let fall = pose.waterfall { let end = fall.impact
                    if !powered || terrain.waterSurface(at: end.cityFoot) != end.z || !site.sweptFootprint.contains(end.cityFoot) || fall.lip.z != pose.deckZ { faults += 1 }
                } else if powered && plot.civicArchetype.isAssembly { faults += 1 } }
            for other in civic.prefix(index) { if let neighbor = terrain.landingSites[other.id], site.sweptFootprint.intersects(neighbor.sweptFootprint) { faults += 1 } }
        }
        return faults } }
extension CityWorldAnchor { var cityFoot: CGPoint { CGPoint(x: x, y: y) }
    var cityProjected: CGPoint { IsoProjection.project(x, y, z) } }
struct LandingSite: Equatable, Sendable { let footprint: CGRect, bedrockContactZ, floatingDepth: CGFloat, powerAnchor: CityWorldAnchor, spill: CGPoint?
    var restingDeckZ: CGFloat { bedrockContactZ + CityVoxelProps.settledIslandDepth }
    static let lift: CGFloat = 3.5, eastReach: CGFloat = 2.5, southReach: CGFloat = 2.1
    static let highestZ = lift + 14
    /// Rise from a grounded deck to the eaves of a floating campus.
    static let sightline = lift + 4.5 - (CanyonTerrain.riverbedZ + 3)
    let skirt: CGFloat
    var contactPoint: CGPoint { CGPoint(x: footprint.minX + footprint.width * 0.70, y: footprint.minY + footprint.height * 0.70) }
    init(plot: CityPlot) {
        footprint = plot.footprint
        skirt = plot.landform?.kind.skirt ?? 0
        bedrockContactZ = -18.5 + CGFloat(cityStableByteHash(plot.id) & 3) * 0.25
        floatingDepth = CityVoxelProps.floatingIslandDepth(for: plot)
        powerAnchor = CityWorldAnchor(x: plot.x + plot.w * 0.57, y: plot.y + plot.d + 1.15, z: bedrockContactZ)
        if plot.civicArchetype.isAssembly {
            let texels = CityScale.density(CityScale.islandScale), depth = Int((plot.d * texels).rounded())
            spill = CGPoint(x: plot.x + plot.w, y: plot.y + plot.d / 2 + CGFloat(CityVoxelProps.islandSpillY(depth: depth)) / texels)
        } else { spill = nil } }
    func receivesSpill(_ point: CGPoint) -> Bool { guard let spill else { return false }
        let dx = (point.x - spill.x - 1.475) / 1.35, dy = (point.y - spill.y) / 1.9
        return dx * dx + dy * dy < 1 }
    func hasLandingRock(at point: CGPoint) -> Bool { let r = footprint, dx = (point.x - contactPoint.x) / (r.width * 0.19), dy = (point.y - contactPoint.y) / (r.height * 0.21)
        let rock = dx * dx + dy * dy < 0.82 + 0.17 * sin(point.x * 1.19 - point.y * 0.63), tx = point.x - powerAnchor.x, ty = point.y - powerAnchor.y
        let toeRadius = 1.35 + 0.19 * sin(point.x * 2.2), toe = tx * tx + ty * ty < toeRadius * toeRadius
        return rock || toe }
    var sweptFootprint: CGRect {
        CGRect(x: footprint.minX - skirt, y: footprint.minY - skirt,
               width: footprint.width + skirt + max(skirt, Self.eastReach),
               height: footprint.height + skirt + max(skirt, Self.southReach)) }
    var sweptBounds: CityWorldBox { sweptFootprint.cityBox(bedrockContactZ, Self.highestZ) }
    /// Unit downslope direction for this island (W41 §7.1): stable per site, never random.
    var tiltAxis: SIMD2<Float> { let a = Float(footprint.minX * 0.37 + footprint.minY * 0.61 + bedrockContactZ * 3.1)
        return SIMD2(cos(a), sin(a)) }
    /// Independent core and RAM loads each consume some of the remaining lift headroom.
    /// A running job without allocation counters still draws one core's worth of power.
    func target(for plot: CityPlot, ruin: RuinTier?, reclaimed: Bool = false) -> SiteLoad {
        guard plot.mode != .closed, plot.mode != .unknown, ruin == nil, !reclaimed else { return .grounded }
        return plot.facts.load }
    private func equilibrium(h: CGFloat, theta: CGFloat, wreck: CGFloat) -> SitePose {
        SitePose(site: self, deckZ: restingDeckZ + (Self.lift - restingDeckZ) * h, h: h, theta: theta,
                 wreck: wreck, tilt: tiltAxis * (0.03 * Float(wreck))) }
    func pose(for plot: CityPlot, ruin: RuinTier?, reclaimed: Bool = false) -> SitePose {
        let t = target(for: plot, ruin: ruin, reclaimed: reclaimed)
        return equilibrium(h: t.h, theta: t.u * t.h, wreck: t.wreck) }
    func pose(powered: Bool) -> SitePose { equilibrium(h: powered ? 1 : 0, theta: powered ? 1 : 0, wreck: powered ? 0 : 1) } }
/// Height at a deck-local contact. The integrator and the camera sample the
/// same plane, at tick boundaries and at presentation time respectively.
struct DeckPlane: Equatable, Sendable {
    let center: CGPoint, z: CGFloat, slope: SIMD2<Float>
    func height(_ p: CGPoint) -> CGFloat {
        z + CGFloat(slope.x) * (p.x - center.x) + CGFloat(slope.y) * (p.y - center.y)
    }
}
struct SitePose: Equatable, Sendable { let site: LandingSite, deckZ: CGFloat, h: CGFloat, theta: CGFloat, wreck: CGFloat, tilt: SIMD2<Float>
    /// Log-scaled measured burn and current outage, never seeded from a deck pose.
    var burn: CGFloat = 0, drown: CGFloat = 0
    var powered: Bool { h > 0 && wreck < 0.5 }
    /// Lift fraction between the canyon rest and the slammed deck height.
    var load: CGFloat { ((deckZ - site.restingDeckZ) / (LandingSite.lift - site.restingDeckZ)).clamped(to: 0...1) }
    var wreck8: Int { Int((wreck * 8).rounded()) }
    var undersideZ: CGFloat { site.bedrockContactZ + (LandingSite.lift - site.floatingDepth - site.bedrockContactZ) * load }
    var plane: DeckPlane { .init(center: site.footprint.cityCenter, z: deckZ, slope: tilt) }
    var islandBox: CityWorldBox { site.footprint.cityBox(undersideZ, deckZ) }
    var tetherSocket: CityWorldAnchor { let r = site.footprint
        return CityWorldAnchor(x: r.minX + 0.64 * r.width, y: r.maxY, z: deckZ - 0.45) }
    struct Waterfall: Equatable, Sendable { let lip, impact: CityWorldAnchor
        var dropTexels: Int { Int(((lip.z - impact.z) * CityScale.density(CityScale.islandScale)).rounded()) } }
    var waterfall: Waterfall? { guard powered, let spill = site.spill else { return nil }
        return Waterfall(lip: CityWorldAnchor(x: spill.x, y: spill.y, z: deckZ),
                         impact: CityWorldAnchor(x: spill.x + CityVoxelProps.islandSpillReach, y: spill.y, z: CanyonTerrain.waterZ)) } }
extension CityRenderer {
    func sitePose(for plot: CityPlot) -> SitePose { if let pose = sitePoses[plot.id] { return pose }
        let site = staticPaths.canyon?.landingSites[plot.id] ?? LandingSite(plot: plot)
        return site.pose(for: plot, ruin: ruinTier(for: plot), reclaimed: power.wear(for: plot.id).shellLost) } }

struct CityBridge: Sendable { static let shared = CityBridge()
    static let centerX: CGFloat = 78, halfWidth = CityRoad.boulevardHalfWidth, join = CGPoint(x: centerX, y: CityAtlasLayout.firstRowY - CityRoad.boulevardVerge)
    static let deckCrownZ: CGFloat = 1.26, sillZ: CGFloat = 0.19, rampLength: CGFloat = 2
    static let foundationZ: CGFloat = CityWaterline.surfaceZ - 0.50
    private init() {}
    static func narrows(atRiverY y: CGFloat) -> CGFloat { Curve.ease((y - 46) / 17) * Curve.ease((108 - y) / 20) }
    static let deck: CGRect = {
        let left = centerX - halfWidth, right = centerX + halfWidth, stations = CityScape.riverStations
        func crossingY(x: CGFloat, offset: KeyPath<CityScape.RiverStation, CGFloat>) -> CGFloat {
            for (upstream, downstream) in stations.cityEdges { let a = upstream.x + upstream[keyPath: offset], b = downstream.x + downstream[keyPath: offset]
                if a >= x, x >= b, a != b { return upstream.y + (downstream.y - upstream.y) * (a - x) / (a - b) } }
            preconditionFailure("River banks must span the bridge") }
        let abutment: CGFloat = 1.5, north = crossingY(x: right, offset: \.west) - abutment, south = crossingY(x: left, offset: \.east) + abutment
        return CGRect(x: left, y: north, width: halfWidth * 2, height: south - north) }()
    static let gradeBounds = deck.insetBy(dx: 0, dy: -rampLength)
    // Keep the foreground bank open: tall canopies otherwise hide the cutwater and both portals.
    static let natureClearance = deck.insetBy(dx: -1.5, dy: -(rampLength + 0.8)).union(deck.offsetBy(dx: 9, dy: 5))
    func surfaceZ(at point: CGPoint) -> CGFloat { let bounds = Self.gradeBounds
        guard point.x >= bounds.minX, point.x <= bounds.maxX, point.y > bounds.minY, point.y < bounds.maxY else { return 0 }
        return surfaceZ(alongY: point.y) }
    func surfaceZ(alongY y: CGFloat) -> CGFloat { let deck = Self.deck
        if y < deck.minY { return Self.sillZ * Curve.ease((y - Self.gradeBounds.minY) / Self.rampLength) }
        if y > deck.maxY { return Self.sillZ * Curve.ease((Self.gradeBounds.maxY - y) / Self.rampLength) }
        let crown = Self.crownY, u = y <= crown ? (y - deck.minY) / (crown - deck.minY)
                          : (deck.maxY - y) / (deck.maxY - crown)
        return Self.sillZ + (Self.deckCrownZ - Self.sillZ) * Curve.ease(u) }
    static func profileStations(in range: ClosedRange<CGFloat>, wall: Bool = false) -> [CGFloat] {
        let start = range.lowerBound, end = range.upperBound, steps = max(1, Int(ceil((end - start) * 4)))
        var samples = (0...steps).map { start + (end - start) * CGFloat($0) / CGFloat(steps) }
        let corners = [deck.minY, crownY, deck.maxY]
        samples.append(contentsOf: corners.lazy.filter { start < $0 && $0 < end })
        if wall { samples.append(contentsOf: [wetSpan, arches.first, arches.second].lazy
            .flatMap { [$0.lowerBound, $0.upperBound] }.filter { start < $0 && $0 < end }) }
        samples.sort()
        return samples }
    func projectedSurface(in rect: CGRect) -> [CGPoint] {
        func edge(_ x: CGFloat, _ y: CGFloat) -> CGPoint { IsoProjection.project(x, y, surfaceZ(alongY: y)) }
        return Self.profileStations(in: rect.minY...rect.maxY).cityRibbon({ edge(rect.minX, $0) }, { edge(rect.maxX, $0) }) }
    static let approachRamps = [deck.minY - rampLength, deck.maxY].map {
        CGRect(x: deck.minX, y: $0, width: deck.width, height: rampLength) }
    static let modelScale = CityScale.bridgeScale

    static let parapetDepth: CGFloat = 0.5
    static var parapetHeight: CGFloat { CGFloat(CityVoxelProps.parapetTopTexels) / CityScale.density(modelScale) }
    static var faceX: CGFloat { deck.maxX + parapetDepth }
    static let walkwayWidth: CGFloat = 0.77, spandrelDepth: CGFloat = 0.22, portalRelief: CGFloat = 0.46
    static let portalBand: CGFloat = 0.30, cutwaterReach: CGFloat = 1.08, cutwaterRise: CGFloat = 1.13
    static let lampLightColor: UInt32 = 0xFFAD51, lampLightRadius: CGFloat = 6.6, lampLightPower: CGFloat = 1.72
    static let wetSpan: ClosedRange<CGFloat> = {
        let k = -CityWaterline.surfaceZ * IsoProjection.raySlope
        let river = WorldSpace.Statics.Polygon(points: CityScape.riverPolygon().map(CGPoint.init(city:)), tag: .river), x = faceX + k
        var span: ClosedRange<CGFloat>?, y = deck.minY
        while y <= deck.maxY {
            if river.contains(CGPoint(x: x, y: y + k)) { span = (span?.lowerBound ?? y)...y }
            y += 0.05 }
        return span ?? deck.midY...deck.midY }()
    struct Arches: Equatable, Sendable { let first, pier, second: ClosedRange<CGFloat> }
    static let arches: Arches = { let abutment: CGFloat = 0.6, pier: CGFloat = 1.18, start = wetSpan.lowerBound + abutment, end = wetSpan.upperBound - abutment
        let span = max(0.5, (end - start - pier) / 2), mid = (start + end) / 2
        return Arches(first: (mid - pier / 2 - span)...(mid - pier / 2), pier: (mid - pier / 2)...(mid + pier / 2), second: (mid + pier / 2)...(mid + pier / 2 + span)) }()
    static let crownY = (arches.pier.lowerBound + arches.pier.upperBound) / 2
    func soffitZ(alongY y: CGFloat) -> CGFloat? { for arch in [Self.arches.first, Self.arches.second] where arch.contains(y) {
            let half = (arch.upperBound - arch.lowerBound) / 2, centre = arch.lowerBound + half, u = (y - centre) / half
            let rise = min(half * 0.72, surfaceZ(alongY: centre) - CityWaterline.surfaceZ - Self.spandrelDepth - 0.05)
            return min(surfaceZ(alongY: y) - Self.spandrelDepth, CityWaterline.surfaceZ + rise * sqrt(max(0, 1 - u * u))) }
        return nil }
    static let lampBaseZ: CGFloat = { let water = CityWaterline.surfaceZ, t = CityScale.density(modelScale)
        return water + ((deckCrownZ - water) * t).rounded() / t + parapetHeight }()
    static let lampSockets = [deck.minX - parapetDepth / 2, deck.maxX + parapetDepth / 2].map {
        SIMD3(Float($0), Float(crownY), Float(lampBaseZ) + CityVoxelProps.lanternLightHeight) }
    static let approach: CityLine = { let curve = (0...16).map { step -> (CGFloat, CGFloat) in
            let t = CGFloat(step) / 16, u = 1 - t
            return (14 * u * u * (u + 3 * t) + centerX * t * t * (3 * u + t), 20 * u * u * u + 132 * u * u * t + 72 * u * t * t + 50 * t * t * t) }
        return curve + [(centerX, deck.minY)] }()
    static var stub: CityLine { [(centerX, deck.maxY), (join.x, join.y)] }
    static var crossing: CityLine { approach + stub } }
extension CitySceneStaticPaths.Campground { var headingStep: Int { CityVoxelStack.angleStep(heading: heading) }
    var quantizedHeading: CGFloat { CityVoxelStack.heading(angleStep: headingStep) }
    func world(_ local: CGPoint) -> CGPoint { local.applying(CGAffineTransform(translationX: center.x, y: center.y).rotated(by: quantizedHeading)) }
    func worldRect(_ part: CityCampgroundLayout.Part) -> CGRect {
        world(part.center).cityRotated(halfWidth: part.half.width, halfDepth: part.half.height, angle: quantizedHeading) }
    func tentHearthClearance(_ paddedTent: CGRect) -> CGFloat {
        let hearth = worldRect(CityCampgroundLayout.hearth)
        return hypot(max(0, hearth.minX - paddedTent.maxX, paddedTent.minX - hearth.maxX),
                     max(0, hearth.minY - paddedTent.maxY, paddedTent.minY - hearth.maxY)) }
    var obstacles: [CGRect] { CityCampgroundLayout.tents.map { worldRect($0).cityInset(-CityCampgroundLayout.guyRopePadding) } + CityCampgroundLayout.gear.map(worldRect) }
}
enum CityCampgroundLayout {
    struct Part: Sendable { let center: CGPoint, half: CGSize, height: CGFloat
        var backpack: Part { let pack = CityCampgroundLayout.part(CityVoxelProps.campBackpackPivot, extent: CityScale.Prop.campBackpack)
            return Part(center: CGPoint(x: center.x + pack.center.x, y: center.y + pack.center.y), half: pack.half, height: pack.height) } }

    static let guyRopePadding: CGFloat = 0.25, hearthClearance: CGFloat = 1
    private static func part(_ pivot: (Int, Int), extent: CityScale.Extent, raisedBy: CGFloat = 0) -> Part {
        Part(center: CGPoint(x: CGFloat(pivot.0) / CityScale.density(CityScale.campgroundScale), y: CGFloat(pivot.1) / CityScale.density(CityScale.campgroundScale)),
             half: CGSize(width: extent.length / 2, height: extent.width / 2), height: extent.height + raisedBy) }
    static let hearth = part((0, 0), extent: CityScale.Prop.campfire)
    static let tents = CityVoxelProps.campTentSites.map { part($0, extent: CityScale.Prop.campTent) }
    static func ringTent(_ slot: Int) -> Part {
        // The surveyed pitches inside the walk have collision and gear footprints.
        // Only overflow grows concentric rings outside the reserved circuit.
        if tents.indices.contains(slot) { return tents[slot] }
        var index = slot - tents.count, radius = CitySceneStaticPaths.campClearingRadius + 1
        while index >= Int(.pi * radius) { index -= Int(.pi * radius); radius += 2 }
        let theta = 2 * CGFloat.pi * CGFloat(index) / CGFloat(Int(.pi * radius))
        return .init(center: CGPoint(x: cos(theta) * radius, y: sin(theta) * radius),
                     half: tents[0].half, height: tents[0].height)
    }
    static let benches = CityVoxelProps.campBenchPivots.enumerated().map {
        part($0.element, extent: CityScale.Prop.campLogBench, raisedBy: $0.offset == 1 ? CityScale.Prop.campMug.height : 0) }
    static let thermos = part(CityVoxelProps.campThermosPivot, extent: CityScale.Prop.campThermos)
    static let bedroll = part(CityVoxelProps.campBedrollPivot, extent: CityScale.Prop.campBedroll)
    static let gear = [hearth] + tents.map(\.backpack) + benches + [thermos, bedroll] }
extension LaborLedger {
struct Camps: Equatable, Sendable {
    struct Entry: Equatable, Sendable { let plot: String, slot: Int, since: Date
        var pack: Date?, people: [String], age = 0.0
        // An imported lease is already occupied at the first observation. A live resident walks in.
        var checkout: Date?
        init(plot: String, slot: Int, since: Date, people: [String]? = nil, age: Double = 0) {
            (self.plot, self.slot, self.since, self.age) = (plot, slot, since, age)
            self.people = people ?? (0..<2).map { "camper-\(plot)-\($0)" }
            checkout = people == nil ? since + 12 * 3600 : nil }
        var key: String { people[0] }
        var packEnd: Date? { pack.map { $0 + 3 } }
        func packing(at date: Date) -> Bool { guard let pack, let packEnd else { return false }; return (pack..<packEnd).contains(date) } }
    private var groups: [[Entry]] = []
    private(set) var memberIDs = Set<String>()
    func tents(_ camp: Int) -> [Entry] { groups.indices.contains(camp) ? groups[camp] : [] }
    func count(_ camp: Int) -> Int { tents(camp).reduce(0) { $0 + ($1.pack == nil ? $1.people.count : 0) } }
    func reasonText(_ camp: Int) -> String { let crew = tents(camp), ids = crew.compactMap { $0.pack == nil ? $0.plot : nil }
        if ids.isEmpty { return crew.isEmpty ? "No crews laid off" : "Back to work · " + crew.map(\.plot).joined(separator: ", ") }
        return "\(ids.count) \(ids.count == 1 ? "crew" : "crews") laid off · \(ids.joined(separator: ", ")) · waiting for work" }
    mutating func finish(_ ids: Set<String>) { for i in groups.indices { groups[i].removeAll { $0.pack != nil && ids.contains($0.plot) } } }
    mutating func reconcile(_ plots: [CityPlot], sites: [String: SiteState.Observation], camps: [CGPoint], date: Date, labor: LaborLedger? = nil) {
        if let labor {
            reconcilePeople(plots, camps: camps, date: date, labor: labor)
            return
        }
        var next = [[Entry]](repeating: [], count: camps.count), arriving: [(String, [Int], Date)] = []
        func before(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.numeric, .forcedOrdering]) == .orderedAscending }
        for plot in plots { let id = plot.id, p = plot.footprint.cityCenter
            guard let site = sites[id], !camps.isEmpty else { continue }
            let i = camps.indices.first { c in tents(c).contains { $0.plot == id } }, old = i.flatMap { tents($0).first { $0.plot == id } }
            if old?.pack == nil, site.occupancy == .free || site.occupancy == .unavailable,
               let since = site.lastConfirmedBusyAt, since <= date, date < since + 12 * 3600 {
                if let i, let old { next[i].append(.init(plot: id, slot: old.slot, since: since)) }
                else { arriving.append((id, camps.indices.sorted { (p.cityDistance(camps[$0]), $0) < (p.cityDistance(camps[$1]), $1) }, since)) }
            } else if let i, var e = old { e.pack = e.pack ?? date; next[i].append(e) } }
        // A bedroll holds its seat during the strike, not during the walk home.
        arriving.sort { before($0.0, $1.0) }
        for (id, order, since) in arriving { for i in order {
            if let slot = CityCampgroundLayout.tents.indices.first(where: { s in !next[i].contains { $0.slot == s && ($0.pack == nil || $0.packing(at: date)) } }) {
                next[i].append(.init(plot: id, slot: slot, since: since)); break } } }
        for i in next.indices { next[i].sort { before($0.plot, $1.plot) } }
        groups = next
    }

    private mutating func reconcilePeople(_ plots: [CityPlot], camps: [CGPoint], date: Date, labor: LaborLedger) {
        guard !camps.isEmpty else { groups = []; memberIDs = []; return }
        let origins = Dictionary(uniqueKeysWithValues: plots.map { ($0.id, $0.footprint.cityCenter) })
        var next = [[Entry]](repeating: [], count: camps.count)
        var kept = Set<String>()
        for i in camps.indices {
            for var entry in tents(i) {
                let members = entry.people.filter { labor.people[$0]?.releasedFrom != nil }
                if !members.isEmpty {
                    entry.people = members
                    entry.age = members.compactMap { labor.people[$0]?.jobless.age }.max() ?? 0
                    kept.formUnion(members); next[i].append(entry)
                } else {
                    entry.pack = entry.pack ?? date
                    if entry.packing(at: date) { next[i].append(entry) }
                }
            }
        }
        var destinations: [String: [Int]] = [:], clearances: [Int: CGFloat] = [:]
        let unemployed = Double(labor.ids.count { labor.people[$0]?.releasedFrom != nil }) / Double(max(1, labor.ids.count))
        for id in labor.ids where !kept.contains(id) {
            guard let person = labor.people[id], let plot = person.releasedFrom, let origin = origins[plot] else { continue }
            let patience = Double(person.body.temperament)
            let propensity = max(person.carry == 2 ? 1.0 : person.severity,
                (1 - exp(-person.jobless.age / 900)) * Curve.ss(0.25, 0.6, unemployed))
            guard patience < propensity else { continue }
            let order = destinations[plot] ?? camps.indices.sorted { (origin.cityDistance(camps[$0]), $0) < (origin.cityDistance(camps[$1]), $1) }
            destinations[plot] = order
            // Keep a free bed in another clearing ahead of a new overflow ring.
            var overflow: (site: Int, slot: Int)?
            for i in order {
                if let j = next[i].firstIndex(where: { $0.pack == nil && $0.people.count == 1 }) {
                    next[i][j].people.append(id); kept.insert(id); break
                }
                var slot = 0
                while next[i].contains(where: { $0.slot == slot }) { slot += 1 }
                if CityCampgroundLayout.tents.indices.contains(slot) { overflow = (i, slot); break }
                guard overflow == nil else { continue }
                let ground = clearances[i] ?? ((camps.indices.lazy.filter { $0 != i }
                    .map { camps[i].cityDistance(camps[$0]) }.min() ?? .infinity) - 4) / 2
                clearances[i] = ground
                let tent = CityCampgroundLayout.ringTent(slot)
                if hypot(tent.center.x, tent.center.y) <= ground { overflow = (i, slot) }
            }
            if !kept.contains(id), let pitch = overflow {
                next[pitch.site].append(.init(plot: plot, slot: pitch.slot, since: date, people: [id], age: person.jobless.age))
                kept.insert(id)
            }
        }
        groups = next; memberIDs = kept
    }
}
}
struct CityCampgroundState: Equatable, Sendable { static let stokeDuration: TimeInterval = 1.1
    private let roster: LaborLedger.Camps, camp: Int; let light: CityPixelLight?, fireIntensity: Double, stokeProgress: Double?, tentCount: Int
    var entries: [LaborLedger.Camps.Entry] { roster.tents(camp) }; var reasonText: String { roster.reasonText(camp) }
    init(roster: LaborLedger.Camps, camp: Int, center: CGPoint, seed: Int, policy: CityWorldPolicy, beat: Double, date: Date, stokedAt: Date? = nil, reduceMotion: Bool = false) {
        (self.roster, self.camp, tentCount) = (roster, camp, roster.count(camp) / 2)
        fireIntensity = tentCount > 0 ? policy.campfireIntensity : 0
        guard fireIntensity > 0 else { (light, stokeProgress) = (nil, nil); return }
        stokeProgress = reduceMotion ? nil : stokedAt.flatMap { let elapsed = date.timeIntervalSince($0)
            return 0 <= elapsed && elapsed < Self.stokeDuration ? elapsed / Self.stokeDuration : nil }
        let phase = Double(seed % 6_283) / 1_000, coals = fireIntensity < CityVoxelProps.campfireCoalsThreshold
        let flicker = reduceMotion ? 1
            : 1 + 0.14 * Motion.wave(beat, hz: 8.4 / (2 * .pi), phase: phase) + 0.075 * Motion.wave(beat, hz: 17.9 / (2 * .pi), phase: phase * 2)
        let stoke = stokeProgress.map { 0.56 * sin($0 * .pi) } ?? 0
        let lightZ = coals ? CityScale.world(4) : CityScale.Prop.campfire.height * 0.7
        light = .world(.init(Float(center.x), Float(center.y), Float(lightZ)), 0xFF983F, 4.8, Float((1.65 * flicker + stoke) * fireIntensity)) } }
enum IsoProjection { static let s: CGFloat = 5.5, fy: CGFloat = 3.4, fz: CGFloat = 5.5, ox: CGFloat = 250, oy: CGFloat = 30
    static func project(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> CGPoint { CGPoint(x: (x - y) * s + ox, y: (x + y) * fy - z * fz + oy) }
    static func project(_ p: SIMD3<Float>) -> CGPoint { project(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z)) }
    static func project(_ p: CGPoint, _ z: CGFloat) -> CGPoint { project(p.x, p.y, z) }
    static func project(_ a: CityAgentFrame) -> CGPoint { project(a.x, a.y, a.z) }
    static func project(_ line: CityLine) -> [CGPoint] { line.map { project($0.0, $0.1) } }
    static func corners(_ r: CGRect, z: CGFloat = 0) -> [CGPoint] {
        [project(r.minX, r.minY, z), project(r.maxX, r.minY, z), project(r.maxX, r.maxY, z), project(r.minX, r.maxY, z)] }
    static func socket(_ local: SIMD3<Float>, scale: CGFloat, at anchor: CGPoint) -> CGPoint {
        let pitch = CityScale.pitch(scale), offset = project(CGFloat(local.x) * pitch, CGFloat(local.y) * pitch, CGFloat(local.z) * pitch)
        return CGPoint(x: anchor.x + (offset.x - ox), y: anchor.y + (offset.y - oy))
    }
    static func axes(_ cosine: Float, _ sine: Float) -> (SIMD2<Float>, SIMD2<Float>) {
        let pitch = Float(fy / s)
        return (SIMD2(cosine - sine, pitch * (cosine + sine)), SIMD2(-sine - cosine, pitch * (cosine - sine)))
    }
    // A pre-rasterized silhouette is an offset, not a second projected world position.
    static func bounds(_ rect: CGRect, at anchor: CGPoint, scale: CGFloat = 1) -> CGRect {
        guard !rect.isNull else { return .null }
        return CGRect(x: anchor.x + rect.minX * scale, y: anchor.y + rect.minY * scale,
                      width: rect.width * scale, height: rect.height * scale)
    }
    static func bounds(_ car: CityVehicle) -> CGRect {
        let hull = car.roadHull, d = car.voxelHeading.direction, p = project(car.worldPosition, car.surfaceZ)
        let slope = abs(d.dx + d.dy), rise = abs(d.dx - d.dy)
        let x = (rise * hull.length + slope * hull.width) * s / 2
        let y = (slope * hull.length + rise * hull.width) * fy / 2, h = hull.height * fz
        let rect = CGRect(x: p.x - x, y: p.y - y - h, width: x * 2, height: y * 2 + h).cityInset(-CityScale.projectedTexel)
        guard let staging = car.staging else { return rect }
        let end = project(car.worldPosition.cityShift(d, -car.trailerLength), car.surfaceZ)
        return rect.union(rect.offsetBy(dx: end.x - p.x, dy: end.y - p.y))
            .insetBy(dx: 0, dy: -fz * CityScale.world(staging.own ? 20 : 10) * CityScale.Vehicle.scale)
    }
    static func bounds(_ box: CityWorldBox) -> CGRect {
        let top = project(box.minX, box.minY, box.maxZ).y, bottom = project(box.maxX, box.maxY, box.minZ).y
        let left = project(box.minX, box.maxY).x, right = project(box.maxX, box.minY).x
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
    static func unproject(_ p: CGPoint, z: CGFloat = 0) -> (x: CGFloat, y: CGFloat) { let a = (p.x - ox) / s, b = (p.y + z * fz - oy) / fy
        return ((a + b) / 2, (b - a) / 2) }
    static func groundLimits(_ rect: CGRect) -> (min: CGPoint, max: CGPoint) { let nw = unproject(rect.origin), ne = unproject(CGPoint(x: rect.maxX, y: rect.minY))
        let sw = unproject(CGPoint(x: rect.minX, y: rect.maxY)), se = unproject(rect.cityEnd)
        return (CGPoint(x: nw.x, y: ne.y), CGPoint(x: se.x, y: sw.y)) }
    static func groundWindow(_ rect: CGRect) -> CGRect { let (lo, hi) = groundLimits(rect)
        return CGRect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y) }
    // Order by position along the viewing ray. Footprints use ground contact;
    // suspended particles have no support and use their actual altitude.
    static let raySlope = fz / (2 * fy)
    enum Plane: CGFloat { case floor = -0.01, seat = -0.001, body = 0, trim = 0.01 }
    static func sortKey(x: CGFloat, y: CGFloat, z: CGFloat = 0, plane: Plane = .body) -> CGFloat {
        x + y + z / raySlope + plane.rawValue
    }
    static func sortKey(_ point: CGPoint, z: CGFloat = 0, plane: Plane = .body) -> CGFloat {
        sortKey(x: point.x, y: point.y, z: z, plane: plane)
    }
    static func sortKey(_ box: CityWorldBox, plane: Plane = .body) -> CGFloat {
        sortKey(x: (box.minX + box.maxX) / 2, y: (box.minY + box.maxY) / 2, z: box.minZ, plane: plane)
    }
}
extension CityWorldAnchor { var projected: CGPoint { IsoProjection.project(x, y, z) } }
extension CityWorldBox {
    var centroidKey: CGFloat { IsoProjection.sortKey(self) }
    var projectedBounds: CGRect { IsoProjection.bounds(self) }
}
enum CityScale {
    // One authoring lattice for geometry, sockets, collision and projection. A standing
    // adult is the ruler; camera scale never enters a physical dimension.
    static let groundTexelsPerWorldUnit: CGFloat = 36
    static let projectedTexel = IsoProjection.s / groundTexelsPerWorldUnit
    static func density(_ scale: CGFloat) -> CGFloat { groundTexelsPerWorldUnit / scale }
    static func pitch(_ scale: CGFloat) -> CGFloat { scale / groundTexelsPerWorldUnit }
    static let metresPerTexel = 1.75 / CGFloat(humanHeightTexels)
    static func voxels(metres: CGFloat) -> Int { Int((metres / metresPerTexel).rounded()) }
    // A storey is one authored façade course, not the height of its doorway.
    static let storeyTexels = 58
    static let roofMast = (threshold: world(5 * storeyTexels), height: world(storeyTexels))
    enum PierLens {
        static let height: CGFloat = 6.2
        static let sill = 191, radius = storeyTexels / 3, rib = radius / 4
        static let beam = sill + radius / 2
    }
    // The clinic has high-bay clearance for a stacked ambulance apron and service chase.
    static let hospitalStoreyTexels = texels(2.4)
    static let portalHeightLimit = voxels(metres: 3)
    static let bridgeScale: CGFloat = 2, terrainScale: CGFloat = 2, successionScale: CGFloat = 3
    static let waterfrontScale: CGFloat = 2, watercraftScale: CGFloat = 2
    static let rotorcraftScale: CGFloat = 2.45, balloonScale: CGFloat = 2, saucerScale: CGFloat = 1.25
    static let kingScale: CGFloat = 4, theaterScale: CGFloat = 2.65, basaltScale: CGFloat = 4
    static let dragonSampling = 2, dragonScale = stature(9, crown: 78)
    static let gullScale = rigPitch(metres: 0.72, texels: 16), swiftScale = rigPitch(metres: 0.64, texels: 16)
    static let abyssScale = stature(12, crown: 75), tentacleScale = stature(9, crown: 49)
    static let meteorScale: CGFloat = 1.35, scorchedFernScale: CGFloat = 1.15
    static func screeScale(_ jitter: CGFloat) -> CGFloat { 0.95 + jitter * 0.17 }
    static func fernScale(_ index: Int) -> CGFloat { 1.12 + CGFloat(index % 4) * 0.17 }
    static let tapeHeightTexels = voxels(metres: 1)
    static let tapeStripeTexels = voxels(metres: 0.3)
    static let gateHalfSpan = voxels(metres: 0.85)
    static let gateHeight = tapeHeightTexels + 4
    enum Block {
        static let curbReach: CGFloat = 3.5
        static let apron = humanHeight / 2, grass = humanHeightTexels / 4
        static let shutterPitch = max(1, grass / 2)
    }
    struct ShopFront {
        let x, y, z: CGFloat, width, height: Int
    }
    static let gateRadius = world(gateHalfSpan + 3)
    static let woodBirdScale: CGFloat = 0.8
    static let flightDeckFanScale: CGFloat = 2
    static let flightDeckFan = Extent(30, 18, 2)
    static let tractorCrystalScale: CGFloat = 2.3
    // Province-only cartographic marks, not substitutes for a street model.
    static func world(_ texels: Int) -> CGFloat { CGFloat(texels) / groundTexelsPerWorldUnit }
    static func texels(_ world: CGFloat) -> Int { Int((world * groundTexelsPerWorldUnit).rounded()) }
    static func rigPitch(metres: CGFloat, texels: Int) -> CGFloat { metres / (CGFloat(texels) * metresPerTexel) }
    enum Medical {
        static let bedLength = humanHeightTexels + 4, bedWidth = humanShoulderTexels + 2
        static let rail = bedWidth / 2 - 1, grip = bedLength / 2 + 2
        static let carry = voxels(metres: 0.8), cot = voxels(metres: 0.55)
    }
    static let counterHeight = voxels(metres: 0.95), barrelHeight = voxels(metres: 0.9)
    static let plotSlabHeightTexels = 6
    static var plotSlabHeight: CGFloat { world(plotSlabHeightTexels) }
    struct Extent { let lengthTexels, widthTexels, heightTexels: Int
        init(_ length: Int, _ width: Int, _ height: Int) { (lengthTexels, widthTexels, heightTexels) = (length, width, height) }
        var length: CGFloat { CityScale.world(lengthTexels) }
        var width: CGFloat { CityScale.world(widthTexels) }
        var height: CGFloat { CityScale.world(heightTexels) } }
    static let boardingPitch = world(3 * humanShoulderTexels)
    // A moving disc includes elbow swing; navigation additionally allows passing room.
    static let walkerRadius = world(humanShoulderTexels)
    static let walkerClearance = walkerRadius * 1.26
    static let uniformRadius = walkerRadius * 1.08, armouredRadius = walkerRadius * 1.15
    static let dogRadius = world(corgiLengthTexels) * 0.38
    static let trafficBuffer = Float(walkerClearance - walkerRadius)
    static let humanHeightTexels = 24, humanShoulderTexels = 10, umbrellaHeightTexels = 30
    static let humanSittingHeightTexels = 21, corgiHeightTexels = 7, corgiLengthTexels = 17
    static let corgiSittingHeightTexels = 7
    static var humanHeight: CGFloat { world(humanHeightTexels) }
    static var corgiHeight: CGFloat { world(corgiHeightTexels) }
    enum Vehicle: String, CaseIterable { case sedan, taxi, van, serviceTruck
        private var extent: Extent {
            switch self {
            // The hulls are sculpted for these exact sizes. Fitting them to real metres squashed the cars.
            case .sedan: Extent(76, 32, 24)
            case .taxi: Extent(76, 32, 28)
            case .van, .serviceTruck:
                Extent(voxels(metres: self == .van ? 6 : 6.125), voxels(metres: 2.48), voxels(metres: 2.26)) } }
        /// Toy proportions: a true-to-life car is three pixels in the fitted view. Every hull is drawn, parked and driven at this scale.
        static let scale: CGFloat = 1.25
        static let maximumTurningRadius = serviceTruck.turningRadius
        var turningRadius: CGFloat { hypot(length, width) / 2 }
        static func responseHeight(fire: Bool) -> CGFloat { world(fire ? 37 : 34) * scale }
        var lengthTexels: Int { extent.lengthTexels }
        var widthTexels: Int { extent.widthTexels }
        var heightTexels: Int { extent.heightTexels }
        var length: CGFloat { extent.length * Self.scale }
        var width: CGFloat { extent.width * Self.scale }
        var height: CGFloat { extent.height * Self.scale } }
    enum Watercraft { static let ferry = Extent(120, 40, 60), rowboat = Extent(60, 28, 14), duck = Extent(10, 4, 5) }
    enum Prop { static let hydrant = Extent(10, 10, 10), mailbox = Extent(14, 10, 18), bench = Extent(28, 10, 15)
        static let planter = Extent(16, 16, 15), streetLamp = Extent(16, 16, 94)
        static let serverRack = Extent(20, 20, 32), loadingPallet = Extent(28, 24, 20)
        static let campTent = Extent(34, 28, 20), campBackpack = Extent(6, 4, 7), campThermos = Extent(2, 2, 4)
        static let campLogBench = Extent(22, 8, CityScale.campLogBenchSeatHeightTexels)
        static let campMug = Extent(3, 2, 2), campBedroll = Extent(14, 10, 3), campfire = Extent(16, 14, 13)
        static let fountain = Extent(96, 96, 30), cart = Extent(46, 46, 56), picnicBlanket = Extent(50, 40, 2)
        static let picnicBasket = Extent(10, 8, 8), kite = Extent(12, 2, 12), playBall = Extent(6, 6, 6)
        static let gardenBed = Extent(28, 16, 8), wateringCan = Extent(8, 6, 6)
        static let bistroTable = Extent(16, 16, 11), bistroChair = Extent(8, 8, 12) }
    static let benchSeatHeightTexels = 7, campLogBenchSeatHeightTexels = benchSeatHeightTexels
    static let bistroChairSeatHeightTexels = benchSeatHeightTexels, sidewalkWidth: CGFloat = 1
    static let doorLeafHeightTexels = voxels(metres: 2.1)
    static let minBuildingDoorHeightTexels = doorLeafHeightTexels + 2, minBuildingDoorWidthTexels = 17
    static let plotTreeHeightTexels = 123...165, woodlandTreeHeightTexels = 166...223
    static let giantTreeHeightTexels = 166, giantTreeTrunkRadiusTexels = 13, giantTreeScale: CGFloat = 4
    static var giantTreeHeight: CGFloat { world(giantTreeHeightTexels) * giantTreeScale }
    static let campgroundScale: CGFloat = 1, islandScale: CGFloat = 3
    // Rig-space envelopes: planted golem boot (±40, ±54), kaiju stride and hip (±36, ±26).
    // Bind-pose crowns in sculpt texels. The sleeping warden straightens
    // another 24 texels; breathing and a thermal roar still lift the head.
    static func stature(_ storeys: Int, crown: Int) -> CGFloat { CGFloat(storeys * storeyTexels) / CGFloat(crown) }
    static let titanStoreys = 16
    static let titanScale = stature(titanStoreys, crown: 139), kaijuScale = stature(11, crown: 96)
    /// Ground speed grows with the legs, so the guardian keeps its cadence at any stature.
    static let titanPace: Float = 0.24 * Float(titanStoreys)
    static let titanHeight = world(163) * titanScale, kaijuHeight = world(96) * kaijuScale
    static let footRadius = Float(world(11) * kaijuScale)
    static let titanRadius = hypot(CGFloat(40), 54) * titanScale / groundTexelsPerWorldUnit
    static let kaijuAimZ = kaijuHeight * 0.7
    static let kaijuRadius = hypot(CGFloat(36), 26) * kaijuScale / groundTexelsPerWorldUnit
    static let titanReach = hypot(CGFloat(73), 34) * titanScale / groundTexelsPerWorldUnit
    static let kaijuReach = world(58) * kaijuScale // Maximum forward claw socket in rig space.
    }
struct CityCamera: Equatable, Sendable { var scale: CGFloat, translation: CGSize
    static let scaleRange: ClosedRange<CGFloat> = 0.6...14.0, minimumScale: CGFloat = 0.000_001
    func apply(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + translation.width, y: p.y * scale + translation.height) }
    func invert(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - translation.width) / scale, y: (p.y - translation.height) / scale) }
    func placing(_ r: CGRect) -> CGRect { CGRect(origin: apply(r.origin), size: CGSize(width: r.width * scale, height: r.height * scale)) }
    mutating func zoom(by factor: CGFloat, anchor: CGPoint, fittedScale: CGFloat? = nil) {
        scale = Self.sanitizedScale(scale)
        let worldAtAnchor = invert(anchor), floor = min(Self.scaleRange.lowerBound, fittedScale.map(Self.sanitizedScale) ?? scale)
        scale = (scale * factor).clamped(to: floor...Self.scaleRange.upperBound)
        translation = CGSize(width: anchor.x - worldAtAnchor.x * scale, height: anchor.y - worldAtAnchor.y * scale) }
    private static func sanitizedScale(_ scale: CGFloat) -> CGFloat { scale.isFinite ? scale.clamped(to: minimumScale...scaleRange.upperBound) : minimumScale }
    mutating func clampTranslation(worldScreenBounds r: CGRect, viewport size: CGSize) {
        guard !r.isEmpty, size.width > 0, size.height > 0 else { return }
        func clamp(_ value: CGFloat, _ start: CGFloat, _ length: CGFloat, _ limit: CGFloat) -> CGFloat {
            let lo = start * scale, span = length * scale, keep = min(span * 0.2, limit)
            return value.clamped(to: (keep - (lo + span))...(limit - keep - lo)) }
        translation = CGSize(width: clamp(translation.width, r.minX, r.width, size.width), height: clamp(translation.height, r.minY, r.height, size.height))
    }
    static func centered(on point: CGPoint, scale: CGFloat, in size: CGSize) -> Self {
        Self(scale: scale, translation: CGSize(width: size.width / 2 - point.x * scale, height: size.height / 2 - point.y * scale)) }
    static func fitting(worldScreenBounds r: CGRect, in size: CGSize, margin: CGFloat, labelInset: CGFloat = 0) -> Self {
        guard !r.isEmpty, size.width > 0, size.height > 0 else { return Self(scale: 1, translation: .zero) }
        let w = max(0, size.width - margin * 2), h = max(0, size.height - margin * 2 - labelInset), scale = sanitizedScale(min(w / r.width, h / r.height).nextDown)
        var camera = centered(on: r.cityCenter, scale: scale, in: CGSize(width: size.width, height: size.height - labelInset))
        camera.clampTranslation(worldScreenBounds: r, viewport: size)
        return camera } }
enum ZoomBand: Equatable, Sendable { case province, city, street
    init(scale: CGFloat) { self = scale < 1.2 ? .province : scale < 2.6 ? .city : .street }
    static func next(from current: ZoomBand, scale: CGFloat) -> ZoomBand { if current == .province { return ZoomBand(scale: scale) }
        if scale < 1.08 { return .province }
        return current == .street ? (scale < 2.35 ? .city : .street) : (scale >= 2.6 ? .street : .city) } }
extension Comparable { func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) } }
enum CityRandom {
    struct Mulberry32: Sendable {
        private var state: UInt32
        init(seed: UInt32) { state = seed }
        mutating func next() -> Double {
            state &+= 0x6D2B_79F5
            var value = (state ^ (state >> 15)) &* (1 | state)
            value = (value &+ ((value ^ (value >> 7)) &* (61 | value))) ^ value
            return Double(value ^ (value >> 14)) / 4_294_967_296 } }
    static func stringHash(_ string: String) -> UInt32 {
        string.utf16.reduce(UInt32(2_166_136_261)) { hash, codeUnit in
            (hash ^ UInt32(codeUnit)) &* 16_777_619 } }
    static func hashFraction(_ first: Int, _ second: Int) -> Double {
        let seed = UInt32(truncatingIfNeeded: first) &* 374_761_393 ^ UInt32(truncatingIfNeeded: second) &* 668_265_263
        let value = (seed ^ (seed >> 13)) &* 1_274_126_177
        return Double(value ^ (value >> 16)) / 4_294_967_296 } }
