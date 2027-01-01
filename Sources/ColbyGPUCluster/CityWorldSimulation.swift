import CryptoKit
import Foundation
import os
import simd
import SwiftUI
import WorldSim
import struct GodWorld.LightningStrike
struct Breach: Equatable, Sendable { let texel: SIMD3<Int16>; var radius: UInt8, burn: UInt8 }
extension SiteState {
    static func thermalHistory(_ node: ClusterNode) -> Double? { node.trend?.thermal30m }
    static func recentDuty(_ node: ClusterNode) -> Double? { node.trend?.duty30m.flatMap { (0...1).contains($0) ? $0 : nil } }
    static func hardwareFault(_ node: ClusterNode) -> Double? { node.trend?.hwFault }
    static func incidentHistory(_ node: ClusterNode) -> Double? { node.trend?.faults2d }
    static func lastActive(_ n: ClusterNode) -> Date? { n.trend?.lastActiveAt }
    mutating func sample(_ plot: CityPlot, _ site: Observation, _ cue: CityTelemetryDirectives.Plot?, waiting: Bool) {
        let n = plot.node, reading = cue?.activity ?? SiteActivity(plot, slot: nil)
        allocated = site.occupancy == .allocated || (site.occupancy == .reserved && plot.facts.occupied)
        (handoffPending, health, fortified, downFor) = (waiting, site.health, site.fortified, site.downFor)
        compute = allocated ? Float(reading.measuredCompute ?? 0) : 0
        vram = allocated ? Float(reading.memory ?? 0) : 0
        thermal = reading.heat + 0.4 * Float(Curve.ss(1, 3, site.depth(.throttle)))
        (duty, wear) = (n.trend?.duty3d.map(Float.init), n.trend?.wear24h.map(Float.init)) }
    static func queue(_ snapshot: ClusterSnapshot) -> Double {
        snapshot.queue10m ?? snapshot.pending.lazy.filter { $0.queueKind == .gpu }
            .reduce(0.0) { $0 + Double($1.requestedGPUCount ?? 0) } / Double(max(1, snapshot.totalGPUs)) }
}
struct SiteState: Sendable {
    var allocated = false, handoffPending = false, health: RuinTier?, fortified = false, downFor: TimeInterval = 0
    var compute: Float = 0, vram: Float = 0, thermal: Float = 0, duty: Float?, wear: Float?
    var locked: Bool { fortified || health != nil }
    var containmentStrength: Double? { fortified ? 0 : health == nil ? nil : 1 - Curve.ss(3600, 10800, downFor) }
    // Scheduler fill, construction phase and rendered use are different axes. A
    // reservation blocks entry without evicting an already allocated tenant.
    enum Mode: Equatable, Sendable { case lit, vacant, half, closed, unknown }
    enum Phase: UInt8, CaseIterable, Sendable { case vacant, impacted, infested, swept, surveyed, foundations, occupied }
    enum BuildingUse: String, Sendable { case free, allocated, drained, unknown, building
      var acceptsOccupants: Bool { self == .free || self == .allocated } }
    static func buildingUse(_ plot: CityPlot, slot: Int? = nil) -> BuildingUse {
        if plot.node.cityOutage { return .drained }
        if plot.facts.status == .unknown { return .unknown }
        if plot.mode == .closed { return .drained }
        if plot.mode == .unknown { return .unknown }
        if slot == 0 && plot.hasStartingJob { return .building }
        return plot.facts.occupied ? .allocated : .free
    }

    var hazard = DurationIntegrator()
    var repairing = false, soot: UInt8 = 0
    var massing: UInt8 = 0, massingTarget: UInt8 = 0, massingProgress: Float = 0, baseCourse: Float = 0, lastMasonStep = -1
    /// Cleared to the ground while nobody held it. The next tenant builds up from foundations.
    var razed = false
    var renovating: Bool { baseCourse != Float(massingTarget) }
    var level: Float { baseCourse + (Float(massingTarget) - baseCourse) * massingProgress }
    var course: UInt8 { UInt8((level * 1.5).rounded()) }
    mutating func retarget(_ duty: Float) {
        let next: UInt8 = duty >= 0.70 || massingTarget == 2 && duty >= 0.55 ? 2 :
            duty >= 0.35 || massingTarget > 0 && duty >= 0.20 ? 1 : 0
        guard next != massingTarget else { return }
        baseCourse = level; massingTarget = next; massingProgress = 0 }
    mutating func work(_ step: Int) {
        lastMasonStep = step
        massingProgress += Float(WorldClock.dt / 240)
        if massingProgress >= 0.99999 {
            (massing, baseCourse, massingProgress) = (massingTarget, Float(massingTarget), 0) } }
    struct Building: Equatable, Sendable { let id: BuildingID
        var integrity: Float = 1, breaches: [Breach] = [], healed: Float = 0
        var blastTrauma: Float16 = 0 }
    struct Zone: Sendable { var strain = CityMutationStrain.outbreak
        var strength: Double
        var recovered = false, blueprint: [Int] = [], towers: [Int] = [], cells: [Int] = []
        func phase(_ ord: UInt16, _ field: WorldField, _ motion: Locomotion) -> ContainmentPhase {
            if strength == 0 { return recovered ? .cleared : .lockdown }
            guard motion.spawned[ord] != nil else { return .spreading }
            if motion.bodies.contains(where: { $0.plot == ord && $0.hp > 0 && $0.surface != .water && $0.surface != .dead &&
                ($0.kind == .zombie || $0.kind == .runner && $0.turn >= 0) }) {
                return !blueprint.isEmpty || field.islandOrd[Int(ord)] ? .holding : .spreading }
            return cells.contains { field.infection[$0] > 0 } ? .sweeping : .cleared } }
    var life = Phase.occupied, buildings: [Building] = [], since = 0.0, progress = 1.0
    mutating func enter(_ next: Phase, _ time: Double) {
        (life, since, progress) = (next, time, next == .occupied ? 1 : 0)
        if next == .occupied { razed = false } }
    func condition(deckZ: CGFloat?, crashed: Bool, court: CGRect?, wear: Wear) -> BuildingPlan.Condition {
        let rise = life == .foundations ? max(1, Int(ceil(progress * 8))) : nil
        var result = BuildingPlan.Condition(ruin: health, decay: wear, progress: rise, course: course,
            remodel: renovating && life == .occupied && allocated, deckZ: deckZ, crashed: crashed, court: court)
        for b in buildings where b.integrity <= 0 { result.collapsed.insert(b.id.slot) }
        return result
    }
}
enum ContainmentPhase: UInt8, CaseIterable, Sendable { case spreading, holding, sweeping, cleared, lockdown }
struct Crew: Sendable { enum Phase: UInt8 { case idle, rolling, onScene, working, returning }
    let slot: Int, role: CityResponse, berth: CityPathGraph.Edge
    static let groundFleet: [CityResponse] = [.fire, .fire, .fire, .military, .military, .military, .tow, .utility]
    static let airFleet: [CityResponse] = [.fire, .military]
    static let stationCapacity = groundFleet.reduce(0) { $0 + capacity($1, reserve: 3) }
        + airFleet.reduce(0) { $0 + capacity($1, reserve: 2) }
    static func capacity(_ role: CityResponse, reserve: Int) -> Int {
        let count = Locomotion.squad(role).count; return count == 0 ? 0 : count + reserve }
    var reserve: UInt8 = 3, deployedMask: UInt8 = 0
    var commit = 0.0, urgency = 0.0
    var phase = Phase.idle, lane: CityPathGraph.Edge, s: CGFloat = 0, prevS: CGFloat = 0, target = 0, since = 0.0, plot = ""
    var mission = CityIntent<Int>.Order(), travel = CityIntent<CGPoint>()
    var goal: Int { mission.destination ?? 0 }
    var route: [CityPathGraph.Edge] = [], edge = 0, thermal: CityWorldAnchor?, body: Locomotion.Body, onTask: Double?
    /// Where a responder held up by people wants to be next. They step out of it.
    var clearing: Locomotion.Clearing?
    /// Shuttle payload: carried crates, job (1 cargo, 2 salvage, 3 tether), island slot, GPU drop ordinal.
    var crates: UInt8 = 0, job: UInt8 = 0, isle = 0, dropOrd: UInt16 = 0
    var air: CrewFlight? {
        get { if case .air(let air) = body.ctl { return air }; return nil }
        set { if let newValue { body.ctl = .air(newValue) } } }
    init(slot: Int, role: CityResponse, reserve: UInt8 = 3, deployedMask: UInt8 = 0, phase: Phase = .idle, lane: CityPathGraph.Edge, target: Int = 0, air: CrewFlight? = nil) {
        (self.slot, self.role, self.reserve, self.phase, self.lane, self.target, self.deployedMask) = (slot, role, reserve, phase, lane, target, deployedMask)
        berth = lane
        let kind: Locomotion.Kind = role == .ufo ? .ufo : air != nil ? .heli : role == .kaiju ? .kaiju : role == .golem ? .golem : .truck
        body = .init(id: CityIdentity.responder.id(UInt32(slot)), kind: kind, plot: 0, p: .init(Float(lane.start.x), Float(lane.start.y), role == .ufo ? 23 : 0), hp: 1)
        body.owner = .crew(slot); body.ctl = air.map(Locomotion.Controller.air) ?? .hold }
    func height(_ alpha: Double) -> CGFloat { CGFloat(body.position(alpha).z) }
    mutating func syncBody() { let p = lane.point(s), a = lane.point(prevS)
        body.prev = .init(Float(a.x), Float(a.y), body.prev.z); body.p = .init(Float(p.x), Float(p.y), body.p.z) }
    var id: String { switch role {
        case .kaiju, .ufo: role.rawValue
        case .shuttle: "shuttle-\(slot)"
        default: air == nil ? "crew-\(slot)" : role == .fire ? "fireHeli" : "milHeli" } }
    var deployed: Bool { phase == .onScene || phase == .working }
    /// Distance left on the committed route.
    var remaining: CGFloat {
        guard phase == .rolling else { return deployed ? 0 : .infinity }
        return route.dropFirst(edge + 1).reduce(lane.length - s) { $0 + $1.length } }
    static let loadWindow = 24.0
    var defaultReserve: UInt8 { role == .kaiju || role == .ufo || role == .shuttle ? 0 : air == nil ? 3 : 2 }
    func position(_ alpha: Double) -> CGPoint {
        role.isWalker ? CGPoint(city: body.position(alpha)) : lane.point(prevS + (s - prevS) * alpha)
    }
    func handContact(in field: WorldField) -> CGPoint {
        let p = position(1), hand = field.center(target), reach = CityScale.titanReach + 3
        return p.cityDistance(hand) <= reach ? hand : p.cityShift(p.cityUnit(to: hand), reach) }
    func groundHull(_ alpha: Double) -> Locomotion.VehicleHull? {
        guard role.isVehicle, air == nil, phase != .idle else { return nil }
        return .init(center: position(alpha), heading: lane.tangent(prevS + (s - prevS) * alpha), style: CityVehicle.roadStyle(forHash: role == .utility ? 7 : 9)) }
    func forEachDisc(_ visit: (CGPoint, Float) -> Void) {
        let p = position(1), t = body.kind.trait
        visit(p, t.radius)
        if role == .kaiju {
            let unit = CityScale.kaijuScale / CityScale.groundTexelsPerWorldUnit
            visit(p.cityShift(lane.heading, -55 * unit), Float(21 * unit))
            visit(p.cityShift(lane.heading, 38 * unit), Float(20 * unit)) }
    }
    // Patrols already out on the grid join on the last approach; retain the full return path.
    mutating func approach(_ path: [CityPathGraph.Edge], nearby: Bool, from firstEdge: Int = 0) {
        route = path; edge = nearby ? path.count - 1 : firstEdge; lane = path[edge]
        s = nearby ? max(0, lane.length - 9) : 0; prevS = s; phase = .rolling; syncBody() }
    fileprivate mutating func relane(_ a: CGPoint, _ b: CGPoint, advance: CGFloat = 0) {
        lane = .init(a, b, reversing: false)
        (prevS, s) = (0, min(lane.length, advance))
    }
    mutating func depart(_ now: Double) {
        thermal = nil; onTask = nil
        guard !route.isEmpty else { (phase, since) = (.returning, now); return }
        let p = position(1), i = deployed ? route.count - 1 : edge
        (phase, since, edge) = (.returning, now, i)
        // A truck goes back over the very stretch it came by, bends included.
        let e = route[i]
        if role.isVehicle, air == nil, lane.start == e.start, lane.end == e.end, s > 0 { (lane, prevS, s) = (e.slice(0, s).reversed, 0, 0) }
        else { relane(p, e.start) } } }
struct Crash: Equatable, Sendable { let cell: Int, id: String; var ignites = false, tow: Int8 = -1, crushed = false, point: CGPoint?, step = 0 }
struct WorldInputs: Equatable, Sendable { var crashes: [Crash] = [], parcels: [WorldState.Parcel] = [], campers: [Int]?, wind: SIMD2<Float>? }
enum WorldEvent: Equatable, Sendable {
    case thermalStrike(BuildingID, CGPoint), impact(CGPoint, job: String, plot: String, handoff: Bool)
    case ignite(Int32), extinguished(Int32), collapsed(BuildingID), containment(String, ContainmentPhase) }
struct WorldEventLog: Sendable {
    private var ring: [WorldEvent] = [], head = 0, phases: [String: ContainmentPhase] = [:]
    mutating func noteContainment(_ id: String, _ phase: ContainmentPhase) { guard phases[id] != phase else { return }
        phases[id] = phase; append(.containment(id, phase)) }
    private(set) var impacts: [String: String] = [:]
    var events: [WorldEvent] { head == 0 ? ring : Array(ring[head...] + ring[..<head]) }
    var inputs: [Int: WorldInputs] = [:]
    mutating func append(_ event: WorldEvent) {
        if case let .impact(_, job, id, handoff) = event {
            impacts[id] = job.isEmpty ? "impact crater" : "job \(job) finished · \(handoff ? "handoff impact" : "outbreak impact")" }
        if ring.count < 256 { ring.append(event) } else { ring[head] = event; head = (head + 1) & 255 } } }
struct SplitMix64: RandomNumberGenerator, Sendable { var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15; return Self.mix(state) }
    @inline(__always) fileprivate mutating func unitFloat() -> Float { Float(next() >> 40) / 16_777_216 }
    static func mix(_ state: UInt64) -> UInt64 {
        var z = (state ^ (state >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31) } }
enum Motion {
    static func cycle(_ beat: Double, period: Double) -> Double { beat - floor(beat / period) * period }
    static func wave(_ beat: Double, hz: Double, phase: Double = 0) -> Double { sin(beat * (2 * .pi * hz) + phase) }
    static func seconds(_ date: Date) -> Double { date.timeIntervalSinceReferenceDate }
    static func date(_ beat: Double) -> Date { Date(timeIntervalSinceReferenceDate: beat) } }
struct Impact: Sendable { let job: String, grand, handoff: Bool
    var siblings: [String] = [], violent = false }
struct FrameTime: Sendable {
    // Display link and wall time have different epochs. Convert once, before
    // handing the same target instant to the camera and simulation.
    let date: Date
    init(target: TimeInterval, mediaNow: TimeInterval, wallNow: Date) {
        date = wallNow + (target - mediaNow)
    }
}
struct WorldClock: Sendable {
    static let dt = 0.25
    var simTime = 0.0, step = 0, acc = 0.0
    private var last: Date?
    private(set) var skipped = 0..<0
    var tickDuration: Double { Double(step == skipped.upperBound ? skipped.count + 1 : 1) * Self.dt }
    func isWake(at date: Date, after gap: TimeInterval = 60) -> Bool { last.map { date.timeIntervalSince($0) > gap } ?? false }
    mutating func follow(_ source: Self?, at date: Date, paused: Bool, tick: (Self, Date) -> Void) {
        guard let source else { advance(to: date, paused: paused, tick: tick); return }
        if last != nil, !paused, step < source.step {
            for n in max(step + 1, source.skipped.upperBound, isWake(at: date) ? source.step - 7 : 0)...source.step {
                var next = source; next.step = n; next.simTime = Double(n) * Self.dt
                next.acc += Double(source.step - n) * Self.dt
                tick(next, date - next.acc) } }
        self = source }
    func beat(at date: Date) -> Double { simTime + acc + max(0, date.timeIntervalSince(last ?? date)) }
    // A hidden display has no frames to present. Preserve wall-time phase and
    // leave just the newest complete tick for the world and all its followers.
    mutating func coalesceDisplayGap(to date: Date) {
        guard let prior = last, date > prior else { return }
        let skip = Int((date.timeIntervalSince(prior) + acc + 1e-7) / Self.dt) - 1
        guard skip > 0 else { return }
        let elapsed = Double(skip) * Self.dt
        skipped = (step + 1)..<(step + skip + 1)
        last = prior + elapsed
        step += skip
        simTime += elapsed
    }
    mutating func advance(to date: Date, paused: Bool, coalescingWake: Bool = false, tick: (Self, Date) -> Void) { guard let prior = last else { last = date; return }
        guard date > prior else { return }
        last = date
        guard !paused else { return }
        let elapsed = date.timeIntervalSince(prior)
        acc += elapsed
        if coalescingWake, elapsed > 60 {
            let skip = Int((acc + 1e-7) / Self.dt) - 8, duration = Double(skip) * Self.dt
            skipped = (step + 1)..<(step + skip + 1); step += skip; simTime += duration; acc -= duration }
        while acc + 1e-7 >= Self.dt {
            acc -= Self.dt; simTime += Self.dt; step += 1
            tick(self, date - acc) } } }
private extension CityAtmosphere {
    var surfaceGrade: Grade {
        grade.approach(overcast, max(wetness, 0.8 * liquid), snowCover, chill, Self.phi(dread),
                       max(autumn, dormant * 2 / 3), dayOfYear: dayOfYear)
    }
}
struct WorldSky: Sendable {
    var atmosphere = CityAtmosphere.june
    var storm: Double { atmosphere.storm }
    var queueTarget = 0.0
    private var gradeAt: Date?
    static let campusZone = TimeZone(identifier: "America/New_York")!
    static func localSeconds(at date: Date, in zone: TimeZone = campusZone) -> Double {
        date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
    }
    static func hour(at date: Date) -> Double { Motion.cycle(localSeconds(at: date), period: 86_400) / 3600 }
    private var queueStorm = 0.0
    var tier: WeatherTier { WeatherTier(storm: queueStorm) }
    /// The weather is what a god says, at once.
    mutating func command(_ weather: CityDecree.Weather) { queueTarget = weather.storm; queueStorm = weather.storm
        atmosphere.overcast = Curve.ss(0.25, 0.9, CityAtmosphere.cloud(storm: weather.storm)); atmosphere.tempC = weather.tempC }
    mutating func advance(queue: Double, at date: Date, dt: Double, demo: Bool = false, dayFraction: Double? = nil,
                          stormOverride: Double? = nil, airOverride: Double? = nil, dread: Double = 0, fire: Double = 0, wind: Double = 0) {
        queueTarget = queue
        let initial = gradeAt == nil
        func smooth(_ x: Double, _ target: Double, rise: Double, fall: Double) -> Double {
            x + (target - x) * Curve.lag(dt, target > x ? rise : fall) }
        var a = atmosphere
        let solar = CityPalette.solarGeometry(date), pin = CityPalette.pinnedDayFraction
        a.dayOfYear = CityPalette.pinnedDayOfYear ?? (demo || pin != nil ? CityPalette.midsummer : solar.dayOfYear)
        a.sunPeak = CityPalette.sunPeak(dayOfYear: a.dayOfYear)
        queueStorm = smooth(queueStorm, max(0, queue), rise: 60, fall: 180)
        a.storm = stormOverride ?? queueStorm
        a.cloud = CityAtmosphere.cloud(storm: a.storm)
        let overcast = Curve.ss(0.25, 0.9, a.cloud)
        a.overcast = initial || stormOverride != nil ? overcast : smooth(a.overcast, overcast, rise: 30, fall: 90)
        let temp = airOverride ?? CityPalette.climate(dayOfYear: a.dayOfYear, t: pin ?? dayFraction ?? solar.t, overcast: a.overcast)
        a.tempC = initial ? temp : smooth(a.tempC, temp, rise: 120, fall: 120)
        a.coldness = CityAtmosphere.coldness(tempC: a.tempC)
        a.precip = CityAtmosphere.precipitation(storm: a.storm)
        a.dread = dread; a.ash = 0.8 * CityAtmosphere.phi(dread) + CityAtmosphere.phi(fire / 400)
        a.strikeRate = CityAtmosphere.strikeRate(storm: a.storm, coldness: a.coldness, dread: dread)
        a.wind = SIMD2(0.90, -0.43) * (wind + 0.3 * CityAtmosphere.phi(a.storm))
        (a.autumn, a.dormant) = CityPalette.foliage(dayOfYear: a.dayOfYear)
        if gradeAt.map({ $0 + 20 <= date }) != false {
            let next = a.surfaceGrade
            if next != a.grade || initial { a.grade = next; gradeAt = date } }
        atmosphere = a } }
struct FireCluster: Sendable { let id, cell: Int, point: CGPoint, z: CGFloat, plotID: String, intensity, mass: Double }
struct Blast: Sendable {
    var o: SIMD3<Float>; let e, heat, couple: Float; var r, rPrev: Float; let r0, rMax: Float; let id: UInt32; var age: Float
    var mossSeed: Float = 0
    init(o: SIMD3<Float>, e: Float, heat: Float, couple: Float, id: UInt32, mossSeed: Float = 0) {
        self.o = o; self.e = e; self.heat = heat; self.couple = couple; self.id = id; self.mossSeed = mossSeed
        let k = cbrtf(e); r0 = Self.reach(e); rMax = r0 * cbrtf(max(0, k / 0.05 - 1)); (r, rPrev, age) = (0, 0, 0) }
    var bowl: Float { 0.55 * r0 }
    /// The energy of a meteor, and how far its blast is still strong.
    static func meteor(_ grand: Bool) -> Float { grand ? 64 : 27 }
    static func reach(_ e: Float) -> Float { 1.6 * cbrtf(e) }
    func pressure(_ d: Float) -> Float { let u = d / r0; return (r0 / 1.6) / (1 + u * u * u) }
}
struct Fixtures: Sendable {
    struct Entry: Sendable { let kind: Structure.Kind, cell: Int, point: CGPoint, z, height: CGFloat, mass: Float
        var source = -1 }
    struct Arc: Sendable { let fixture, step: Int }
    private(set) var entries: [Entry] = [], x: [Float16] = [], t: [Float16] = [], w: [Float16] = []
    private(set) var lean: [SIMD2<Float16>] = [], active: [UInt16] = [], arcs: [Arc] = []
    private var slots: [Int] = [], sparkAcc: [Float] = [], offsets: [Int] = [], ids: [UInt16] = []
    private var byPoint: [CityFootKey: Int] = [:]
    var spans: Range<Int> = 0..<0, crossingSpans: Range<Int> = 0..<0
    init() {}
    init(scape: CityScape, paths: CitySceneStaticPaths, plans: [BuildingID: BuildingPlan], field: inout WorldField, seed: UInt64) {
        var counts = [Int](repeating: 0, count: field.fire.count)
        func add(_ kind: Structure.Kind, _ p: CGPoint, _ z: CGFloat, _ h: CGFloat, source: Int = -1, fuel: UInt8? = nil, scale: Float = 1) {
            guard let cell = field.index(p) else { return }
            let row = Structure.rows[Int(kind.rawValue)], id = entries.count
            let tau = 0.6 + 0.8 * Float(SplitMix64.mix(seed ^ UInt64(id)) & 255) / 255
            entries.append(.init(kind: kind, cell: cell, point: p, z: z, height: h, mass: row.m * tau * scale, source: source))
            byPoint[CityFootKey(p)] = id; counts[cell] += 1
            field.fuel[cell] = max(field.fuel[cell], fuel ?? row.fuel) }
        for p in scape.lamps { add(.pole, CGPoint(city: p), 0, CGFloat(CityVoxelProps.lanternLightHeight)) }
        for p in paths.placement.trafficSignals { add(.pole, p.position, 0, p.mastBox.maxZ) }
        for p in paths.placement.stopSigns { add(.pole, p.position, 0, p.worldBox.maxZ) }
        for p in paths.placement.props {
            let fuel: UInt8? = switch p.kind { case .hydrant, .mailbox: 0; default: nil }
            add(.furniture, .init(x: p.x, y: p.y), p.z, p.extent.height, fuel: fuel) }
        for tree in paths.forest {
            add(.tree, .init(x: tree.x, y: tree.y), paths.forestSurfaceZ(tree), CityVoxelTree.model(for: tree).height(tree), scale: tree.size > 4 ? 3 : 1) }
        for plot in scape.plots {
            let z = field.plotZ[Int(field.ordinal[plot.id] ?? 0)]
            for tree in plot.trees { add(.tree, .init(x: tree.x, y: tree.y), z, CityVoxelTree.model(for: tree).height(tree)) }
            if let p = CityVoxelRuins.barricadeAnchor(for: plot, occupancy: paths.occupancy) { add(.fence, p, z, 0.6) }
            if let frontage = paths.placement.telemetryFrontages[plot.id] {
                if let p = frontage.stanchions { add(.fence, p.cityFoot, p.z, 0.6) }
                let p = frontage.staging; add(.kiosk, p.cityFoot, p.z, 1.3) }
            for (slot, building) in plot.buildings.enumerated() {
                guard let site = plans[.init(plotID: plot.id, slot: slot)]?.scaffold,
                      let lift = CityRenderer.scaffoldLift(for: site, origin: CityVoxelBuildings.origin(plot: plot, building: building),
                                                          time: 0, reduceMotion: true) else { continue }
                add(.cradle, lift.foot.cityFoot, lift.top, 0.7) } }
        for (i, camp) in paths.campgrounds.enumerated() {
            for tent in CityCampgroundLayout.tents { add(.tent, camp.worldRect(tent).cityCenter, 0, tent.height, source: i) }
            for bench in CityCampgroundLayout.benches { add(.furniture, camp.worldRect(bench).cityCenter, 0, bench.height) } }
        let deck = CityBridge.deck, first = entries.count, count = max(4, Int(ceil(deck.height / 3)))
        for i in 0..<count { let y = deck.minY + deck.height * (CGFloat(i) + 0.5) / CGFloat(count)
            add(.span, .init(x: deck.midX, y: y), CityBridge.shared.surfaceZ(alongY: y), 0.45, source: i) }
        spans = first..<entries.count
        for c in field.valley?.crossings ?? [] { for i in 0..<c.count { let r = c.slice(i)
            add(.span, r.cityCenter, 0, 0.45, source: WorldField.crossingSource + entries.count - spans.upperBound, scale: c.kind == .stone ? 1 : 0.35) } }
        crossingSpans = spans.upperBound..<entries.count
        for socket in CityBridge.lampSockets {
            add(.pole, CGPoint(city: socket), CityBridge.lampBaseZ, CGFloat(socket.z) - CityBridge.lampBaseZ) }
        let n = entries.count
        x = .init(repeating: 1, count: n); t = .init(repeating: 0, count: n); w = t
        lean = .init(repeating: .zero, count: n); slots = .init(repeating: -1, count: n); sparkAcc = .init(repeating: 0, count: n)
        offsets.reserveCapacity(counts.count + 1); offsets.append(0)
        for count in counts { offsets.append(offsets.last! + count) }
        ids = .init(repeating: 0, count: n)
        var cursor = offsets
        for (i, entry) in entries.enumerated() { ids[cursor[entry.cell]] = UInt16(i); cursor[entry.cell] += 1 }
        active.reserveCapacity(n); arcs.reserveCapacity(32) }
    func fixture(at p: CGPoint) -> Int? { byPoint[CityFootKey(p)] }
    func integrity(at p: CGPoint) -> Float { fixture(at: p).map { Float(x[$0]) } ?? 1 }
    func direction(_ i: Int) -> SIMD2<Float> {
        let v = SIMD2(Float(lean[i].x), Float(lean[i].y)), length = simd_length(v)
        return length > 0 ? v / length : SIMD2(cos(Float(i) * 2.39996), sin(Float(i) * 2.39996)) }
    mutating func activate(_ i: Int) {
        guard slots[i] < 0 else { return }; slots[i] = active.count; active.append(UInt16(i)) }
    mutating func dose(_ i: Int, _ value: Float, _ direction: SIMD2<Float>) {
        guard value > 0 else { return }; activate(i); t[i] += Float16(value)
        let v = direction * value
        lean[i] += SIMD2(Float16(v.x), Float16(v.y)) }
    mutating func step(_ field: WorldField, motion: Locomotion, crews: [Crew], campers: [Int], tick: Int) {
        arcs.removeAll(keepingCapacity: true)
        if !offsets.isEmpty { for raw in field.active where field.fire[Int(raw)] > 0 {
            let cell = Int(raw); for k in offsets[cell]..<offsets[cell + 1] { activate(Int(ids[k])) } } }
        guard !active.isEmpty else { return }
        // Read the live utility squad once, not every body for every damaged fixture.
        var workers: [CGPoint] = []
        for k in motion.table.active.indices where motion.table.active[k].kind == .worker {
            let b = motion.table.active[k]
            if b.hp > 0, crews.indices.contains(b.slot), crews[b.slot].role == .utility { workers.append(CGPoint(city: b.p)) }
        }
        var cursor = 0
        let dt = Float(WorldClock.dt)
        while cursor < active.count {
            let i = Int(active[cursor]), entry = entries[i], c = entry.cell, row = Structure.rows[Int(entry.kind.rawValue)]
            let b = Float(field.burnt[c]) / 255, g = 0.25 + 0.75 * Float(field.moss[c]) / 255
            let fire = Curve.phi(Float(field.fire[c]) / 8)
            let crew = Float(workers.count { entry.point.cityDistance($0) <= 1.5 })
            let r: Float = switch entry.kind {
            case .tree: 0.0035 * g * (1 - Curve.psi(2 * b))
            case .pole, .kiosk, .cradle: 0.03 * crew
            case .furniture: 0.04 * crew
            case .fence: 0.05 * crew
            case .span: 0.006 * crew
            case .tent: 0.02 * Float(campers.indices.contains(entry.source) ? campers[entry.source] : 0)
            }
            let clear = 0.05 * crew + 0.0008 * g + 0.02 * fire
            let flame = entry.kind == .furniture && field.fuel[c] == 0 ? 0 : row.wf * fire * (0.4 + 0.6 * b)
            var xi = x[i], ti = t[i], wi = w[i]
            Structure.step(&xi, &ti, &wi, m: entry.mass, fire: flame, repair: r, clear: clear, kappa: row.kappa, dt: dt)
            (x[i], t[i], w[i]) = (xi, ti, wi)
            let v = lean[i] * Float16(1 - dt * 0.5 * Curve.ss(0.6, 1, Float(xi)))
            lean[i] = .init(Float16(Structure.settle(Float(v.x), 0)), Float16(Structure.settle(Float(v.y), 0)))
            if entry.kind == .pole {
                sparkAcc[i] += dt * 2.5 * Curve.ss(0.8, 0.35, Float(xi)) * Curve.ss(-0.5, 0.15, Float(xi)) * Float(field.power[c]) / 255
                while sparkAcc[i] >= 1 { sparkAcc[i] -= 1
                    if arcs.count == 32 { arcs.removeFirst() }; arcs.append(.init(fixture: i, step: tick)) } }
            if xi == 1, ti == 0, wi == 0, lean[i] == .zero, field.fire[c] == 0 {
                let last = Int(active.removeLast())
                if cursor < active.count { active[cursor] = UInt16(last); slots[last] = cursor }
                slots[i] = -1; sparkAcc[i] = 0
            } else { cursor += 1 } } }
}
/// One limb of the abyss above the water. `rise` is zero under it and one at full stretch.
struct CityTentacle: Equatable, Sendable { var point: CGPoint, z = CityWaterline.surfaceZ, rise: CGFloat = 1 }
final class WorldSnapshot: Sendable { let field: WorldField, plots: [String: SiteState], fires: [FireCluster], log: WorldEventLog, simTime: Double
    let craters: [String: CGPoint], structureRevision: Int, anchors: [Int: CityWorldAnchor]
    let containments: [String: SiteState.Zone], wrecks: [Int: Crash], beamPhase: Int, alpha: Double
    let crews: [Crew], stimuli: [Stimulus], step, spillCount: Int, pendingImpacts: [String: Int], impacts: [String: Impact]
    let parcels, landed: [WorldState.Parcel]
    let fixtures: Fixtures, blasts: [Blast]
    var beat: Double { simTime + alpha * WorldClock.dt }
    let motion: Locomotion, abyssSince, wardSince: Double?, damagePlots: Set<String>
    let medicine: CityMedicine
    let fleet: CityFleet?
    let changing: Set<String>, sky: WorldSky, kaijuHome: CityWorldDirector.RouteMetrics
    let ufoLease: WorldState.UFOLease?, carcosa: WorldState.CarcosaOmen?
    let isles: IslandMotion
    let cthulhuStage: CityFantasyFrame.Cthulhu.Stage?, cthulhuReason: String, cthulhuRise, carcosaRise: Double
    let omens: CitySkyOmens, abyssLevel: Double, tentacleReach: CGFloat, tentacleFlinch: Double, tentacles: [CityTentacle], giantClash: Double
    var court: CityCarcosaCourt? { carcosa?.court }
    func impactAge(_ id: String) -> Double { (Double(step - pendingImpacts[id]! + WorldState.fallSteps) + alpha) * WorldClock.dt }
    init(_ state: WorldState, showcase: Bool) {
        (field, plots, fires, log, simTime) = (state.field, state.plots, state.fires, state.log, state.clock.simTime)
        (craters, structureRevision, anchors) = (state.craters, state.structureRevision, state.anchors)
        (containments, wrecks) = (state.containments, state.wrecks)
        (crews, stimuli, motion) = (state.crews, state.stimuli, state.motion)
        medicine = state.medicine
        fleet = state.fleet
        isles = state.isles
        (parcels, landed) = (state.parcels, state.landed)
        (fixtures, blasts) = (state.fixtures, state.blasts)
        (abyssSince, wardSince, damagePlots) = (state.abyssSince, state.wardSince, state.damagePlots)
        (changing, sky, kaijuHome) = (state.changing, state.sky, state.kaijuHome)
        (step, spillCount, pendingImpacts, impacts) = (state.clock.step, state.spillCount, state.pendingImpacts, state.impacts)
        let a = (state.clock.acc / WorldClock.dt).clamped(to: 0...1)
        (beamPhase, alpha) = (showcase ? 15 : state.kaijuBeamTick % 40, a)
        (ufoLease, carcosa, cthulhuStage, cthulhuReason) = (state.ufoLease, state.carcosa, state.cthulhuStage, state.cthulhuReason)
        cthulhuRise = state.prevCthulhuRise + (state.cthulhuRise - state.prevCthulhuRise) * a
        carcosaRise = state.prevCarcosaRise + (state.carcosaRise - state.prevCarcosaRise) * a
        omens = .init(dread: state.prevDread + (state.dread - state.prevDread) * a, carcosa: carcosaRise, abyss: cthulhuRise, storm: sky.storm)
        (abyssLevel, tentacleReach, tentacleFlinch, tentacles, giantClash) = (cthulhuRise, state.tentacleReach, state.tentacleFlinch, state.tentacles, state.clash) }
    func impactText(_ id: String) -> String? { log.impacts[id] }
    /// The world class rebuilds poses from the integrated `IslandMotion` (W41 §10.1): telemetry poses are only targets.
    func livePoses(_ targets: [String: SitePose], sites: [String: SiteState.Observation]) -> [String: SitePose] { guard !isles.ord.isEmpty else { return targets }
        var out = targets
        for (k, o) in isles.ord.enumerated() { let id = field.plotIDs[Int(o) - 1]; guard let t = targets[id] else { continue }
            let plane = deck(k), site = sites[id]
            out[id] = SitePose(site: t.site, deckZ: plane.z, h: CGFloat(isles.h[k]), theta: CGFloat(isles.theta[k]),
                               wreck: CGFloat(isles.wreck[k]), tilt: plane.slope,
                               burn: CGFloat(site?.axes[.burn].depth(tau: 600) ?? 0), drown: CGFloat(log1p((site?.downFor ?? 0) / 600))) }
        return out }
    private func deck(_ k: Int) -> DeckPlane {
        let o = Int(isles.ord[k]), last = isles.previous[k]
        let next = SIMD3(isles.tilt[k].x, isles.tilt[k].y, isles.z[k])
        let p = last + (next - last) * Float(alpha)
        return .init(center: field.plotRects[o].cityCenter, z: CGFloat(p.z), slope: .init(p.x, p.y))
    }
    func surfaceZ(ordinal: UInt16, at point: CGPoint? = nil) -> CGFloat {
        guard field.islandOrd[Int(ordinal)], let k = isles.slot(ordinal) else { return field.plotZ[Int(ordinal)] }
        let plane = deck(k)
        return point.map { plane.height($0) + field.deckRelief(Int(ordinal), $0) } ?? plane.z
    }
    func winchPoint(_ b: Locomotion.Body, _ c: Crew, _ air: CrewFlight) -> SIMD3<Float> {
        air.point(b.member, c, surfaceZ(ordinal: b.plot, at: air.stations[b.member]), beat)
    }
    func phase(_ id: String) -> ContainmentPhase? { containments[id]?.phase(field.ordinal[id]!, field, motion) }
    func building(_ id: BuildingID) -> SiteState.Building? { plots[id.plotID]?.building(at: id.slot) }
    func anchor(_ i: Int) -> CityWorldAnchor { if let a = anchors[i] { return a }
        let p = field.center(i)
        return .init(x: p.x, y: p.y, z: surfaceZ(ordinal: field.plot[i], at: p)) } }
/// Deck physics is indexed by civic slot. Only the ledger owns duration history.
struct IslandMotion: Equatable, Sendable {
    var ord: [UInt16] = [], z: [Float] = [], vz: [Float] = [], h: [Float] = [], hT: [Float] = [], zf: [Float] = []
    private(set) var previous: [SIMD3<Float>] = []
    var rest: [Float] = [], depth: [Float] = [], area: [Float] = [], axis: [SIMD2<Float>] = []
    var theta: [Float] = [], u: [Float] = [], gamma: [Float] = [], dest: [UInt16] = [], stock: [Float] = [], wreck: [Float] = []
    var rig: [Float] = [], splash: [Float] = [], blast: [Float] = [], dust: [Float] = [], tilt: [SIMD2<Float>] = []
    var wreckT: [Float] = []
    func targetZ(_ k: Int) -> Float { rest[k] + (zf[k] - rest[k]) * hT[k] }
    /// W41 §5.5/§7.3: shuttle tether pull (1 while a shuttle works the rig), salvage progress, island corpse count,
    /// and crates delivered to each GPU plot ordinal (`drops`, unbounded, drained by couriers).
    var pull: [Float] = [], salvaged: [Float] = [], dead: [Float] = [], drops: [Float] = []
    var cargoTrips: UInt32 = 0, salvageTrips: UInt32 = 0, tetherTrips: UInt32 = 0
    /// §7.4 demands, each ≥ 0 and continuous in state.
    func demand(_ k: Int, job: UInt8) -> Float { switch job {
        case 1: return dest[k] == 0 ? 0 : Curve.psi(stock[k] / 2) * gamma[k]
        case 2: return Curve.psi(max(0, dead[k] + 0.5 * wreck[k] - salvaged[k]) / 2) * Curve.ss(0.3, 0.6, wreck[k] + dead[k])
        default: return hT[k] * Curve.ss(1, 6, targetZ(k) - z[k]) } }
    /// Lifetime counters for QA probes (monotone, part of the A11 digest).
    var splashes: UInt32 = 0, blasts: UInt32 = 0, dustChips: UInt32 = 0
    func slot(_ ordinal: UInt16) -> Int? { ord.firstIndex(of: ordinal) }
    mutating func admit(_ ordinal: UInt16, _ pose: SitePose, footprint: CGRect) {
        let s = pose.site
        ord.append(ordinal); z.append(Float(pose.deckZ)); vz.append(0); h.append(Float(pose.h)); hT.append(Float(pose.h))
        zf.append(Float(LandingSite.lift)); rest.append(Float(s.restingDeckZ)); depth.append(Float(s.floatingDepth)); wreckT.append(Float(pose.wreck))
        area.append(Float(footprint.width * footprint.height)); axis.append(s.tiltAxis); theta.append(Float(pose.theta)); u.append(Float(pose.theta))
        gamma.append(0); dest.append(0); stock.append(0); wreck.append(Float(pose.wreck)); rig.append(0)
        splash.append(0); blast.append(0); dust.append(0); tilt.append(pose.tilt)
        previous.append(.init(pose.tilt.x, pose.tilt.y, Float(pose.deckZ)))
        pull.append(0); salvaged.append(0); dead.append(0) }
    /// Buoyancy spring (ω 0.45, ζ 0.6), water drag, bedrock contact; thermal inertia; wreck lag; P5 carries (W41 §7.1–§7.3).
    mutating func step(_ k: Int, dt: Float) -> (splash: Int, blast: Float, dust: Int) {
        let target = hT[k], h0 = h[k]
        previous[k] = .init(tilt[k].x, tilt[k].y, z[k])
        h[k] += (target - h0) * Curve.lag(dt, (target < h0 ? 6 : 45 / (1 + 5 * rig[k])))
        let water = Float(CanyonTerrain.waterZ), zT = rest[k] + (zf[k] - rest[k]) * h[k], z0 = z[k], v = vz[k]
        let sub = Curve.ss(0, 2, water - (z0 - depth[k]))
        // A tethered hull is hauled out of the water: the rig carries it, so it stops fighting water drag on the way up.
        var a = 0.2025 * (zT - z0) - 0.54 * v - 3 * sub * v * (v > 0 ? 1 - rig[k] : 1)
        if z0 < rest[k] { a += 40 * (rest[k] - z0) - 6 * min(0, v) }
        vz[k] = v + a * dt; z[k] = z0 + vz[k] * dt
        if z[k] < rest[k] - 0.05 { z[k] = rest[k] - 0.05; vz[k] = max(0, vz[k]) }
        if target == 0 && h[k] < 1e-5 { h[k] = 0 }
        let prev = tilt[k]; tilt[k] = axis[k] * (0.06 * tanh(vz[k] / 1.5) + 0.03 * wreck[k])
        let heat = u[k] * h[k], th = theta[k]; theta[k] += (heat - th) * dt / (heat > th ? 60 : 180)
        stock[k] += dt * 0.04 * min(theta[k], gamma[k])
        let entry = max(0, -vz[k]) * Curve.ss(-0.5, 0.5, water - (z[k] - depth[k]))
        splash[k] += dt * area[k] / 40 * entry
        blast[k] += 0.02 * area[k] * vz[k] * vz[k] * dt * Curve.ss(-0.5, 0.5, water - (z[k] - depth[k])) * (vz[k] < 0 ? 1 : 0)
        dust[k] += dt * (2 * abs(vz[k]) + 40 * simd_length(tilt[k] - prev) / max(dt, 1e-3)) * Curve.ss(0.02, 0.3, abs(vz[k]) + wreck[k] * 0.1)
        let w = wreck[k], wT = wreckT[k]; wreck[k] += (wT - w) * Curve.lag(dt, (wT > w ? 4 : 60))
        rig[k] += (pull[k] - rig[k]) * Curve.lag(dt, (pull[k] > rig[k] ? 4 : 2)); pull[k] = 0
        salvaged[k] *= 1 - Curve.ss(0.15, 0.02, wreck[k]) * Curve.lag(dt, 30)
        func drain(_ carry: inout Float) -> UInt32 {
            let available = carry.isFinite ? max(0, carry) : 0
            guard let count = UInt32(exactly: available.rounded(.towardZero)) else { carry = 0; return 0 }
            carry = available - Float(count)
            return count }
        let n = drain(&splash[k]), d = drain(&dust[k])
        var e: Float = 0; if blast[k] >= 1 { e = blast[k]; blast[k] = 0 }
        splashes &+= n; dustChips &+= d; if e > 0 { blasts &+= 1 }
        return (Int(n), e, Int(d)) } }
struct WorldState: Sendable { var clock = WorldClock(), field: WorldField, plots: [String: SiteState] = [:], log = WorldEventLog(), sky = WorldSky()
    fileprivate let seed: UInt64
    private var snowSeeded = false, snowChanged = false
    private var snowTotals = SIMD4<Double>.zero
    private var snowRoofSums: [Float] = []
    private var snowRoofCounts: [Int] = []
    private var hotBreaches: [Int: BuildingID] = [:]
    private(set) var fires: [FireCluster] = [], anchors: [Int: CityWorldAnchor] = [:], craters: [String: CGPoint] = [:], structureRevision = 0
    private(set) var fireMass = 0.0
    private(set) var containments: [String: SiteState.Zone] = [:], wrecks: [Int: Crash] = [:]
    private var sources: [Int: String] = [:], beam: Int?, spills: [String: [Int]] = [:]
    private(set) var changing = Set<String>()
    fileprivate var revisedSites = Set<String>(), remodels = Set<String>()
    fileprivate mutating func work(_ id: String) {
        let course = plots[id]!.course
        plots[id]!.work(clock.step)
        let complete = !plots[id]!.renovating
        if complete { remodels.remove(id) }
        if complete || plots[id]!.course != course { revise(id) } }
    private mutating func revise(_ id: String) { structureRevision &+= 1; revisedSites.insert(id) }
    struct CarcosaOmen: Sendable { let court: CityCarcosaCourt, reason: String, intensity: Double }
    fileprivate var carcosa: CarcosaOmen? { didSet { if carcosa?.court != oldValue?.court {
        if let oldValue { revise(oldValue.court.plotID) }; if let carcosa { revise(carcosa.court.plotID) } } } }
    var court: CityCarcosaCourt? { carcosa?.court }
    fileprivate var cthulhuRise = 0.0, prevCthulhuRise = 0.0, carcosaRise = 0.0, prevCarcosaRise = 0.0
    fileprivate var cthulhuStage: CityFantasyFrame.Cthulhu.Stage?, cthulhuReason = ""
    private var omenTarget = CitySkyOmens(), carcosaWanted: CarcosaOmen?
    fileprivate var dread = 0.0, prevDread = 0.0
    fileprivate var tentacleReach: CGFloat = 0.94, tentacleFlinch = 0.0, tentacles: [CityTentacle] = [], limbs: [(cycle: Int, berth: CityWaterway.Berth)] = []
    fileprivate var clash = 0.0, structureDrag: Float = 0
    private var brine: [Int: Double] = [:]
    static let fallSteps = Int(ceil(WorldTempo.meteorFall / WorldClock.dt))
    private(set) var pendingImpacts: [String: Int] = [:], impacts: [String: Impact] = [:]
    mutating func schedule(_ id: String, _ payload: Impact) { pendingImpacts[id] = clock.step + Self.fallSteps; impacts[id] = payload }
    private(set) var crews: [Crew], stimuli: [Stimulus] = [], spillCount = 0, campers: [Int] = []
    fileprivate var camps: [CGPoint] = [], activities: [String: CityWorldDirector.ActivityScene] = [:]
    var motion: Locomotion, combatTiming: CityFrameProfiler.CombatTiming?
    var medicine = CityMedicine()
    var fleet: CityFleet?
    private var drivers = [Int: String](), workLots = [Int](), freight = [CityFleet.Freight](), ioRate = 0.0
    private var workplaces = [String: Int]()
    mutating func prepareFleet(_ scape: CityScape, sites: [String: SiteState.Observation]) {
        if fleet == nil {
            let network = CityFleet.Network(scape: scape)
            for plot in scape.plots { workplaces[plot.id] = network.lot(nearest: plot.footprint.cityCenter) }
            fleet = .init(network: network)
        }
        workLots.removeAll(keepingCapacity: true); freight.removeAll(keepingCapacity: true); ioRate = 0
        for p in scape.plots {
            guard let site = sites[p.id] else { continue }
            if site.occupancy == .allocated, let i = workplaces[p.id] { workLots.append(i) }
            if let band = site.deep.freight, band > 0 {
                freight.append(.init(plotID: p.id, depth: site.depth(.freight), band: band, pulse: site.deep.pulse))
            }
            ioRate += site.deep.ioRate ?? 0
        }
    }
    mutating func advanceFleet(_ ledger: CrewLedger, agents: CityAgentSystem?, closures: WorldSpace.Closures) {
        guard fleet != nil else { return }
        let labor = ledger.labor, hospitals = medicine.hospitals
        // Only a new departure draws from the pool. Reserve district seats and
        // vacant clinic posts once, on that first draw, in the same ledger order.
        lazy var next = {
            let local = ledger.districts.values.reduce(0) { $0 + $1.leisure(1) }
            let hiring = hospitals.reduce(0) { $0 + $1.vacancies }
            return ledger.leisureIDs.dropFirst(local + hiring).reversed().makeIterator()
        }()
        var emergency = Set<Int>()
        let links = fleet!.network.links, points = fleet!.network.points
        for h in hospitals {
            for a in h.ambulances where a.responding > 0 && (a.phase == .outbound || a.phase == .returning) {
                for i in links.indices where points[links[i].from].cityDistance(a.p) < 4 { emergency.insert(i) }
            }
        }
        // The previous frame published lane end poses after the last
        // physics step. Admit freight against those poses, not stale hulls.
        motion.indexBodies(crews)
        let occupancy = motion.occupancy, people = motion.people
        fleet!.step(dt: WorldClock.dt, population: labor.cap, ioBytesPerSecond: ioRate, workplaces: workLots, freight: freight,
                    closures: closures, emergencyEdges: emergency, occupied: { CityFleet.overlaps($0, in: occupancy) || CityFleet.reaches($0, people) }) { v in
            if let id = drivers[v.id] { return labor.people[id] != nil }
            // Planning does not claim a person. Only a departure can debit the unplaced pool.
            if v.target == nil { return true }
            while let id = next.next() {
                guard !ledger.drivers.contains(id), let person = labor.people[id], !person.working, !person.body.riding,
                      person.releasedFrom == nil, !ledger.errandIDs.contains(id), agents?.unplaced(id) != false else { continue }
                ledger.drivers.insert(id); drivers[v.id] = id; return true
            }
            return false
        }
        for event in fleet!.events {
            switch event {
            case .added: continue
            case let .removed(id):
                if let key = drivers.removeValue(forKey: id) { ledger.drivers.remove(key) }
            case let .entered(id), let .departed(id, _):
                guard let key = drivers[id], let v = fleet!.vehicles[id], let pose = fleet!.pose(v) else { continue }
                labor.people[key]?.body.board(host: v.host, seat: 0, at: CityMedicine.anchor(pose.point))
            case let .arrived(id, _), let .exited(id):
                guard let key = drivers[id], let person = labor.people[key] else { continue }
                let point: CGPoint
                if case .arrived(_, let spot) = event { point = fleet!.network.position(for: spot).0 }
                else { point = CGPoint(city: person.body.p) }
                person.body.alight(at: CityMedicine.anchor(point))
                if case .exited = event { drivers[id] = nil; ledger.drivers.remove(key) }
            }
        }
        for (id, key) in drivers {
            guard let person = labor.people[key], person.body.riding, let v = fleet!.vehicles[id], let pose = fleet!.pose(v) else { continue }
            person.body.prev = person.body.p
            person.body.p = CityMedicine.anchor(pose.point)
        }
    }
    private(set) var isles = IslandMotion()
    struct Parcel: Equatable, Sendable {
        enum Kind: UInt8, Sendable { case water, decon, ember, debris, blood }
        var o, v: SIMD3<Float>
        let t0, land, cell: Int32, mass: UInt8, kind: Kind, src: Int16
        var flight: Float? = nil, zone: UInt16 = 0, aim: SIMD3<Float>?, hot = false
        var ink: UInt32 = 0x7A1420
        func position(_ step: Double) -> SIMD3<Float> {
            let t = Float(WorldClock.dt) * Float(max(0, min(step, Double(land)) - Double(t0)))
            return cityBallistic(o, v, min(t, flight ?? t)) } }
    private(set) var parcelsAnalytic: UInt32 = 0, parcels: [Parcel] = [], landed: [Parcel] = [], wind = SIMD2<Float>.zero
    var fixtures = Fixtures()
    private(set) var blasts: [Blast] = []
    private var blastID: UInt32 = 0, lastFootfall: CGPoint?, traumaSites = Set<BuildingID>()
    private var burnSparks: [Int] = [], burnEmbers: [Int] = [], burnHeat: [(Int, UInt8)] = []
    private var burningBits: [UInt64] = []
    private var pendingWash: [UInt16] = [], washCells: [Int] = []
    private var sporeFlux: [SIMD2<UInt8>] = [], sporeSources: [SIMD2<Float>] = []
    private var guardianBlocked = 0.0
    private var closedToGuardian: (origin: CGPoint, clearance: Int, plots: Set<String>)?
    private var deniedWalk: (origin: CGPoint, target: CGPoint, clearance: Int)?
    private(set) var kaijuHome: CityWorldDirector.RouteMetrics
    fileprivate var kaijuStrike: KaijuPose?, kaijuBeamTick = 0
    private struct KaijuPatrol: Sendable {
        static let breath = 5.2
        var blocked = 0.0, startledAt = -Double.infinity, flashHigh = false
        var yaw, previousYaw: Double?
        var challenger: String?, challengedAt = 0.0
        var obstructed: CityWorldDirector.KaijuLure?
        mutating func stalled(from p: CGPoint, to q: CGPoint) -> Bool {
            blocked = p.cityDistance(q) < 0.001 ? blocked + WorldClock.dt : 0
            guard blocked >= Self.breath else { return false }
            blocked = 0
            return true
        }
        mutating func startle(_ high: Bool, at now: Double) -> Bool {
            defer { flashHigh = high }
            guard high, !flashHigh, now - startledAt >= 30 else { return false }
            startledAt = now
            return true
        }
    }
    private var patrol = KaijuPatrol()
    private var kaijuLure: CityWorldDirector.KaijuLure?, kaijuWalked: CGFloat = 0, prevKaijuWalked: CGFloat = 0, kaijuFootfall: CGPoint?
    struct UFOLease: Sendable { let plotID: String, court: CGPoint, hover: CGFloat, tint: CityWorldDirector.UFOBeamTint, reason: String, boost: Bool }
    fileprivate var ufoLease: UFOLease?
    private var ufoWanted: UFOLease?
    private var succession: [SIMD3<UInt8>] = [], showcasing = false
    private(set) var abyssSince, wardSince: Double?, damagePlots = Set<String>()
    private var wardHome: CGPoint, wardRadius: CGFloat = 0
    private var thermal: (center: CGPoint, breach: CGPoint, plot: String)?, sustained: Int?
    private var abyss: CGPoint?, drillActive = false
    private mutating func shock(_ p: CGPoint, _ radius: Float, _ force: Float, _ damage: Int8, z: CGFloat = 0, ward: Bool = false) {
        motion.impulses.append(.init(o: .init(Float(p.x), Float(p.y), Float(z)), dir: nil, radius: radius, force: force, damage: damage, ward: ward)) }
    enum ParcelTarget { case point, surface, scatter }
    mutating func launchParcel(from o: SIMD3<Float>, to point: SIMD3<Float>, kind: Parcel.Kind, mass: UInt8, src: Int16,
                               zone: UInt16 = 0, slope: Float = 1, hot: Bool = false, target: ParcelTarget = .point) {
        let analytic = parcels.count >= 256
        let run = simd_length(SIMD2(point.x - o.x, point.y - o.y))
        var aim = point, rise = run * slope
        if target != .point { aim.z = motion.support(point, field).z }
        let samples = max(1, Int(ceil(run * 2)))
        if target == .surface {
            // z(u) = o.z + rise·u(1−u) + (aim.z−o.z)·u². Raising the arc
            // preserves the target, unlike replacing the aim with an early hit.
            func clear(_ u: Float, _ top: Float) {
                guard u > 0, u < 1 else { return }
                rise = max(rise, (top + 0.001 - o.z - (aim.z - o.z) * u * u) / (u * (1 - u))) }
            motion.crossings(o, point, field) { _, box, lo, hi in let top = Float(box.maxZ)
                if hi == 1 { aim.z = max(aim.z, top) }
                clear(lo, top); clear(hi, top) }
            // Terrain isn't in the solid BVH. Clear the same tilted deck, crater
            // lips and bridge samples that the first-contact sweep below sees.
            for i in 1..<samples {
                let u = Float(i) / Float(samples), q = o + (aim - o) * u
                let floor = motion.support(q, field)
                if floor.box < 0 { clear(u, floor.z) } }
            if zone != 0, field.islandOrd[Int(zone)],
               let (enter, _) = citySegmentInterval(CGPoint(city: o), CGPoint(city: aim), field.plotRects[Int(zone)]), enter > 0 {
                let edge = CGPoint(city: o + (aim - o) * Float(enter))
                clear(Float(enter), Float(field.deck(Int(zone)).height(edge))) } }
        let d = aim - o; rise = max(rise, 2 * d.z + 0.02)
        let t = sqrt((rise - d.z) / 14), v = SIMD3(d.x / t, d.y / t, rise / t), apex = v.z / 28
        func arc(_ s: Float) -> SIMD3<Float> { cityBallistic(o, v, s) }
        let limit = target == .point ? apex + sqrt(v.z * v.z + 56 * max(0, o.z - Float(CanyonTerrain.waterZ))) / 28 : t
        var hit = limit * (motion.contact(o, arc(limit), height: { arc(limit * $0).z }, apex: apex / limit, field: field)?.0 ?? 1)
        func grounded(_ s: Float) -> Bool { let p = arc(s), floor = motion.support(p, field)
            return floor.box < 0 && p.z <= floor.z }
        var lo: Float = 0, sample = 1
        while lo < hit { var hi = min(hit, t * (Float(sample) / Float(samples))); sample += 1
            if !grounded(hi) { lo = hi; continue }
            for _ in 0..<12 { let mid = (lo + hi) * 0.5; if grounded(mid) { hi = mid } else { lo = mid } }
            hit = hi; break }
        let p = arc(hit), inside = p + SIMD3(d.x, d.y, 0) * (hit < t ? 0.001 / max(1, run) : 0)
        guard let cell = field.index(CGPoint(city: inside)) else { return }
        let step = Int32(clock.step), land = step + max(1, Int32(ceil(hit / Float(WorldClock.dt))))
        let parcel = Parcel(o: o, v: v, t0: step, land: land, cell: Int32(cell), mass: mass, kind: kind, src: src, flight: hit, zone: zone,
                     aim: target == .scatter && hit < t - 0.0001 ? p : aim, hot: hot)
        if analytic { resolveAnalytic(parcel) } else { insert(parcel) } }
    private mutating func resolveAnalytic(_ p: Parcel) {
        parcelsAnalytic &+= 1
        let i = Int(p.cell), mass = Int(p.mass)
        switch p.kind {
        case .debris: depositEjecta(i, mass: p.mass, zone: p.zone)
        case .blood: field.depositBlood(i, Float(mass) / 64, ink: p.ink)
        case .ember: if canKindle(i) { ignite(i, strength: 38) }
        case .water:
            field.heat[i] = UInt8(clamping: Int(field.heat[i]) - mass / 2)
            field.water[i] = UInt8(clamping: Int(field.water[i]) + mass); field.activate(i)
        case .decon:
            field.infection[i] = UInt8(clamping: Int(field.infection[i]) - mass)
            field.blight[i] = UInt8(clamping: Int(field.blight[i]) - mass)
        } }
    private mutating func depositEjecta(_ i: Int, mass: UInt8, zone: UInt16) {
        guard field.flags[i] & WorldField.riverWater == 0 else { return }
        field.depositRubble(i, UInt8(clamping: Int(field.rubble[i]) + Int(mass)))
        if zone > 0 { spills[field.plotIDs[Int(zone) - 1], default: []].append(i) } }
    private mutating func insert(_ p: Parcel) { var lo = 0, hi = parcels.count
        if p.kind != .ember && p.kind != .debris, let last = parcels.last, last.land <= p.land { parcels.append(p); return }
        while lo < hi { let m = (lo + hi) >> 1; if parcels[m].land > p.land { hi = m } else { lo = m + 1 } }
        // Share a flight slot under pressure, never discard ejecta or move a landing
        // earlier. Distinct trajectories can borrow unused capacity from the pool.
        if p.kind == .ember || p.kind == .debris {
            let budget = p.kind == .ember ? 24 : 32
            if parcels.count >= budget {
                var k = lo
                while k > 0 && parcels[k - 1].land == p.land {
                    k -= 1
                    let a = parcels[k]
                    guard a.kind == p.kind, a.t0 == p.t0, a.cell == p.cell, a.zone == p.zone, a.hot == p.hot,
                          a.o == p.o, a.v == p.v, a.flight == p.flight, a.aim == p.aim, a.mass <= 255 - p.mass else { continue }
                    guard parcels.count(where: { $0.kind == p.kind }) >= budget else { break }
                    parcels[k] = Parcel(o: a.o, v: a.v, t0: a.t0, land: a.land, cell: a.cell, mass: a.mass + p.mass,
                                        kind: a.kind, src: a.src, flight: a.flight, zone: a.zone, aim: a.aim, hot: a.hot, ink: a.ink)
                    return
                }
            }
        }
        parcels.insert(p, at: lo) }
    private mutating func arriveParcels() { let step = Int32(clock.step), start = combatTiming == nil ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        combatTiming?.loaded = parcels.count; landed.removeAll { step - $0.land >= 2 }
        let tail = landed.count, countInFlight = parcels.count; var n = 0
        while n < countInFlight && parcels[n].land <= step { n += 1 }
        defer { combatTiming?.arrived(start, scanned: min(n + 1, countInFlight)) }
        guard n > 0 else { return }
        landed.append(contentsOf: parcels.prefix(n)); parcels.removeFirst(n)
        let infectionChanged = field.infectionChanged, w = field.w, cells = field.w * field.h
        // Borrow only the dimensions: a WorldField value held by the visitor would
        // keep the grid arrays shared while the splash writes back into them.
        func impactArea(_ i: Int, _ visit: (Int) -> Void) { visit(i); WorldField.visitNeighbors(i, width: w, count: cells, visit) }
        for k in tail..<landed.count { let p = landed[k], i = Int(p.cell), mass = Int(p.mass)
            if p.kind == .blood { field.depositBlood(i, Float(mass) / 64, ink: p.ink); continue }
            if p.kind == .water {
                if field.heat[i] > 0 { field.heat[i] = UInt8(clamping: Int(field.heat[i]) - mass / 2) }
                impactArea(i) { j in
                    field.water[j] = UInt8(clamping: Int(field.water[j]) + (j == i ? mass : mass / 2)); field.activate(j) }
                let xy = SIMD2(p.v.x, p.v.y), speed = simd_length(xy)
                guard speed > 0, !motion.bodies.isEmpty else { continue }
                let hit = p.position(Double(p.land)), splash = hit - SIMD3(xy.x, xy.y, 0) * (0.002 / max(1, speed)) + SIMD3(0, 0, 0.002)
                for b in motion.bodies where b.hp > 0 && abs(hit.x - b.p.x) <= 0.8 { var d = hit - b.p; d.z -= min(0.8, max(0, d.z))
                    guard simd_length_squared(d) <= 0.64 else { continue }
                    let q = hit - d, dz = q.z - splash.z
                    if motion.contact(splash, q, height: { splash.z + dz * $0 }, apex: dz > 0 ? 1 : 0, field: field) == nil {
                        motion.impulses.append(.init(o: b.p, dir: xy / speed, radius: 0.8, force: 2.4, damage: 0, body: b.id)) } }
            } else if p.kind == .ember || p.kind == .debris {
                if p.kind == .ember && field.fire[i] == 0 && canKindle(i) { ignite(i, strength: 38); continue }
                if p.kind == .debris { depositEjecta(i, mass: p.mass, zone: p.zone); let q = p.position(Double(p.land))
                    shock(CGPoint(city: q), 1, 4, wardRadius > 0 && crews.contains { $0.role == .golem && $0.position(1).cityDistance(CGPoint(city: q)) <= wardRadius } ? 0 : 1, z: CGFloat(q.z)) }
                if p.hot || p.kind == .ember { field.scorch[i] = max(field.scorch[i], p.hot ? 160 : 48); field.activate(i) }
            } else if p.zone != 0 { let area = field.perimeterRects[Int(p.zone)]
                if area.contains(field.center(i)) { impactArea(i) { j in
                    guard field.infection[j] > 0 || field.blight[j] > 0,
                          field.plot[j] == 0 || field.plot[j] == p.zone, j == i || area.contains(field.center(j)) else { return }
                    if field.infection[j] > 0 { field.infection[j] = UInt8(clamping: Int(field.infection[j]) - mass) }
                    if field.blight[j] > 0 { field.blight[j] = UInt8(clamping: Int(field.blight[j]) - mass) } } } } }
        field.infectionChanged = infectionChanged
        if landed.count > 256 { landed.removeFirst(landed.count - 256) } }
    private mutating func wash() {
        for k in motion.bodies.indices { let b = motion.bodies[k]
            guard b.hp > 0, b.surface == .ground, !b.winching, b.load != 2, b.slot >= 0, b.kind == .hazmat || b.kind == .fireman else { continue }
            // Orders precede locomotion: the deck may have moved since the last foot placement.
            var o = b.p
            let floor = motion.support(b.p, field), src = Int16(truncatingIfNeeded: b.id)
            if floor.surface == .ground { o.z = floor.z }
            o.z += 0.8
            if b.kind == .hazmat, b.tactic != .build, b.tactic != .bag, let zone = containments[crews[b.slot].plot] {
                // Reserve existing ballistic footprints. A moving deck can be
                // several ticks away; a second jet at a covered cell wastes
                // suppressant while its neighbours keep seeding the perimeter.
                // At most 256 airborne parcels of 255 units. Reset only touched cells between jets.
                if pendingWash.isEmpty { pendingWash = .init(repeating: 0, count: field.fire.count) }
                func reserve(_ i: Int, _ mass: UInt8) {
                    if pendingWash[i] == 0 { washCells.append(i) }
                    pendingWash[i] += UInt16(mass) }
                for p in parcels where p.kind == .decon && p.zone == b.plot {
                    let i = Int(p.cell); reserve(i, p.mass)
                    field.neighbors(i) { reserve($0, p.mass) } }
                func load(_ i: Int) -> Int { min(120, max(0, Int(field.infection[i]) - Int(pendingWash[i]))) }
                var best: SIMD3<Float>?, score: Float = 0
                for j in zone.cells where field.infection[j] > 0 {
                    var benefit = load(j)
                    guard benefit > 0 else { continue }
                    field.neighbors(j) { if field.plot[$0] == b.plot || field.plot[$0] == 0 { benefit += load($0) } }
                    let p = field.center(j), q = SIMD3(Float(p.x), Float(p.y), Float(field.plotZ[Int(field.plot[j])]))
                    let rank = Float(benefit) / (1 + simd_length(q - b.p) / (4 * Float(field.cell)))
                    if rank > score { (best, score) = (q, rank) } }
                for i in washCells { pendingWash[i] = 0 }; washCells.removeAll(keepingCapacity: true)
                guard let aim = best else { continue }
                motion.bodies[k].aim = aim
                if simd_length_squared(aim - b.p) > 25, b.tactic == .hold || b.tactic == .advance {
                    motion.bodies[k].desired = motion.steer(b, to: aim, speed: 1.2, field, field.islandOrd[Int(b.plot)] ? field.plotRects[Int(b.plot)] : nil) }
                launchParcel(from: o, to: aim, kind: .decon, mass: 120, src: src, zone: b.plot, target: .surface)
            } else if b.kind == .fireman, var aim = b.aim, let i = field.index(CGPoint(city: aim)), field.fire[i] > 0 {
                if let a = anchors[i] { aim = .init(Float(a.x), Float(a.y), Float(a.z)); motion.bodies[k].aim = aim }
                let d = aim - o, side = SIMD3(-d.y, d.x, 0) * (0.07 / max(0.01, simd_length(SIMD2(d.x, d.y))))
                for offset in [-side, side] { launchParcel(from: o + offset, to: aim + offset, kind: .water, mass: 96, src: src, zone: field.plot[i], target: .surface) } } } }
    private var stalled = Set<String>(), utilityCalls: [String] = [], incidents = Set<String>(), notices = Set<String>()
    // Rebuilt in commitFleet; valid only for the pruning pass before crews move.
    private var dispatchHauls = Set<UInt16>()
    init(field: WorldField, seed: UInt64 = 0, wardCenter: CGPoint? = nil, kaijuHome corridor: CityWorldDirector.RouteMetrics? = nil,
         census: LaborLedger? = nil) {
        (self.field, self.seed, motion) = (field, seed, Locomotion(plotRects: field.perimeterRects))
        let depot = field.depot, center = depot.cityCenter
        let end = depot.width >= depot.height ? CGPoint(x: depot.maxX, y: center.y) : CGPoint(x: center.x, y: depot.maxY)
        let home = CityPathGraph.Edge(center, end, reversing: false), grove = field.routes?.homeLane(near: wardCenter ?? center) ?? home
        // The Golem rests inside its meadow ward, never at the curb-snapped lane start.
        // A bare field has no ward. Do not park a full titan on the depot, or
        // inside the playfield of a standalone locomotion simulation.
        wardHome = wardCenter ?? field.routes?.ward ?? CGPoint(x: field.origin.x - CityScale.titanReach - 4, y: field.origin.y - CityScale.titanReach - 4)
        crews = Crew.groundFleet.enumerated().map { i, role in Crew(slot: i, role: role, lane: field.routes?.berths[i] ?? home) }
        crews.append(.init(slot: crews.count, role: .golem, lane: CityPathGraph.Edge(wardHome, grove.end, reversing: false)))
        for (i, role) in Crew.airFleet.enumerated() {
            let pad = field.routes?.pads[i] ?? center.cityShift(home.heading, home.length * (role == .fire ? 0.65 : -0.65))
            crews.append(Crew(slot: crews.count, role: role, reserve: 2, lane: CityPathGraph.Edge(pad, pad.cityShift(.init(dx: 1, dy: 0), 1), reversing: false), air: .init(home: pad))) }
        // The unreserved geometric river midpoint can sit on a through road. Every
        // consumer of this field uses the same clearance-tested bank, including replay.
        let offshore = CGPoint(x: field.origin.x - CityScale.kaijuReach - 4, y: field.origin.y + CGFloat(field.h) * field.cell / 2)
        kaijuHome = (corridor ?? field.kaijuCorridor).flatMap { $0.sampleTangent(distance: 0).0 == .zero ? nil : $0 } ?? .init([offshore.cityPair])
        let perch = kaijuHome.sampleTangent(distance: kaijuHome.length / 2).0, edge = CGPoint(x: field.origin.x - 48, y: field.origin.y - 48)
        // W41 §5.4: three Works Sky-Shuttles at depot-side Skyport pads (a physical fleet, not a cap). The UFO stays last.
        let across = CGVector(dx: -home.heading.dy, dy: home.heading.dx)
        for s in 0..<3 {
            let pad = field.routes?.shuttlePads[s] ?? center.cityShift(across, 5 + 4 * CGFloat(s)).cityShift(home.heading, -4)
            crews.append(Crew(slot: crews.count, role: .shuttle, reserve: 0, lane: CityPathGraph.Edge(pad, pad, reversing: false), air: .init(home: pad))) }
        crews.append(.init(slot: crews.count, role: .kaiju, reserve: 0, lane: .init(perch, perch, reversing: false)))
        crews.append(.init(slot: crews.count, role: .ufo, reserve: 0, lane: .init(edge, edge, reversing: false), air: .init(home: edge)))
        motion.staff(crews, capacity: census?.seats ?? Crew.stationCapacity); motion.seedHomes(census?.households, field: field)
        let portal = field.pathGraph?.medicalPortal ?? center
        medicine = CityMedicine(sites: field.hospitalSites.map { .hospital($0, portal: portal) }, seed: seed)
        blasts.reserveCapacity(16); parcels.reserveCapacity(256); landed.reserveCapacity(256)
        burningBits = .init(repeating: 0, count: field.activeBits.count) }
    func snapshot(showcase: Bool = false) -> WorldSnapshot { .init(self, showcase: showcase) }
    func phase(_ id: String) -> ContainmentPhase? { containments[id]?.phase(field.ordinal[id]!, field, motion) }
    mutating func advance(to date: Date, paused: Bool = false, coalescingWake: Bool = false, inputs: (inout Self, Date) -> WorldInputs = { _, _ in .init() }, sync: (inout Self) -> Void = { _ in }) {
        var timer = clock
        timer.advance(to: date, paused: paused, coalescingWake: coalescingWake) { next, stamp in
            clock = next; damagePlots.removeAll(keepingCapacity: true)
            let proposed = inputs(&self, stamp)
            stepField(inputs: proposed, sync: sync) }
        clock = timer }
    @inline(__always) private func canKindle(_ i: Int) -> Bool { field.fuel[i] > 25 && max(field.water[i], field.waterLevel[i]) < 51 }
    mutating func ignite(_ i: Int, strength: UInt8 = 255) {
        guard max(field.water[i], field.waterLevel[i]) < 77, field.fuel[i] > 0 else { return }
        field.setFire(i, max(field.fire[i], strength)); field.heat[i] = 255; field.activate(i) }
    @inline(__always) private func integrity(_ id: BuildingID) -> Float { plots[id.plotID]?.building(at: id.slot)?.integrity ?? 1 }
    mutating func damage(_ id: BuildingID, by amount: Float) {
        guard let prior = plots[id.plotID]?.buildings[id.slot].integrity, amount > 0 else { return }
        let value = max(0, prior - amount)
        plots[id.plotID]?.buildings[id.slot].integrity = value
        damagePlots.insert(id.plotID)
        guard prior > 0, value <= 0 else { return }
        log.append(.collapsed(id)); revise(id.plotID); guard plots[id.plotID]?.life != .impacted else { return }
        // One spill onto the nearest frontage, not a ring sealing every approach to the block.
        var spill: Int?, onRoad = false
        for (i, building) in field.buildings where building == id {
            field.depositRubble(i, 255)
            if field.flags[i] & WorldField.road != 0 { onRoad = true }
            if !onRoad { field.neighbors(i) { j in
                if field.flags[j] & WorldField.road != 0, j < spill ?? Int.max { spill = j } } } }
        if !onRoad, let spill { field.depositRubble(spill, 255); spills[id.plotID, default: []].append(spill) } }
    mutating func strike(_ id: BuildingID, at p: CGPoint, z: CGFloat, origin: CGPoint) {
        guard let i = field.index(p), var holes = plots[id.plotID]?.buildings[id.slot].breaches else { return }
        log.append(.thermalStrike(id, p)); revise(id.plotID)
        // The beam couples to a single facade, not a spherical charge at street level.
        damage(id, by: 0.30)
        shock(p, 3, 4, 1, z: z)
        field.fuel[i] = max(field.fuel[i], 180)
        ignite(i)
        var landing: CGPoint?, best = CGFloat.infinity
        for j in field.cells(in: p.citySquare(8)) {
            let q = field.center(j), distance = q.cityDistance(p)
            guard distance < best, motion.standable(.init(Float(q.x), Float(q.y), Float(field.plotZ[Int(field.plot[j])])), field) else { continue }
            (landing, best) = (q, distance)
        }
        if let landing { lob(i, at: p, z: z, to: landing, mass: 160) }
        if holes.count == 6 { let old = holes.removeFirst()
            holes[0].radius = UInt8(clamping: Int(max(old.radius, holes[0].radius)) + 1)
            holes[0].burn = max(old.burn, holes[0].burn) }
        func texel(_ x: CGFloat) -> Int16 { Int16(clamping: CityScale.texels(x)) }
        holes.append(.init(texel: .init(texel(p.x - origin.x), texel(p.y - origin.y), texel(z)), radius: 14, burn: field.fire[i]))
        plots[id.plotID]?.buildings[id.slot].breaches = holes
        if field.fire[i] > 0 { hotBreaches[i] = id; anchors[i] = .init(x: p.x, y: p.y, z: z); sources[i] = id.plotID } }
    private mutating func lob(_ i: Int, at p: CGPoint, z: CGFloat, to q: CGPoint, mass: UInt8, target: ParcelTarget = .surface) {
        var o = SIMD3(Float(p.x), Float(p.y), Float(z)); o.z = max(o.z, motion.support(o, field).z + 0.01)
        launchParcel(from: o, to: .init(Float(q.x), Float(q.y), 0), kind: mass == 38 ? .ember : .debris, mass: mass,
                     src: Int16(truncatingIfNeeded: i), zone: field.plot[i], slope: 1.2, hot: mass != 38 && field.fire[i] > 0, target: target) }
    mutating func impact(_ p: CGPoint, plot id: String, handoff: Bool, radius: CGFloat, job: String = "") {
        guard let i = field.index(p) else { return }
        log.append(.impact(p, job: job, plot: id, handoff: handoff))
        craters[id] = p; revise(id); changing.insert(id)
        plots[id]?.enter(.impacted, clock.simTime); updateUtility(id)
        let payload = impacts[id], z = field.plotZ[Int(field.plot[i])]
        // The job supplies the energy. Plot radius spreads the fragments, not the
        // pressure: cubing a plot footprint made wide plots level the whole city.
        let grand = payload?.grand == true
        var core = [i]; field.neighbors(i) { core.append($0) }
        for j in core where field.plot[j] == field.plot[i] {
            field.depositRubble(j, j == i ? 255 : 96)
            field.scorch[j] = max(field.scorch[j], j == i ? 255 : 128)
            field.activate(j)
        }
        field.fuel[i] = max(field.fuel[i], 96); ignite(i)
        let count = grand ? 8 : 4
        for k in 0..<count {
            let angle = 2 * CGFloat.pi * (CGFloat(k) + 0.5) / CGFloat(count)
            let q = p.cityShift(.init(dx: cos(angle), dy: sin(angle)), radius * 0.8)
            lob(i, at: p, z: z + 0.5, to: q, mass: 96)
        }
        // Split the ejected masonry across the allocation, not the heat source or the outbreak.
        for sibling in payload?.siblings ?? [] {
            guard let rect = field.bounds[sibling], plots[sibling]?.locked == false else { continue }
            lob(i, at: p, z: z + 0.5, to: rect.cityCenter, mass: 160)
        }
        blast(at: .init(Float(p.x), Float(p.y), Float(z)), e: Blast.meteor(grand), heat: 0, couple: 1, mossSeed: 128)
        if !handoff { seedZone(id, strength: payload?.violent == false ? 0.55 : 1) } }
    mutating func blast(at o: SIMD3<Float>, e: Float, heat: Float, couple: Float, mossSeed: Float = 0) {
        guard e > 0 else { return }
        let b = Blast(o: o, e: e, heat: heat, couple: couple, id: blastID, mossSeed: mossSeed)
        blastID &+= 1
        var rng = SplitMix64(state: seed ^ UInt64(b.id))
        let zone = field.index(CGPoint(city: o)).map { field.plot[$0] } ?? 0
        // Crater ejecta were launched toward the actual allocation above.
        var mass = mossSeed > 0 ? 0 : Int((40 * cbrtf(e) * cbrtf(e)).rounded()), k = 0
        while mass > 0 {
            let a = Float(k) * 2.39996 + 0.6 * (rng.unitFloat() - 0.5), m = min(mass, Int((80 * (0.5 + rng.unitFloat())).rounded()))
            let d = b.bowl * (1.2 + 1.8 * pow(rng.unitFloat(), 0.7)) * sqrt(80 / Float(m))
            let aim = o + SIMD3(cos(a) * d, sin(a) * d, 0)
            launchParcel(from: o + SIMD3(0, 0, 0.5), to: aim, kind: .debris, mass: UInt8(m), src: -1, zone: zone,
                         slope: 1, hot: heat > 0, target: .scatter)
            mass -= m; k += 1 }
        for _ in 0..<Int(2 * heat * sqrt(e)) {
            let a = 2 * Float.pi * rng.unitFloat(), d = b.bowl * (1 + 3 * rng.unitFloat())
            let aim = o + SIMD3(cos(a) * d + wind.x, sin(a) * d + wind.y, 0)
            launchParcel(from: o + SIMD3(0, 0, 0.6), to: aim, kind: .ember, mass: 24, src: -1, target: .scatter) }
        if blasts.count == 16, let i = blasts.indices.min(by: {
            (blasts[$0].rMax - blasts[$0].r) * blasts[$0].e < (blasts[$1].rMax - blasts[$1].r) * blasts[$1].e
        }) {
            var prior = blasts[i]; prior.rPrev = prior.r; prior.r = prior.rMax
            if prior.r > prior.rPrev { doseShell(prior) }
            blasts[i] = b
        } else { blasts.append(b) } }
    private mutating func doseShell(_ b: Blast) {
        let p = CGPoint(city: b.o), lo = b.rPrev * b.rPrev, hi = b.r * b.r, origin = SIMD2(b.o.x, b.o.y)
        for ord in field.plotRects.indices.dropFirst() where field.plotRects[ord].cityDistance(to: p) < CGFloat(b.r) {
            let id = field.plotIDs[ord - 1]
            guard let buildings = plots[id]?.buildings else { continue }
            for building in buildings {
                let i = building.id
                let bounds = field.structureFootprints[i] ?? field.plotRects[ord]
                let d = Float(bounds.cityDistance(to: p))
                if d >= b.rPrev, d < b.r {
                    plots[id]?.buildings[i.slot].blastTrauma += Float16(b.couple * 0.55 * b.pressure(d))
                    traumaSites.insert(i)
                } } }
        for (i, entry) in fixtures.entries.enumerated() {
            let d = SIMD2(Float(entry.point.x), Float(entry.point.y)) - origin, squared = simd_length_squared(d)
            guard squared >= lo, squared < hi else { continue }
            let length = sqrt(squared), row = Structure.rows[Int(entry.kind.rawValue)]
            fixtures.dose(i, row.s * b.pressure(length), length > 0 ? d / length : fixtures.direction(i)) }
        let box = p.citySquare(CGFloat(b.r)), pitch = field.cell
        let left = max(0, Int(floor((box.minX - field.origin.x) / pitch)))
        let right = min(field.w - 1, Int(floor((box.maxX - field.origin.x) / pitch)))
        let top = max(0, Int(floor((box.minY - field.origin.y) / pitch)))
        let bottom = min(field.h - 1, Int(floor((box.maxY - field.origin.y) / pitch)))
        if left <= right, top <= bottom {
            let g = 3 * cbrtf(b.e) * cbrtf(b.e)
            for y in top...bottom {
                let dy = Float(field.origin.y + (CGFloat(y) + 0.5) * pitch) - origin.y
                let dy2 = dy * dy
                for x in left...right {
                    let dx = Float(field.origin.x + (CGFloat(x) + 0.5) * pitch) - origin.x, squared = dx * dx + dy2
                    guard squared >= lo, squared < hi else { continue }
                    let i = y * field.w + x, d = sqrt(squared), q = b.pressure(d), h = b.heat * q
                    if h > 0 {
                        field.heat[i] = max(field.heat[i], UInt8((255 * Curve.phi(5 * h)).rounded()))
                        if max(field.water[i], field.waterLevel[i]) < 77 {
                            field.setFire(i, LogByte.add(field.fire[i], 4 * h * Float(field.fuel[i]) / 255)) }
                        let s = Float(field.scorch[i]) / 255
                        field.scorch[i] = UInt8((255 * (s + (1 - s) * Curve.psi(0.35 * h))).rounded())
                        field.activate(i) }
                    let falloff: Float = b.heat > 0 || b.e >= 2 ? 1 - Curve.ss(0, b.bowl, d) : 0
                    if falloff > 0 {
                        field.setGouge(i, LogByte.add(field.gouge[i], g * falloff))
                        field.moss[i] = max(field.moss[i], UInt8((b.mossSeed * falloff).rounded()))
                        field.activate(i) } } } }
        motion.impulses.append(.init(o: b.o, dir: nil, radius: b.r, force: 0, damage: 0, inner: b.rPrev, energy: b.e)) }
    mutating func sweepBlasts() {
        var i = 0
        while i < blasts.count {
            var b = blasts[i]
            b.rPrev = b.r; b.r = min(b.rMax, b.r + 24 * Float(WorldClock.dt)); b.age += Float(WorldClock.dt)
            if b.r > b.rPrev { doseShell(b) }
            if b.r >= b.rMax, b.age > b.rMax / 24 + 1.6 { blasts.swapAt(i, blasts.count - 1); blasts.removeLast() }
            else { blasts[i] = b; i += 1 } }
        if !traumaSites.isEmpty {
            for id in traumaSites.sorted(by: { ($0.plotID, $0.slot) < ($1.plotID, $1.slot) }) {
                guard let t = plots[id.plotID]?.buildings[id.slot].blastTrauma, t > 0 else { traumaSites.remove(id); continue }
                let drain = Float(t) * 0.5
                plots[id.plotID]?.buildings[id.slot].blastTrauma = Float16(Structure.settle(drain, 0))
                let previous = plots[id.plotID]?.buildings[id.slot].integrity ?? 1
                damage(id, by: drain / 0.6)
                if Int(8 * previous) != Int(8 * (plots[id.plotID]?.buildings[id.slot].integrity ?? 1)) { revise(id.plotID) } } } }
    mutating func reconcile(_ layout: [CityPlot], _ sites: [String: SiteState.Observation], _ cues: CityTelemetryDirectives,
                            _ signals: CityMythicSignals, decks: [String: SitePose] = [:], reclaimed: Set<String> = []) {
        succession.removeAll(keepingCapacity: true)
        incidents.formUnion(signals.incidents.subtracting(notices)); notices = signals.incidents
        stalled = Set(layout.compactMap { cues[$0.id]?.isStalled == true ? $0.id : nil })
        for (index, p) in layout.enumerated() {
            let id = p.id, ordinal = UInt16(index + 1)
            let reading = sites[id] ?? SiteState.Observation(health: signals.ruinTiers[id], fortified: cues.ledger.fortified(id))
            if let deck = decks[id] {
                let t = deck.site.target(for: p, ruin: reading.health, reclaimed: reclaimed.contains(id))
                if isles.slot(ordinal) == nil { isles.admit(ordinal, deck, footprint: p.footprint); field.plotZ[index + 1] = deck.deckZ }
                let k = isles.slot(ordinal)!; (isles.hT[k], isles.wreckT[k], isles.u[k]) = (Float(t.h), Float(t.wreck), Float(t.u)) }
            let waiting = impacts[id].map { f in f.handoff && !p.facts.jobs.contains { $0.holdsAllocation && $0.id != f.job } } ?? false
            let old = plots[id], vacant = p.mode == .vacant && !reading.fortified, count = p.isCivic ? 1 : p.buildings.count
            var plot = old ?? .init(life: vacant ? .vacant : .occupied, since: clock.simTime)
            plot.sample(p, reading, cues[id], waiting: waiting)
            let prior = old ?? plot, strength = plot.containmentStrength, allocated = plot.allocated
            succession.append(.init(UInt8(clamping: Int(255 * reading.green)), reading.scorchTarget, UInt8(clamping: Int(plot.thermal * 255))))
            if prior.thermal != plot.thermal || old == nil && plot.thermal > 0 {
                for i in field.cells(in: p.footprint) where field.plot[i] == ordinal && !field.isActive(i) { field.heat[i] = succession[index].z } }
            while plot.buildings.count < count { plot.buildings.append(.init(id: .init(plotID: id, slot: plot.buildings.count))) }
            if plot.health == .collapsed && old?.health != .collapsed {
                for i in field.cells(in: CityVoxelRuins.apron(of: p)) where field.flags[i] & WorldField.road != 0 {
                    field.depositRubble(i, 160); spills[id, default: []].append(i) } }
            if plot.life == .occupied && vacant { plot.enter(.vacant, clock.simTime) }
            let recovered = prior.locked && !plot.locked
            let arrival = allocated && !waiting && !plot.locked && (!prior.allocated || prior.handoffPending)
            if strength == nil && (recovered || arrival || prior.containmentStrength == 0) { containments[id]?.recovered = true }
            if recovered && (containments[id]?.strength ?? 0) > 0 { motion.standDown(ordinal); motion.spawned[ordinal] = 0 }
            let needsRepair = craters[id] != nil || plot.life == .infested || plot.buildings.contains { $0.integrity <= 0 }
            if recovered && prior.fortified && !needsRepair {
                // Opening a healthy reservation is a gate change, not a demolition or rebuild.
                plot.enter(allocated ? .occupied : .vacant, clock.simTime)
            } else if recovered || arrival && (containments[id]?.strength ?? 0) == 0 && needsRepair {
                plot.enter(.swept, clock.simTime); changing.insert(id)
            } else if arrival && plot.life == .vacant {
                plot.enter(plot.razed ? .foundations : .occupied, clock.simTime)
                if plot.razed { changing.insert(id) } }
            else if strength == 0 && plot.life == .infested { plot.enter(craters[id] != nil ? .impacted : .occupied, clock.simTime) }
            if let duty = plot.duty, !p.isCivic && !plot.locked {
                plot.retarget(duty)
                if plot.renovating { remodels.insert(id) } else { remodels.remove(id) } }
            plots[id] = plot
            if let strength, old == nil || prior.containmentStrength != strength {
                // The source fades continuously: a live zone keeps its bodies and only its strength follows `s(downFor)`.
                if strength > 0, (containments[id]?.strength ?? 0) > 0 { containments[id]!.strength = strength } else { seedZone(id, strength: strength) } }
            updateUtility(id) }
        if !field.conduits.isEmpty {
            var heat = layout.map { Double(plots[$0.id]?.thermal ?? 0) }
            WorldField.exchangeHeat(&heat, edges: field.conduits, dt: WorldClock.dt)
            for (k, p) in layout.enumerated() {
                let next = UInt8(clamping: Int(255 * heat[k]))
                guard next != succession[k].z else { continue }
                succession[k].z = next
                for i in field.cells(in: p.footprint) where field.plot[i] == k + 1 && !field.isActive(i) { field.heat[i] = next }
            }
        }
        // CPU→GPU coupling Γ_k = max_g γ_g, destination by argmax then plot id (W41 §5.5).
        var best: (Float, UInt16) = (0, 0)
        for (index, p) in layout.enumerated() where !p.isCivic { let g = plots[p.id]?.compute ?? 0
            if g > best.0 { best = (g, UInt16(index + 1)) } }
        for k in isles.ord.indices { (isles.gamma[k], isles.dest[k]) = best }
        if isles.drops.count != field.plotRects.count { isles.drops = Array(repeating: 0, count: field.plotRects.count) } }
    mutating func formBerms() {
        if field.barrierCount > 0 { for foot in motion.planted {
            let radius = CGFloat(CityScale.footRadius)
            for i in field.cells(in: foot.citySquare(radius)) where field.sealed[i] > 0 && field.center(i).cityDistance(foot) <= radius {
                field.setWall(i, 255); field.depositRubble(i, 255) } } } }
    mutating func latch(pose: KaijuPose, plots layout: [CityPlot], showcase: CityFantasyShowcase?, crater: CGPoint?,
                        abyss: CGPoint? = nil, drill: Bool = false, applySignals: Bool = true) {
        let rig = KaijuRig(pose, still: false), near = rig.footContact(near: true), far = rig.footContact(near: false)
        motion.feet = [near, far]
        motion.planted = pose.stride == 0 ? motion.feet : [pose.step < 0.5 ? near : far]
        if let foot = kaijuFootfall { motion.planted.append(foot) }
        formBerms()
        if let foot = kaijuFootfall, foot != lastFootfall {
            lastFootfall = foot
            shock(foot, Float(CityScale.kaijuRadius), 6, 1) }
        let staged = showcase == .kaijuBeam || showcase == .eldritch, tick = kaijuStrike == nil ? clock.step : kaijuBeamTick, cycle = staged ? -1 : tick / 40
        if !staged && (beam == -1 || tick % 40 == 0) { beam = nil }
        thermal = pose.strike.flatMap { id in pose.target.map { (CGPoint(x: pose.x, y: pose.y), $0, id.plotID) } }
        sustained = staged ? pose.target.flatMap { field.index($0) } : nil
        if let id = pose.strike, let p = pose.target, beam != cycle, staged || (8..<22).contains(tick % 40),
           let plot = layout.first(where: { $0.id == id.plotID }), plot.buildings.indices.contains(id.slot) {
            beam = cycle
            strike(id, at: p, z: pose.targetZ, origin: CityVoxelBuildings.origin(plot: plot, building: plot.buildings[id.slot])) }
        guard applySignals else { return }
        self.abyss = cthulhuRise > 0.001 ? abyss : nil
        if drill && !drillActive { let decks = layout.filter { $0.isCivic && field.plotZ[Int(field.ordinal[$0.id]!)] > -2 }
            if let fire = decks.first(where: { $0.civicArchetype == .workshop }) ?? decks.first {
                let r = fire.footprint
                for offset in -1...1 {
                    let front = CGPoint(x: r.midX + 2 + CGFloat(offset) * field.cell, y: r.maxY - 2.6)
                    if let i = field.index(front), field.plot[i] == field.ordinal[fire.id] { field.fuel[i] = 255; ignite(i) } }
                if let bio = decks.first(where: { $0.id != fire.id }) { seedZone(bio.id, strength: 1) } } }
        drillActive = drill
        if showcase == .meteor, let crater, craters[""] == nil { impact(crater, plot: "", handoff: false, radius: 4) }
        defer { showcasing = showcase == .zombies }
        if showcase == .zombies, !showcasing, let plot = layout.first(where: { !$0.isCivic }), containments[plot.id] == nil {
            seedZone(plot.id, strength: 1) } }
    mutating func advanceHazards() {
        for (k, id) in field.plotIDs.enumerated() {
            guard let prior = plots[id]?.hazard else { continue }
            let bounds = field.plotRects[k + 1]
            var exposure = 0.0
            for source in stimuli {
                let distance = bounds.cityDistance(to: source.center)
                if distance < source.radius {
                    exposure = max(exposure, Curve.ss(Double(source.radius), 0, Double(distance)))
                    if exposure == 1 { break }
                }
            }
            if thermal?.plot == id { exposure = 1 }
            if exposure > 0 || prior.age > 0 { plots[id]?.hazard.step(x: exposure, dt: WorldClock.dt, wake: 120) }
        }
    }
    mutating func seedZone(_ id: String, strength: Double, strain: CityMutationStrain = .outbreak, spill: Bool = false) {
        guard let area = field.perimeters[id], let ordinal = field.ordinal[id],
              strength == 0 || plots[id]?.fortified != true else { return }
        if let old = containments[id] { guard old.strength != strength else { return }
            if strength == 0 { for i in old.cells where field.infection[i] > 0 { setSpores(i, 0) }
                log.noteContainment(id, .cleared) } }
        if spill { motion.spawned[ordinal] = 0; motion.spawnedAt[ordinal] = clock.step; spillCount += 1 } else { motion.standDown(ordinal) }
        let cells = strength == 0 ? [] : field.cells(in: area).filter {
            (field.plot[$0] == 0 || field.plot[$0] == ordinal) && area.contains(field.center($0)) }
        let old = containments[id]; changing.insert(id)
        containments[id] = .init(strain: strain, strength: strength, blueprint: old?.blueprint ?? [], towers: old?.towers ?? [], cells: cells)
        log.noteContainment(id, strength == 0 ? .lockdown : .spreading) }
    private mutating func refreshWalls() { guard !field.changedWalls.isEmpty else { return }
        motion.rebuildBarriers(field, changed: field.changedWalls); field.changedWalls.removeAll(keepingCapacity: true); combatTiming?.mark(.barriers) }
    private mutating func prepareContainments(_ ids: [String]) {
        for id in ids { guard var zone = containments[id], !zone.recovered || zone.strength > 0 else { continue }
            let ordinal = field.ordinal[id]!
            if zone.strength > 0 && motion.spawned[ordinal] == nil {
                // Creatures emerge from the crater behind its pressure front. The current
                // shell still hits all pre-existing bodies in motion.step this tick.
                if let crater = craters[id], let bounds = field.bounds[id] {
                    let rim = Float(hypot(bounds.width, bounds.height) * 0.5)
                    if blasts.contains(where: { $0.mossSeed > 0 && $0.o.x == Float(crater.x) && $0.o.y == Float(crater.y)
                        && $0.rPrev < min($0.rMax, rim) }) { continue }
                }
                motion.outbreak(ordinal, strength: zone.strength, field: field, step: clock.step)
                if motion.spawned[ordinal] != nil { plots[id]?.enter(.infested, clock.simTime) } }
            guard zone.blueprint.isEmpty, !field.islandOrd[Int(ordinal)] else { continue }
            if zone.strength == 0 { (zone.blueprint, zone.towers) = field.cordon(id, stop: field.bounds[id]!.cityCenter, heading: .zero) }
            else if let unit = crews.first(where: { $0.air == nil && $0.role == .military && $0.thermal == nil && $0.deployed && $0.plot == id }) {
                (zone.blueprint, zone.towers) = field.cordon(id, stop: unit.lane.end, heading: unit.lane.heading)
            } else { continue }
            field.claim(zone.blueprint, towers: zone.towers, ordinal: ordinal, adding: true); containments[id] = zone; updateUtility(id) } }
    private mutating func finishContainments(_ ids: [String]) {
        for id in ids { guard let zone = containments[id], let phase = phase(id) else { continue }
            log.noteContainment(id, phase)
            if zone.strength > 0, (phase == .sweeping || phase == .cleared), var plot = plots[id], plot.life == .infested {
                let restore = zone.recovered || craters[id] != nil || plot.buildings.contains { $0.integrity <= 0 }
                plot.enter(restore ? .swept : .occupied, clock.simTime); plots[id] = plot }
            if phase == .cleared { let ordinal = field.ordinal[id]!
                guard !wallWork(id) else { updateUtility(id); continue }
                motion.standDown(ordinal); field.claim(zone.blueprint, towers: zone.towers, ordinal: ordinal, adding: false)
                containments[id] = nil; updateUtility(id) } } }
    private mutating func setSpores(_ i: Int, _ value: UInt8) { let old = field.infection[i]
        if old == value { return }
        field.infection[i] = value }
    private mutating func spores(_ ids: [String]) { guard clock.step.isMultiple(of: 2) else { return }
        let infected = ids.filter { containments[$0]!.strength > 0 }
        guard !infected.isEmpty else { return }
        let dirty = field.infectionChanged, shared = infected.count > 1
        sporeSources.removeAll(keepingCapacity: true)
        for b in motion.bodies where b.kind == .zombie && b.hp > 0 && b.surface != .water && b.surface != .dead {
            sporeSources.append(.init(b.p.x, b.p.y))
            guard b.plot > 0 else { continue }
            let id = field.plotIDs[Int(b.plot) - 1]
            guard containments[id]?.strength ?? 0 > 0, let area = field.perimeters[id],
                  let i = field.index(.init(x: CGFloat(b.p.x), y: CGFloat(b.p.y))), area.contains(field.center(i)),
                  field.plot[i] == 0 || field.plot[i] == b.plot,
                  !field.islandOrd[Int(b.plot)] || field.plotRects[Int(b.plot)].contains(field.center(i)) else { continue }
            setSpores(i, UInt8(clamping: Int(field.infection[i]) + 48)) }
        // Diffuse from one readout and never overshoot a source: neighboring cells can't amplify each other.
        // Four cardinal sources can each contribute eight units. Destinations are in
        // the same zone by construction, so the application pass also clears the flux.
        if sporeFlux.isEmpty { sporeFlux = .init(repeating: .zero, count: field.fire.count) }
        var seen = Set<Int>()
        for id in infected { let zone = containments[id]!, area = field.perimeters[id]!, ordinal = field.ordinal[id]!
            for i in zone.cells where field.infection[i] >= 64 && field.sealed[i] == 0 { if shared && !seen.insert(i).inserted { continue }
                field.neighbors(i) { j in
                    if field.infection[j] < field.infection[i], field.sealed[j] == 0, field.flags[j] & WorldField.walkable != 0,
                       (field.plot[j] == 0 || field.plot[j] == ordinal), area.contains(field.center(j)),
                       !field.islandOrd[Int(ordinal)] || field.plotRects[Int(ordinal)].contains(field.center(j)) {
                        sporeFlux[j].x += 8
                        sporeFlux[j].y = max(sporeFlux[j].y, field.infection[i]) } } } }
        seen.removeAll(keepingCapacity: true)
        for id in infected {
            for i in containments[id]!.cells where field.infection[i] > 0 || sporeFlux[i].x > 0 {
                if shared && !seen.insert(i).inserted { continue }
                let old = field.infection[i], flux = sporeFlux[i]
                let dose = flux.x == 0 ? 0 : min(Int(flux.x), Int(flux.y) - Int(old))
                if flux.x > 0 { sporeFlux[i] = .zero }
                let p = field.center(i), point = SIMD2(Float(p.x), Float(p.y))
                let value = UInt8(clamping: Int(old) + dose - (old > 0 && !sporeSources.contains { simd_length_squared($0 - point) <= 4 } ? 1 : 0))
                setSpores(i, dose == 0 && value < 16 ? 0 : value) } } // A fresh 8-point dose can accumulate next tick.
        field.infectionChanged = dirty }
    private mutating func evolve(_ id: String) { guard containments[id] == nil, var plot = plots[id] else { return }
        let now = clock.simTime, age = now - plot.since
        switch plot.life {
        case .impacted where age > 0 && plot.allocated && !plot.handoffPending: plot.enter(.swept, now)
        case .impacted where age == 0, .surveyed where age < 1: return
        case .swept:
            // Survey is work on site. A hoist can also reach enclosed inland
            // courtyards where no full-width path exists for the guardian.
            guard let surveyor = crews.first(where: { c in
                guard c.plot == id, c.phase == .working, c.s == c.lane.length, now - c.since >= 2 else { return false }
                if c.role == .shuttle { return c.job == 2 && field.bounds[id]?.contains(c.position(1)) == true }
                return c.role == .golem && !field.islands.contains(id) &&
                    field.bounds[id].map { $0.cityDistance(to: c.position(1)) <= CityScale.titanReach } == true
            }), task(id, from: surveyor.position(1)) == nil else { return }
            spills[id] = nil; plot.enter(.surveyed, now); craters[id] = nil; revise(id)
        case .surveyed:
            for i in plot.buildings.indices { plot.buildings[i] = .init(id: plot.buildings[i].id) }
            plot.razed = true
            plot.enter(plot.allocated ? .foundations : .vacant, now)
            revise(id)
        case .foundations where !plot.allocated: plot.enter(.vacant, now); revise(id); changing.remove(id)
        case .foundations:
            let prior = max(1, ceil(plot.progress * 8))
            plot.progress = min(1, age / 6)
            if ceil(plot.progress * 8) != prior || plot.progress >= 1 { revise(id) }
            if plot.progress >= 1 { plot.enter(.occupied, now); changing.remove(id) }
        default: changing.remove(id) }
        plots[id] = plot; updateUtility(id) }
    mutating func omens(_ sky: CityWorldDirector.Sky, _ layout: CityFantasyLayout, _ show: CityFantasyShowcase?,
                         applySignals: Bool = true, stageOnly: Bool = false, cold: Bool = false) {
        let now = clock.simTime, s = sky.signals
        if applySignals {
            omenTarget = sky.omens
            cthulhuReason = s.totalGPUs > 0 ? "Cthulhu · \(s.usedGPUs)/\(s.totalGPUs) GPUs · \(s.pendingGPU) queued" : "Cthulhu · beyond the rim"
            carcosaWanted = sky.audience(layout).map { court, fault in
                let intensity = show == nil ? fault.intensity : s.faults.contains { $0.host != fault.host } ? 1 : 0.8
                return CarcosaOmen(court: court, reason: "The Yellow King · \(fault.host) \(s.ruinTiers[court.plotID] == .collapsed ? "down" : "drained")", intensity: intensity) } }
        // The physical emergence is a bounded stroke; pressure still controls its extent
        // below full saturation. Lower the old court completely before moving the body.
        let instant = cold || show != nil
        if instant || carcosaRise == 0 { carcosa = carcosaWanted }
        let abyss = min(1, 2 * omenTarget.abyssLevel)
        let king = carcosaWanted?.court.plotID == carcosa?.court.plotID && carcosaWanted != nil ? min(1, 2 * omenTarget.carcosaLevel) : 0
        if instant { (dread, cthulhuRise, carcosaRise) = (omenTarget.dread, abyss, king) }
        if instant || !stageOnly { (prevDread, prevCthulhuRise, prevCarcosaRise) = (dread, cthulhuRise, carcosaRise) }
        if !instant && !stageOnly {
            let stroke = WorldClock.dt / 2.5
            func approach(_ x: Double, _ target: Double) -> Double { min(x + stroke, max(x - stroke, target)) }
            // Dread describes census severity; the creatures, not the measurement, travel.
            dread = omenTarget.dread
            cthulhuRise = approach(cthulhuRise, abyss)
            carcosaRise = approach(carcosaRise, king)
        }
        if let wanted = carcosaWanted, wanted.court.plotID == carcosa?.court.plotID { carcosa = wanted }
        cthulhuStage = cthulhuRise > 0 ? omenTarget.abyss ?? .stirring : nil
        abyssSince = cthulhuRise > 0.001 ? abyssSince ?? now : nil
        wardRadius = layout.wardRadius
        let ward = cthulhuStage != nil || carcosa != nil || show == .golemWard || sky.isGuarded || thermal != nil || crews.contains { $0.role == .golem && $0.phase == .working } ||
            containments.contains { $0.value.strength > 0 && phase($0.key).map { $0 == .spreading || $0 == .holding } == true }
        if !ward { wardRadius = 0 }
        wardSince = ward || CityWorldSimulation.titanWakeTarget(cpuFraction: sky.signals.cpuLoad) > 0 ? wardSince ?? now : nil }
    /// W41-C1: the world integrates every deck; telemetry only moves targets.
    private mutating func stepIsles() { let dt = Float(WorldClock.dt)
        for k in isles.ord.indices { let o = Int(isles.ord[k]), r = field.plotRects[o], out = isles.step(k, dt: dt)
            field.plotZ[o] = CGFloat(isles.z[k]); field.plotTilt[o] = isles.tilt[k]
            motion.moveDeck(o, to: field.plotZ[o])
            isles.dead[k] = 0
            let id = field.plotIDs[o - 1], heat = 0.9 * isles.theta[k]
            if let prior = plots[id]?.thermal, heat > prior { plots[id]?.thermal = heat }
            let under = isles.z[k] - isles.depth[k], water = Float(CanyonTerrain.waterZ)
            for j in 0..<out.splash { // six perimeter jets per splash unit
                let t = Float((clock.step &* 7 &+ j &* 13 &+ k &* 29) % 64) / 64 * 2 * .pi
                // Displaced water breaks over the rim of the descending deck.
                // Keep the waterline source outside the slab and the entire fan
                // inside its stamped cells, even where a corner cuts a cell.
                let x = cos(t), y = sin(t), side = abs(x) >= abs(y)
                let normal = side ? SIMD2<Float>(copysign(1, x), 0) : SIMD2<Float>(0, copysign(1, y))
                let tangent = SIMD2(-normal.y, normal.x), inset = Float(field.cell / 2) + 0.05
                let half = SIMD2(Float(r.width), Float(r.height)) * 0.5
                let rim = SIMD2(x, y) * half / max(abs(x), abs(y))
                let edge = SIMD2(Float(r.midX), Float(r.midY)) + rim + normal * 1.25
                let limits = half - SIMD2(repeating: inset)
                for m in 0..<6 {
                    let q = simd_clamp(rim + tangent * ((Float(m) - 2.5) * 0.9), -limits, limits)
                    let aim = SIMD3(Float(r.midX) + q.x, Float(r.midY) + q.y, isles.z[k])
                    launchParcel(from: .init(edge.x, edge.y, max(water, under)), to: aim, kind: .water,
                                 mass: 24, src: -Int16(200 + k), zone: isles.ord[k], slope: 1.6, target: .surface) } }
            if out.blast > 0 { let c = CGPoint(x: r.minX + r.width * 0.70, y: r.minY + r.height * 0.70)
                shock(c, min(12, 4 + out.blast), min(18, 6 + out.blast), 0, z: CGFloat(water)) } }
        for i in motion.table.active.indices where motion.table.active[i].prone {
            if let k = isles.slot(motion.table.active[i].plot) { isles.dead[k] += 1 }
        } }
    /// W41 §7.4: a Works Sky-Shuttle. Idle shuttles integrate the W37 commitment `ċ = (max pull − c)/τ_c` over every island's
    /// cargo, salvage and tether demand (pull = D·exp(−ETA/90 s)) and sortie past 0.6; flights reuse `CrewFlight`.
    private mutating func shuttle(_ c: inout Crew, _ air: inout CrewFlight, taken: inout Set<Int>) {
        let now = clock.simTime, dt = Float(WorldClock.dt)
        c.body.prev = c.body.p; defer { c.syncBody() }
        func pad(_ k: Int) -> CGPoint { CivicArchetype.shuttleLanding(on: field.plotRects[Int(isles.ord[k])]) }
        func drop(_ o: UInt16) -> CGPoint { let r = field.plotRects[Int(o)]; return CGPoint(x: r.midX, y: r.maxY + 1.2) }
        if c.phase == .idle {
            // Recover from a physically reachable site, not from a scalar count of
            // simulated remains. Give the ground teams first claim on local calls.
            var rescue: (ordinal: UInt16, site: CGPoint, priority: Double)?
            func consider(_ o: UInt16, _ site: CGPoint, _ urgency: Double) {
                guard o > 0, !taken.contains(-Int(o)) else { return }
                let priority = urgency / (1 + air.home.cityDistance(site) / 300)
                if priority > (rescue?.priority ?? 0) { rescue = (o, site, priority) }
            }
            for id in changing.sorted() where plots[id]?.life == .swept && containments[id] == nil {
                guard let o = field.ordinal[id], let center = field.bounds[id]?.cityCenter else { continue }
                // An idle site's inspection need not wait for a reconstruction convoy.
                if let guardian = crews.first(where: { $0.role == .golem && $0.plot == id && $0.phase != .idle && $0.phase != .returning }) {
                    let flight = 1.75 + max(1.5, air.home.cityDistance(center) / 14)
                    // The guardian walks around the bay, so measure the route it
                    // is on, not the open water between it and the lot.
                    let walk = Double(guardian.remaining / CGFloat(guardian.body.kind.vmax))
                    // Give a committed guardian first claim, but only while it
                    // can be there within one recovery tour of the aircraft.
                    let patience = flight + Crew.loadWindow
                    if let plot = plots[id], walk <= (craters[id] != nil || plot.allocated ? patience : flight),
                       now - plot.since < patience { continue }
                }
                consider(o, center, 2 + log1p((now - plots[id]!.since) / 15)) }
            for b in motion.remains where b.target < 0 && b.plot > 0 {
                let age = now - b.since, isolated = field.islandOrd[Int(b.plot)]
                // A mainland ambulance needs a full tour to approach and load.
                if !isolated {
                    guard age > Crew.loadWindow * 2 else { continue }
                    if age <= Crew.loadWindow * 3 {
                        let ground = field.plotIDs[Int(b.plot) - 1]
                        if crews.contains(where: { $0.air == nil && $0.plot == ground && ($0.role == .military || $0.role == .utility) && ($0.phase == .rolling || $0.deployed) }) { continue }
                    }
                }
                consider(b.plot, CGPoint(city: b.p), log1p(age / 12)) }
            if let (o, site, _) = rescue {
                let id = field.plotIDs[Int(o) - 1]
                taken.insert(-Int(o)); isles.salvageTrips &+= 1
                (c.job, c.isle, c.commit, c.plot, c.onTask) = (2, isles.slot(o) ?? -1, 0, id, nil)
                air.stations = [site]; air.fly(&c, to: site, at: now); return }
            var best: (pull: Float, k: Int, job: UInt8) = (0, -1, 0)
            for k in isles.ord.indices { let decay = exp(-Float(air.home.cityDistance(pad(k)) / 14 + 1.5) / 90)
                for job: UInt8 in 1...3 where !taken.contains(k * 4 + Int(job)) {
                    if job == 2, taken.contains(-Int(isles.ord[k])) { continue }
                    let pull = isles.demand(k, job: job) * decay
                    if pull > best.pull { best = (pull, k, job) } } }
            c.commit += (Double(best.pull) - c.commit) * (WorldClock.dt / 8)
            guard best.k >= 0, c.commit >= 0.6 else { return }
            let k = best.k
            (c.job, c.isle, c.commit, c.crates) = (best.job, k, 0, 0)
            taken.insert(k * 4 + Int(best.job))
            if best.job == 2 { taken.insert(-Int(isles.ord[k])); c.onTask = nil }
            switch best.job { case 1: isles.cargoTrips &+= 1; case 2: isles.salvageTrips &+= 1; default: isles.tetherTrips &+= 1 }
            c.plot = field.plotIDs[Int(isles.ord[k]) - 1]; air.stations = [pad(k)]
            air.fly(&c, to: pad(k), at: now); return }
        if !c.deployed { air.advance(&c, at: now, deck: field.plotZ[Int(field.ordinal[c.plot] ?? 0)]); return }
        let k = c.isle
        guard c.job == 2 || isles.ord.indices.contains(k) else { air.fly(&c, to: air.home, at: now, returning: true); return }
        c.phase = .working
        let age = now - c.since
        switch c.job {
        case 1 where c.crates == 0: // load at the island pad, 1.5 s per crate
            let n = max(1, min(8, Int(isles.stock[k])))
            guard age >= 1.5 * Double(n) else { return }
            let o = isles.dest[k]
            guard o != 0 else { break }
            isles.stock[k] = max(0, isles.stock[k] - Float(n))
            (c.crates, c.dropOrd, c.plot) = (UInt8(n), o, field.plotIDs[Int(o) - 1])
            air.stations = [drop(o)]
            air.fly(&c, to: drop(o), at: now)
            return
        case 1: // sling the stack down at the GPU doorway, then fly home
            guard air.lift(now) == 0 else { return }
            if isles.drops.indices.contains(Int(c.dropOrd)) { isles.drops[Int(c.dropOrd)] += Float(c.crates) }
            c.crates = 0
        case 2:
            let o = field.ordinal[c.plot]!
            func hoist(_ site: CGPoint) -> Bool {
                let p = c.position(1)
                if air.stations.first != site { c.onTask = nil }
                c.relane(p, site, advance: 14 * WorldClock.dt)
                if c.lane.length > 0 { air.bearing = c.lane.heading }
                air.stations[0] = site
                return c.s == c.lane.length }
            if plots[c.plot]?.life == .swept, let i = task(c.plot, from: c.position(1)) {
                c.target = i
                if hoist(field.center(i)) { clear(c.position(1), radius: 3) }
                return }
            if let bag = motion.remains.first(where: { $0.plot == o && $0.target < 0 && (k >= 0 || now - $0.since > Crew.loadWindow * 2) }) {
                guard hoist(CGPoint(city: bag.p)) else { return }
                if let since = c.onTask, now - since >= 6 {
                    motion.salvage(bag.id, at: c.position(1), step: clock.step)
                    c.onTask = nil
                    if k >= 0 { isles.salvaged[k] += 1 }
                } else if c.onTask == nil { c.onTask = now }
                return }
            if plots[c.plot]?.life == .swept, let center = field.bounds[c.plot]?.cityCenter { _ = hoist(center); return }
            if k >= 0 { isles.salvaged[k] += dt * 0.1 }
            guard k < 0 || isles.demand(k, job: 2) < 0.05 || age > 90 else { return }
        default: // tether: the rig shortens the lift recovery while the shuttle holds station
            isles.pull[k] = 1
            guard isles.z[k] >= isles.targetZ(k) - 0.3 || isles.hT[k] == 0 || age > 120 else { return }
        }
        air.fly(&c, to: air.home, at: now, returning: true)
    }
    mutating func stepField(inputs: WorldInputs = .init(), sync: (inout Self) -> Void = { _ in }) {
        for p in inputs.parcels { if parcels.count < 256 { insert(p) } else { resolveAnalytic(p) } }
        arriveParcels(); combatTiming?.mark(.parcels)
        if !isles.ord.isEmpty { stepIsles() }
        // GPU couriers carry delivered crates indoors at one crate per 4 s per block (W41 §5.5).
        for o in isles.drops.indices where isles.drops[o] > 0 { isles.drops[o] = max(0, isles.drops[o] - Float(WorldClock.dt) / 4) }
        if let counts = inputs.campers { campers = counts }
        if let next = inputs.wind { wind = next }
        if !inputs.crashes.isEmpty || inputs.campers != nil || inputs.wind != nil { log.inputs[clock.step] = inputs }
        for id in pendingImpacts.keys.sorted() {
            guard let land = pendingImpacts[id], let f = impacts[id], let r = field.bounds[id] else { continue }
            if (clock.step == land || clock.step == clock.skipped.upperBound && clock.skipped.contains(land)),
               plots[id]?.health == nil && plots[id]?.fortified == false {
                impact(r.cityCenter, plot: id, handoff: f.handoff, radius: min(r.width, r.height) * 0.48, job: f.job) }
            if clock.step - land > 280 && plots[id]?.handoffPending != true { pendingImpacts[id] = nil; impacts[id] = nil } }
        var rng = SplitMix64(state: seed ^ 0x4352_4153_48 ^ UInt64(clock.step))
        for var crash in inputs.crashes { let i = crash.cell
            guard field.flags.indices.contains(i), crash.crushed || field.flags[i] & WorldField.road != 0, wrecks[i] == nil else { continue }
            if wrecks.count == 16 {
                guard crash.crushed, let oldest = wrecks.min(by: { ($0.value.step, $0.key) < ($1.value.step, $1.key) }) else { continue }
                wrecks[oldest.key] = nil }
            if crash.crushed { crash.step = clock.step }; wrecks[i] = crash
            field.depositRubble(i, max(field.rubble[i], crash.crushed ? 96 : 160))
            if crash.crushed { continue }
            let p = crash.point ?? field.center(i)
            blast(at: .init(Float(p.x), Float(p.y), 0), e: 0.5, heat: 0.2, couple: 0.1)
            if crash.ignites || rng.next() & 3 == 0 { field.fuel[i] = 96; ignite(i, strength: 150) } }
        sweepBlasts()
        fixtures.step(field, motion: motion, crews: crews, campers: campers, tick: clock.step)
        if !fixtures.active.isEmpty || field.bridgeSag.contains(where: { $0 != 0 }) || field.crossingSag.contains(where: { $0 != 0 }) || !field.felledLogs.isEmpty {
            field.setLogs(from: fixtures)
            for i in fixtures.spans {
                let x = Float(fixtures.x[i]), k = fixtures.entries[i].source
                field.bridgeSag[k] = Structure.spanSag(x)
                field.bridgeSpeed[k] = Structure.spanSpeed(x) }
            for (k, i) in fixtures.crossingSpans.enumerated() { field.crossingSag[k] = min(0.4, Structure.spanSag(Float(fixtures.x[i]))) } }
        if field.infectionChanged {
            for i in field.islandCells where field.infection[i] > 0 { let id = field.plotIDs[Int(field.plot[i]) - 1]
                if plots[id]?.fortified == true { field.infection[i] = 0; continue }
                if containments[id]?.strength ?? 0 == 0 {
                    if plots[id] == nil { plots[id] = .init() }
                    seedZone(id, strength: 1) } }
            field.infectionChanged = false }
        stepAbyss()
        if !isles.ord.isEmpty || thermal != nil || abyss != nil || !changing.isEmpty || !containments.isEmpty || !utilityCalls.isEmpty
            || !motion.remains.isEmpty || !fires.isEmpty || !wrecks.isEmpty || !field.active.isEmpty
            || crews.contains(where: { ($0.phase != .idle || $0.commit > 0.001) && $0.role != .kaiju && $0.role != .ufo }) { respond() }
        resolveGiants(); combatTiming?.mark(.routes)
        for id in changing.sorted() { evolve(id) }
        sync(&self); combatTiming?.mark(.configure); let revision = structureRevision
        if wardRadius > 0, !motion.bodies.isEmpty, let g = crews.first(where: { $0.role == .golem }), g.phase == .working || g.phase == .idle {
            shock(g.position(1), Float(wardRadius), 6, 0, ward: true) }
        let zones = containments.keys.sorted()
        if !zones.isEmpty { prepareContainments(zones) }; combatTiming?.mark(.containments)
        combatTiming?.begin()
        if !motion.bodies.isEmpty || crews.contains(where: { $0.deployed && $0.role != .kaiju && $0.role != .ufo }) {
            motion.orders(&field, crews: &crews, zones: containments, step: clock.step, seed: seed)
            refreshWalls(); wash() }
        combatTiming?.decided()
        motion.step(&field, step: clock.step, crews: crews)
        if let graph = field.pathGraph, !medicine.hospitals.isEmpty {
            motion.attend(&medicine, graph: graph, step: clock.step)
        }
        if !field.conduits.isEmpty || !field.hardware.isEmpty {
            field.stepInfrastructure(dt: WorldClock.dt, motion: &motion)
        }
        if !motion.bloodDrops.isEmpty {
            var room = max(0, 48 - parcels.count { $0.kind == .blood })
            for p in motion.bloodDrops {
                if room > 0 && parcels.count < 256 { insert(p); room -= 1 }
                else { resolveAnalytic(p) }
            }
            motion.bloodDrops.removeAll(keepingCapacity: true)
        }
        if !motion.retirements.isEmpty { for body in motion.remains where motion.retirements[body.id]?.kind == .settle && body.plot > 0 &&
            !field.islandOrd[Int(body.plot)] { updateUtility(field.plotIDs[Int(body.plot) - 1]) } }
        combatTiming?.resolved()
        if !motion.pendingSpills.isEmpty { spread() }; if !zones.isEmpty { spores(zones) }
        reclaim(); if !field.active.isEmpty { burn() }
        if !snowSeeded { settleSnow() }
        stepSnow()
        combatTiming?.mark(.burn)
        for id in damagePlots.sorted() { updateUtility(id) }
        if crews.contains(where: { ($0.role == .utility || $0.role == .golem) && $0.deployed }) { restore() }
        if !zones.isEmpty { finishContainments(zones); refreshWalls() }; combatTiming?.mark(.containments)
        if structureRevision != revision { sync(&self) }
        updatePower(); field.refresh()
        stimuli.removeAll(keepingCapacity: true)
        for fire in fires { stimuli.append(.init(kind: .fire, center: fire.point, radius: 10)) }
        for id in craters.keys.sorted() { stimuli.append(.init(kind: .impact, center: craters[id]!, radius: 7)) }
        for id in zones where (containments[id]?.strength ?? 0) > 0 && phase(id) != .sweeping {
            if let r = field.perimeters[id] { stimuli.append(.init(kind: .outbreak, center: r.cityCenter, radius: max(r.width, r.height) / 2 + 2)) } }
        for k in motion.bodies.indices where motion.loose(motion.bodies[k], field) {
            let p = CGPoint(city: motion.bodies[k].p)
            stimuli.append(.init(kind: .outbreak, center: p, radius: 5)) }
        for i in wrecks.keys.sorted() where wrecks[i]!.tow < 0 { stimuli.append(.init(kind: .wreck, center: field.center(i), radius: 8)) }
        advanceHazards() }
    private func wallWork(_ id: String) -> Bool { guard let z = containments[id] else { return false }
        if z.strength == 0 && !z.recovered { return z.blueprint.contains { field.sealed[$0] < 255 } }
        return z.blueprint.contains { field.sealed[$0] > 0 && field.barrierRefs[$0] == 1 } }
    private mutating func spread() {
        for n in motion.pendingSpills { let id = field.plotIDs[Int(n) - 1]
            guard containments[id] == nil, plots[id]?.fortified != true else { continue }
            seedZone(id, strength: 0.25, spill: true)
            let p = activities[id]?.footprint.cityCenter ?? field.plotRects[Int(n)].cityCenter
            motion.residents(n, at: p, count: 2 + (plots[id]?.allocated == true ? 1 : 0), field: field, step: clock.step) }
        motion.pendingSpills.removeAll(keepingCapacity: true) }
    private func wantsUtility(_ id: String, hauls: Set<UInt16>? = nil) -> Bool { guard let p = plots[id], let ord = field.ordinal[id] else { return false }
        return (!field.islandOrd[Int(ord)] && (hauls?.contains(ord) ?? motion.needsHaul(ord))) || containments[id]?.strength == 0 && wallWork(id) || p.life != .swept && (incidents.contains(id) || stalled.contains(id) || p.handoffPending && craters[id] != nil ||
            p.life == .occupied && !p.locked && p.buildings.contains { $0.integrity < 1 }) }
    private mutating func updateUtility(_ id: String) { if !wantsUtility(id) { utilityCalls.removeAll { $0 == id } }
        else if containments[id]?.recovered == true && utilityCalls.first != id { utilityCalls.removeAll { $0 == id }; utilityCalls.insert(id, at: 0) }
        else if !utilityCalls.contains(id) { utilityCalls.append(id) } }
    private func safeToRepair(_ id: String) -> Bool { guard let ord = field.ordinal[id] else { return false }
        return (containments[id]?.strength == 0 ? wallWork(id) : containments[id] == nil && (plots[id]?.locked == false || motion.needsHaul(ord))) && !fires.contains { $0.plotID == id } }
    private func task(_ id: String, from origin: CGPoint) -> Int? { guard let r = field.bounds[id], let ord = field.ordinal[id] else { return nil }
        let sweep = plots[id]?.life == .swept, paving = plots[id]?.allocated == true
        var best: Int?, priority: CGFloat = -1
        func dry(_ i: Int) -> Bool { let p = field.center(i); return motion.standable(.init(Float(p.x), Float(p.y), Float(field.plotZ[Int(field.plot[i])])), field) }
        func consider(_ i: Int) {
            guard wrecks[i] == nil, field.rubble[i] > 0 || field.blight[i] > 0 || field.infection[i] > 0 || paving && field.plot[i] == ord && field.moss[i] > 0 else { return }
            let score = CGFloat(max(1, field.rubble[i])) / max(1, origin.cityDistance(field.center(i)))
            if score > priority, sweep || motion.utilityStance(i, from: origin, field: field) != nil { best = i; priority = score } }
        for i in field.cells(in: r) where field.plot[i] == ord || field.buildings[i]?.plotID == id { consider(i) }
        for i in spills[id] ?? [] where field.rubble[i] > 0 { consider(i) }
        guard sweep, let i = best, !dry(i) else { return best }
        return field.cells(in: field.center(i).citySquare(3)).first { field.center(i).cityDistance(field.center($0)) <= 3 && dry($0) } ?? i }
    private mutating func clear(_ p: CGPoint, radius: CGFloat, excluding other: CGPoint? = nil) {
        for i in field.cells(in: p.citySquare(radius)) where wrecks[i] == nil && p.cityDistance(field.center(i)) <= radius && (other?.cityDistance(field.center(i)) ?? .infinity) > radius {
            guard field.rubble[i] > 0 || field.blight[i] > 0 || field.infection[i] > 0 || field.moss[i] > 0 else { continue }
            field.clearRubble(i, by: radius == 3 ? 255 : 64); field.blight[i] = 0; field.moss[i] = 0; field.infection[i] = 0 } }
    private mutating func golemRoute(from origin: CGPoint, to target: CGPoint) -> [CityPathGraph.Edge] {
        // Stop at the first reachable hand pose instead of driving the hips
        // into a rubble pile, a truck, or the standing wall behind the pile.
        let reach = CityScale.titanReach
        if origin.cityDistance(target) <= reach { return [.init(origin, origin, reversing: false)] }
        // Fire changes costs, not connectivity. Don't exhaust A* every tick for the
        // same disconnected pair. Bare fields have no versioned clearance raster.
        if let miss = deniedWalk, miss.origin == origin, miss.target == target,
           miss.clearance == field.clearanceRevision, !field.clear.isEmpty { return [] }
        if let cell = field.index(target), field.clearance(cell) < CityScale.titanRadius {
            // A blocked goal snaps to a dry cell. No route can help if neither a
            // final stance nor any intermediate waypoint would be in arm's reach.
            let possible = field.cells(in: target.citySquare(reach + 3)).contains { i in
                guard field.clearance(i) >= CityScale.titanRadius else { return false }
                let point = field.center(i), d = point.cityDistance(target)
                return d <= reach || d <= reach + 3 && field.walkerDepth(point) < 0.5 }
            if !possible { deniedWalk = (origin, target, field.clearanceRevision); return [] }
        }
        let motion = motion, field = field
        var path = CityPathGraph.walkerRoute(from: origin, to: target, role: .golem, field: field, kaijuSweep: {
            motion.titanWalkable(from: $0, to: $1, field: field) })
        if path.isEmpty { deniedWalk = (origin, target, field.clearanceRevision); return [] }
        guard let i = path.firstIndex(where: { $0.end.cityDistance(target) <= reach }) else {
            return path.last.map({ $0.end.cityDistance(target) <= reach + 3 }) == true ? path : [] }
        let e = path[i], d = e.start.toward(target), along = d.dot(e.heading), across = d.cross(e.heading)
        let distance = (along - sqrt(max(0, reach * reach - across * across))).clamped(to: 0...e.length)
        path.removeLast(path.count - i)
        path.append(.init(e.start, e.point(distance), reversing: false))
        return path
    }
    private func needsGuardian(_ id: String, _ cell: Int) -> Bool {
        guard let ord = field.ordinal[id] else { return false }
        return plots[id]?.life == .swept || field.rubble[cell] > 0 || field.scorch[cell] > 0 || field.blight[cell] > 0
            || motion.remains.contains { $0.plot == ord && $0.target < 0 } }
    /// Pick the next job from where the guardian stands, keeping the way it came for the walk home.
    private mutating func redirect(_ c: inout Crew, _ now: Double) {
        let p = c.position(1)
        guard let next = golemTarget(from: p) else { c.depart(now); return }
        let lanes = golemRoute(from: p, to: next.point)
        guard !lanes.isEmpty else { c.depart(now); return }
        var traveled = Array(c.route.prefix(c.edge))
        if c.route.indices.contains(c.edge), c.route[c.edge].start != p { traveled.append(.init(c.route[c.edge].start, p, reversing: false)) }
        c.mission.assign(next.cell)
        (c.target, c.plot, c.since) = (next.cell, next.plot, now)
        c.approach(traveled + lanes, nearby: false, from: traveled.count) }
    private func golemTarget(from origin: CGPoint) -> (point: CGPoint, cell: Int, plot: String)? {
        var best: (point: CGPoint, cell: Int, plot: String)?, score = CGFloat.zero
        let closed = closedToGuardian.flatMap { $0.origin == origin && $0.clearance == field.clearanceRevision ? $0.plots : nil }
        func consider(_ p: CGPoint, _ i: Int, _ ord: UInt16, _ pressure: CGFloat) {
            guard ord > 0, !field.islandOrd[Int(ord)] else { return }
            let id = field.plotIDs[Int(ord) - 1]
            if closed?.contains(id) == true { return }
            // Recovery can dispatch the golem while the old cordon is still being dismantled.
            if let zone = containments[id] {
                guard zone.recovered, plots[id]?.life == .swept, plots[id]?.locked == false else { return }
            }
            let demand = plots[id]?.life == .swept ? 3 + log1p(CGFloat(max(0, clock.simTime - (plots[id]?.since ?? 0))) / 15) : 0
            let gain = (pressure + demand) / (1 + origin.cityDistance(p) / 16)
            if gain > score || gain == score && gain > 0 && i < best!.cell { (best, score) = ((p, i, id), gain) }
        }
        for cell in field.active { let i = Int(cell), ord = field.plot[i]
            guard wrecks[i] == nil, field.fire[i] == 0 else { continue }
            let pressure = CGFloat(field.rubble[i]) + CGFloat(field.scorch[i]) * 0.6 + CGFloat(field.blight[i]) * 0.5
            if pressure > 0 { consider(field.center(i), i, ord, pressure / 255) } }
        for id in changing.sorted() where plots[id]?.life == .swept {
            guard let ord = field.ordinal[id], !field.islandOrd[Int(ord)], let rect = field.bounds[id] else { continue }
            if let i = task(id, from: origin) ?? field.index(rect.cityCenter) { consider(field.center(i), i, ord, 1) } }
        for b in motion.remains where b.target < 0 && clock.simTime - b.since > Crew.loadWindow {
            let p = CGPoint(city: b.p)
            if let i = field.index(p) { consider(p, i, b.plot, 0.35 + CGFloat(Curve.psi(Float(clock.simTime - b.since) / 45))) } }
        return best
    }
    private mutating func restore() {
        for c in crews where c.deployed { let id = c.plot
            if c.role == .golem {
                let p = c.position(1), contact = c.handContact(in: field)
                clear(contact, radius: 3); motion.absorb(at: contact, field: &field, step: clock.step)
                for i in field.cells(in: p.citySquare(3)) where field.scorch[i] > 0 && p.cityDistance(field.center(i)) <= 3 {
                    field.scorch[i] -= min(field.scorch[i], 4) } }
            guard c.role == .utility, containments[id] == nil, safeToRepair(id), var plot = plots[id] else { continue }
            var present = false, previous: CGPoint?
            for b in motion.bodies where b.slot == c.slot && b.kind == .worker && b.surface == .ground && b.hp > 0 { let p = CGPoint(city: b.p)
                clear(p, radius: 1, excluding: previous); previous = p; present = present || field.bounds[id]?.contains(p) == true }
            guard present, plot.life == .occupied, task(id, from: c.position(1)) == nil else { continue }
            for k in plot.buildings.indices where plot.buildings[k].integrity < 1 { var b = plot.buildings[k]
                b.integrity = min(1, b.integrity + 0.05); b.healed += 0.05
                if b.integrity == 1 { b.breaches.removeAll(); b.healed = 0 }
                else if b.healed >= 0.2 { b.healed -= 0.2; if !b.breaches.isEmpty { b.breaches.removeLast() } }
                plot.buildings[k] = b; revise(id) }
            plots[id] = plot; updateUtility(id) } }
    private func landing(_ id: String) -> [CGPoint] { guard let r = field.bounds[id] else { return [] }
        let front = CivicArchetype.shuttleLanding(on: r), ordinal = field.ordinal[id]
        var sites: [CGPoint] = []
        // Prefer the front promenade. Reject blocked cells even on a freshly cratered deck.
        for dy in [0.0, -1.4, -2.8, -4.2] {
            for dx in [0.0, -1.5, 1.5, -3, 3, -4.5, 4.5, -6, 6, -7.5, -9] { let p = CGPoint(x: front.x + dx, y: front.y + dy)
                guard r.cityInset(0.6).contains(p), let i = field.index(p), field.plot[i] == ordinal,
                      !field.blocksDriving(i), motion.standable(.init(Float(p.x), Float(p.y), Float(field.plotZ[Int(ordinal ?? 0)])), field) else { continue }
                sites.append(p); if sites.count == 5 { return sites } } }
        return [] }
    mutating func stepUFO(_ lease: UFOLease?, applySignals: Bool = true) { if applySignals { ufoWanted = lease }
        let k = crews.count - 1
        guard ufoWanted != nil || crews[k].phase != .idle else { return }
        var c = crews[k], air = c.air!
        sortie(&c, &air, lease: ufoWanted)
        if c.phase == .idle { ufoLease = nil }
        c.air = air; crews[k] = c }
    private mutating func sortie(_ c: inout Crew, _ air: inout CrewFlight, lease: UFOLease? = nil) { let now = clock.simTime, fire = c.role == .fire
        c.body.prev = c.body.p; defer { c.syncBody() }
        if c.role == .ufo {
            air.previousBeam = air.beam
            if c.deployed {
                c.prevS = c.s
                if let lease, c.plot == lease.plotID {
                    c.phase = .working; ufoLease = lease
                    air.hoverZ = lease.hover; c.body.p.z += Float((lease.hover - c.height(1)).clamped(to: -0.75...0.75))
                    air.beam = min(1, air.beam + WorldClock.dt)
                    let p = c.position(1)
                    if p != lease.court { c.relane(p, lease.court, advance: 0.8) }
                    return }
                if air.beam > 0 { air.beam = max(0, air.beam - 1.4 * WorldClock.dt); return }
            } else if c.phase != .idle && (c.phase == .returning ? lease == nil : lease?.plotID == c.plot) {
                air.advance(&c, at: now, deck: 0); return }
            if let lease {
                (c.plot, air.hoverZ, ufoLease) = (lease.plotID, lease.hover, lease)
                air.fly(&c, to: lease.court, at: now)
            } else if c.phase != .idle { air.fly(&c, to: air.home, at: now, returning: true) }
            return }
        func station(_ p: CGPoint, home: CGPoint) -> CGPoint {
            guard thermal != nil else { return CGPoint(x: p.x - 6, y: p.y + 3) }
            // Approach from the near side. Keep the rotor disc beyond the full tail
            // sweep without putting the belly lamp outside its optical range.
            let inward = home.cityDistance(p) > 0.001 ? p.cityUnit(to: home) : CGVector(dx: -1, dy: 0)
            return p.cityShift(inward, CityScale.kaijuReach + 4)
        }
        if !fire { doorGunner(c, &air) }
        if c.phase == .idle, c.commit < 0.55 { return }
        var outbreak: String?
        if !fire && (c.phase == .idle || c.thermal != nil) {
            // A strike ties up the spotter. Only an island, unreachable by the
            // ground patrols, can divert it to insert a squad during the strike.
            for (id, zone) in containments where zone.strength > 0 &&
                (thermal == nil || field.islands.contains(id)) &&
                (outbreak == nil || id < outbreak!) && phase(id) != .cleared { outbreak = id } }
        if c.phase == .idle || (c.thermal != nil && outbreak != nil) { let destination: CGPoint
            if fire { guard let f = fires.first else { return }
                (c.plot, c.target, destination) = (f.plotID, f.cell, f.point)
            } else if let id = outbreak { let stations = landing(id)
                guard let p = stations.first, let cell = field.index(p) else { return }
                (c.plot, c.target, c.thermal, air.stations, destination) = (id, cell, nil, stations, p)
            } else if let p = thermal?.center ?? tentacles.first?.point ?? abyss {
                c.thermal = .init(x: p.x, y: p.y, z: 8); destination = station(p, home: air.home)
            } else { return }
            air.fly(&c, to: destination, at: now); return }
        let deck = field.plotZ[Int(field.ordinal[c.plot] ?? 0)]
        if !c.deployed { air.advance(&c, at: now, deck: deck); return }
        if fire {
            c.prevS = c.s
            if field.fire[c.target] == 0, let next = fires.first(where: { $0.plotID == c.plot }) { c.target = next.cell }
            if field.fire[c.target] > 0 { let p = c.position(1), aim = anchors[c.target]?.cityFoot ?? field.center(c.target), d = p.cityDistance(aim)
                if d > 0.01 { c.relane(p, aim, advance: 1.6) }
                if d > 0.3 { return }
                if c.phase != .working || now - c.since >= 1 {
                    (c.phase, c.since) = (.working, now)
                    let q = c.position(1), h = air.bearing, model = CityVoxelHelicopter(fire: true, beat: now, still: true, hover: true)
                    let socket = model.socket(2, 0, 3, at: .init(x: q.x, y: q.y, z: c.height(1)), angle: Voxels.angleStep(heading: atan2(h.dy, h.dx)))
                    let o = SIMD3(Float(socket.x), Float(socket.y), Float(socket.z)), target = SIMD3(Float(aim.x), Float(aim.y), 0)
                    let side = SIMD3(Float(-h.dy), Float(h.dx), 0), along = SIMD3(Float(h.dx), Float(h.dy), 0), zone = field.plot[c.target]
                    for j in 0..<12 {
                        var fan = along * (Float(j / 6) - 0.5) * 0.55 + side * (Float(j % 6) - 2.5) * 0.55
                        let spot = CGPoint(city: target + fan)
                        if !field.plotRects[Int(zone)].contains(spot) || field.index(spot).map({ field.plot[$0] }) != zone { fan = .zero }
                        launchParcel(from: o + fan * 0.12, to: target + fan, kind: .water, mass: 96,
                                     src: -Int16(c.slot + 1), zone: zone, slope: 0.7002, target: .surface) } }
                return } } else if c.thermal != nil {
            if let p = thermal?.center ?? tentacles.first?.point ?? abyss { let hold = station(p, home: air.home)
                c.thermal = .init(x: p.x, y: p.y, z: 8)
                // A spot lights only what is below it: a distant threat is flown to first, never lit across the map (W37 §9.4).
                if thermal != nil ? c.position(1).cityDistance(hold) < 1 : CrewFlight.withinSpot(c.position(1), hold) {
                    c.phase = .working
                } else { air.fly(&c, to: hold, at: now) }
                return }
        } else if air.extracting { if air.lift(now) < 1 { return } } else { guard air.lift(now) == 0 else { return }
            if (containments[c.plot]?.strength ?? 0) > 0 && phase(c.plot) != .cleared || loading(&c, now) {
                if c.reserve > 0 || motion.awaitingBoarding(c.slot) { c.phase = .working; return } }
            for b in motion.bodies where b.slot == c.slot { if b.surface == .air || b.surface == .dead { return }
                air.stations[b.member] = .init(city: b.p) }
            (c.phase, air.extracting, air.winch) = (.onScene, true, now); return }
        air.fly(&c, to: air.home, at: now, returning: true) }
    private mutating func doorGunner(_ c: Crew, _ air: inout CrewFlight) {
        let dt = WorldClock.dt, p = c.position(1), h = air.bearing
        air.barrelHeat *= exp(-0.85 * dt)
        air.gunAim = nil
        let scene = Curve.ss(0.45, 0.8, c.commit)
        guard scene > 0, c.deployed else { return }
        var density = 0.0, best = 0.0, chosen: (SIMD3<Float>, SIMD3<Float>, UInt32?, Double)?
        let soldiers = motion.bodies
        func consider(_ q: SIMD3<Float>, _ threat: Double, _ id: UInt32?) {
            let center = CGPoint(city: q), range = p.cityDistance(center)
            guard range < 22 else { return }
            let weight = threat * exp(-Double(range) / 8)
            density += weight
            guard weight > best else { return }
            let side = p.toward(center).cross(h) > 0 ? -16 : 15
            let model = CityVoxelHelicopter(fire: false, beat: clock.simTime, still: true, hover: true)
            let muzzle = model.socket(-3, side, 15, at: .init(x: p.x, y: p.y, z: c.height(1)), angle: Voxels.angleStep(heading: atan2(h.dy, h.dx)))
            let o = SIMD3(Float(muzzle.x), Float(muzzle.y), Float(muzzle.z)), ray = q - o, length = simd_length_squared(ray)
            guard length > 0, !motion.blocked(o, q) else { return }
            func clear(_ b: Locomotion.Body) -> Bool {
                let d = b.p + SIMD3(0, 0, 0.72) - o, t = simd_dot(d, ray) / length
                return t <= 0 || t >= 1 || simd_length_squared(d - ray * t) > 0.64 }
            guard soldiers.allSatisfy({ $0.kind == .zombie || clear($0) }), motion.citizens.allSatisfy(clear) else { return }
            best = weight; chosen = (o, q, id, threat)
        }
        // As with a deployed rifle squad, a thermal aim takes precedence over
        // nearby ground targets until the aircraft is actually reassigned.
        if c.thermal == nil || thermal == nil {
            for b in soldiers where b.kind == .zombie && b.hp > 0 && b.surface != .water {
                consider(b.p + SIMD3(0, 0, 0.72), 1, b.id) } }
        if let t = c.thermal { consider(.init(Float(t.x), Float(t.y), Float(t.z)), 0.9, nil) }
        if let tip = tentacles.lazy.map(\.point).min(by: { $0.cityDistance(p) < $1.cityDistance(p) }) {
            consider(.init(Float(tip.x), Float(tip.y), 1.25), cthulhuRise, nil) }
        guard let (o, q, id, threat) = chosen else { return }
        air.gunAim = .init(x: CGFloat(q.x), y: CGFloat(q.y), z: CGFloat(q.z))
        air.trigger += dt * 6 * scene * exp(-air.barrelHeat) * 2 * CitySkyOmens.phi(density / 2) * threat
        while air.trigger >= 1 {
            air.trigger -= 1; air.barrelHeat += 0.28
            let rng = SplitMix64.mix(seed ^ UInt64(clock.step) ^ UInt64(c.slot) ^ air.rounds)
            air.rounds &+= 1
            let hit = Double(rng >> 11) * 0x1.0p-53 < 0.85 * exp(-Double(simd_distance(o, q)) / 25)
            motion.emit(hit ? .rifle : .miss, o, q, clock.step, c.body.id)
            if hit, let id { motion.impulses.append(.init(o: q, dir: nil, radius: 1.5, force: 6, damage: 1, body: id)) }
            if hit, id == nil, tentacles.contains(where: { $0.point.cityDistance(CGPoint(city: q)) < 3 }) { tentacleFlinch += 0.17 }
        }
    }
    private mutating func commitFleet() {
        let fire = fireMass
        var bio = 2.0 * cthulhuRise + (thermal == nil ? 0 : 2)
        var zombies = 0, remains = 0
        dispatchHauls.removeAll(keepingCapacity: true)
        for i in motion.bodies.indices {
            if motion.bodies[i].kind == .zombie && motion.bodies[i].hp > 0 { zombies += 1 }
            if motion.bodies[i].prone {
                remains += 1
                if !utilityCalls.isEmpty && motion.bodies[i].load == 0 { dispatchHauls.insert(motion.bodies[i].plot) }
            }
        }
        bio += Double(zombies)
        for id in containments.keys.sorted() { bio += 8 * containments[id]!.strength }
        let tow = Double(wrecks.count), utility = Double(utilityCalls.count) + 0.3 * Double(remains)
        var fireRank = 0.0, bioRank = 0.0
        let isolatedFire = fires.contains { field.islands.contains($0.plotID) }
        let isolatedBio = containments.contains { $0.value.strength > 0 && field.islands.contains($0.key) }
        for k in crews.indices where crews[k].role.isVehicle {
            let c = crews[k], air = c.air != nil
            let pull: Double
            switch c.role {
            case .fire:
                // As a patch grows, successive engines become worth the round trip.
                // Even one fully burning cell needs a second hose for the flank.
                pull = air && isolatedFire ? fire : fire / (1 + 0.25 * fireRank * (fireRank + 1))
                fireRank += air ? 0 : 1
            case .military:
                let emergency = thermal == nil ? 0.0 : 1.0
                pull = air && (isolatedBio || thermal != nil || cthulhuRise > 0) ? max(bio / 10, 2 * cthulhuRise, emergency)
                    : max(bio / 10, emergency) - bioRank
                if !air { bioRank += 1 }
            case .tow: pull = tow
            case .utility: pull = utility
            case .ambulance: pull = medicine.demand
            default: continue }
            let target = Curve.ss(0.02, 0.9, pull)
            // Staffed ground engines answer a confirmed fire promptly. Keep
            // the demand taper for extra engines and the normal cooldown.
            let rise = c.role == .fire && !air ? 0.5 : 0.75
            crews[k].commit = CitySkyOmens.follow(c.commit, target, rise: rise, fall: 2.4)
            crews[k].urgency = CitySkyOmens.phi(2 * max(0, pull))
        }
    }
    private func loading(_ c: inout Crew, _ now: Double) -> Bool {
        // A bearer who cannot reach the body must not keep the whole squad there.
        if motion.hasCargo(c.slot) { c.onTask = c.onTask ?? now; return now - c.onTask! < Crew.loadWindow }
        guard let medic = motion.bodies.first(where: { $0.slot == c.slot && $0.kind == .hazmat && $0.hp > 0 }) else {
            c.onTask = nil; return motion.recovers(c, field) }
        guard medic.load != 2 else { return false }
        // Orders run after dispatch. Give the medic a full settle interval before closing the doors.
        c.onTask = c.onTask ?? now; return now - c.onTask! < 2 }
    private mutating func stepAbyss() {
        let dt = WorldClock.dt, level = cthulhuRise * max(0.5, omenTarget.abyssLevel)
        tentacleFlinch *= exp(-dt / 0.9)
        for e in motion.events.reversed() {
            if e.step < clock.step - 1 { break }
            if e.step == clock.step - 1, e.kind == .rifle,
               tentacles.contains(where: { $0.point.cityDistance(CGPoint(city: e.to)) < 2 }) { tentacleFlinch += 0.12 }
        }
        let depth = level / max(0.000001, 1 - level)
        let reach = CGFloat(0.94 - 0.64 * CitySkyOmens.phi(depth / 3) / (1 + tentacleFlinch * 0.3))
        tentacleReach += (reach - tentacleReach) * CGFloat(Curve.lag(dt, 0.55))
        if abyss == nil && level < 0.001 {
            tentacles.removeAll(keepingCapacity: true); limbs.removeAll(); return
        }
        let bend = CGFloat(CitySkyOmens.phi(depth / 2.2)), t = clock.simTime
        if let waterway = field.waterway, !waterway.berths.isEmpty { surface(waterway) } else { tentacles = (0..<5).map { i in
            // Keep the entire train in the channel even as the lead arm withdraws.
            let s = min(tentacleReach, 0.76) + CGFloat(i) * 0.047 + 0.003 * CGFloat(sin(t * 0.8 + Double(i)))
            let lane: CGFloat = i.isMultiple(of: 2) ? -0.26 : 0.22
            let lateral = lane * (CityScape.riverHalfWidth(s) - CityScape.riverIslandHalfLens(s) * 2) + 0.28 * CGFloat(sin(t + Double(i)))
            return .init(point: CGPoint(city: CityScape.riverPoint(s, lateral: lateral)))
        } }
        motion.planted.append(contentsOf: tentacles.lazy.map(\.point))
        guard clock.step.isMultiple(of: 4) else { return }
        let shockDrive = Float(CitySkyOmens.phi(level / 0.4))
        for tip in tentacles where tip.rise > 0.5 { shock(tip.point, 1.7 + 4 * shockDrive, shockDrive * 7, 0, z: tip.z) }
        for i in brine.keys.sorted() {
            let dose = brine[i, default: 0] * 0.86
            brine[i] = dose > 0.012 ? dose : nil
        }
        for station in CityScape.riverStations where station.s >= tentacleReach && station.s <= 0.96 {
            let drive = Double(bend) * Curve.ss(Double(tentacleReach) - 0.015, Double(tentacleReach) + 0.17, Double(station.s))
            for offset in [station.west - 1.1, station.east + 1.1] {
                let bank = CGPoint(x: station.x + offset, y: station.y)
                if let i = field.index(bank) {
                    brine[i] = max(brine[i, default: 0], drive)
                    field.water[i] = max(field.water[i], UInt8(clamping: Int(200 * drive))); field.activate(i)
                    if field.sealed[i] > 0 { field.setWall(i, field.sealed[i] &- min(field.sealed[i], UInt8(4 * drive))) }
                }
            }
        }
        if let tip = tentacles.first?.point, let bank = field.cells(in: tip.citySquare(9)).filter({ field.plot[$0] > 0 })
            .min(by: { field.center($0).cityDistance(tip) < field.center($1).cityDistance(tip) }) {
            let site = field.plotIDs[Int(field.plot[bank]) - 1]
            if plots[site]?.locked == false {
                field.infection[bank] = max(field.infection[bank], UInt8(clamping: Int(80 * bend))); field.activate(bank)
                if bend > 0.42, containments[site] == nil { seedZone(site, strength: Double(0.3 * bend), strain: .abyssal) }
            }
        }
    }
    /// Every limb breaks the surface somewhere, holds, sinks and comes up elsewhere. They share out river, channel and bay,
    /// and spread from the channel's mouth over more and more of the water as the abyss rises.
    private mutating func surface(_ way: CityWaterway) {
        let t = clock.simTime, spread = Double((0.94 - tentacleReach) / 0.64).clamped(to: 0...1)
        func berth(_ i: Int, _ cycle: Int) -> CityWaterway.Berth? {
            let reaches = CityWaterway.Reach.allCases, home = (i + cycle) % reaches.count
            for turn in reaches.indices { guard let all = way.berths[reaches[(home + turn) % reaches.count]], !all.isEmpty else { continue }
                let near = min(all.count, max(24, Int(Double(all.count) * spread)))
                for k in 0..<12 { let choice = all[Int(SplitMix64.mix(UInt64(i * 97 + cycle * 7_919 + k * 31)) % UInt64(near))]
                    if !limbs.indices.contains(where: { $0 != i && limbs[$0].berth.point.cityDistance(choice.point) < 9 }) { return choice } } }
            return limbs.indices.contains(i) ? limbs[i].berth : nil }
        tentacles = (0..<5).compactMap { i in
            let period = 15.0 + Double(i) * 1.7, beat = t / period + Double(i) * 0.37, cycle = Int(beat.rounded(.down)), u = beat - Double(cycle)
            if !limbs.indices.contains(i) { guard let first = berth(i, cycle) else { return nil }; limbs.append((cycle, first)) }
            else if limbs[i].cycle != cycle, let next = berth(i, cycle) { limbs[i] = (cycle, next) }
            let at = limbs[i].berth, sway = 0.28 * CGFloat(sin(t + Double(i)))
            return .init(point: CGPoint(x: at.point.x + sway, y: at.point.y), z: at.z, rise: CGFloat(Curve.ss(0, 0.13, u) * Curve.ss(1, 0.88, u))) } }
    private mutating func resolveGiants() {
        let dt = Float(WorldClock.dt)
        guard let g = crews.firstIndex(where: { $0.role == .golem }) else { return }
        let k = kaijuSlot, golem = crews[g].position(1), kaiju = crews[k].position(1)
        let contact = CityScale.titanReach + CityScale.kaijuReach
        let distance = golem.cityDistance(kaiju)
        let tension = Curve.ss(Double(contact + 2.4), Double(contact), Double(distance))
        clash += (tension - clash) * (Curve.lag(WorldClock.dt, 0.36))
        let a = crews[k].body.p, b = crews[g].body.p
        if tension > 0 {
            if distance < contact {
                let v = distance > 0.001 ? kaiju.cityUnit(to: golem) : CGVector(dx: 1, dy: 0)
                let n = SIMD3(Float(v.dx), Float(v.dy), 0), overlap = Float(contact - distance) + 0.001
                var guardian = crews[g].body, beast = crews[k].body
                let settled = motion.slideGiant(&guardian, to: b + overlap * 0.65 * n, field)
                let retreat = motion.slideGiant(&beast, to: a - max(0, overlap - simd_dot(settled - b, n)) * n, field)
                if CGPoint(city: settled).cityDistance(CGPoint(city: retreat)) >= contact {
                    guardian.p = settled; beast.p = retreat
                } else {
                    // Both pinned: do not force either hull through a wall to solve the pair.
                    guardian.p = guardian.prev; beast.p = beast.prev
                }
                crews[g].body = guardian; crews[k].body = beast }
            if clock.step.isMultiple(of: 5), clash > 0.18 {
                let mid = CGPoint(city: (a + b) / 2)
                shock(mid, 4 + 9 * Float(clash), 9 * Float(clash), 0)
                motion.emit(.splash, b + SIMD3(0, 0, 1.5), a + SIMD3(0, 0, 2.5), clock.step, crews[g].body.id)
                if let i = field.index(mid) { field.scorch[i] = max(field.scorch[i], UInt8(110 * clash)); field.activate(i) }
            }
        }
        var drag: Float = 0
        if crews[k].phase != .idle {
            var touched = Set<BuildingID>()
            for i in field.cells(in: kaiju.citySquare(CityScale.kaijuRadius)) where field.center(i).cityDistance(kaiju) < CityScale.kaijuRadius {
                if let id = field.buildings[i], touched.insert(id).inserted {
                    let intact = integrity(id)
                    drag = max(drag, intact); damage(id, by: dt * 0.07 * intact)
                }
                if field.sealed[i] > 0 { field.depositRubble(i, field.rubble[i] &+ min(255 - field.rubble[i], 4)) }
            }
        }
        for tip in tentacles.lazy.map(\.point) where tip.cityDistance(kaiju) < 5.4 {
            let v = tip.cityUnit(to: kaiju), u = Float(Curve.ss(5.4, 1.5, Double(tip.cityDistance(kaiju))))
            drag += u
            var beast = crews[k].body
            let q = beast.p + dt * u * SIMD3(Float(v.dx), Float(v.dy), 0)
            let next = motion.slideGiant(&beast, to: q, field)
            if CGPoint(city: next).cityDistance(crews[g].position(1)) >= contact { crews[k].body.p = next }
            tentacleFlinch += Double(dt * u)
        }
        structureDrag += (drag + Float(clash) - structureDrag) * min(1, 4 * dt)
    }
    private mutating func respond() { guard let routes = field.routes else { return }
        commitFleet()
        let now = clock.simTime
        for i in utilityCalls.indices.reversed() where !wantsUtility(utilityCalls[i], hauls: dispatchHauls) { utilityCalls.remove(at: i) }
        var taken = Set<Int>()
        for c in crews where c.role == .shuttle && c.phase != .idle && c.phase != .returning {
            if c.job == 2, let o = field.ordinal[c.plot] { taken.insert(-Int(o)) }
            else { taken.insert(c.isle * 4 + Int(c.job)) } }
        for k in crews.indices where crews[k].role != .kaiju && crews[k].role != .ufo { var c = crews[k]
            defer { if c.phase == .idle { c.reserve = c.defaultReserve; c.deployedMask = 0 }; crews[k] = c }
            // A parked crew has no remaining interpolation debt. Never replay the final
            // approach while responders are walking around the truck.
            c.prevS = c.s; c.clearing = nil
            if c.role.isWalker { c.body.prev = c.body.p }
            if c.role == .shuttle { if var air = c.air { shuttle(&c, &air, taken: &taken); c.air = air }; continue }
            if var air = c.air { sortie(&c, &air)
                if c.phase != .idle {
                    let p = c.body.p
                    let ahead = p + SIMD3(Float(air.bearing.dx) * 6, Float(air.bearing.dy) * 6, 0)
                    let roof = max(motion.roofZ(at: p), motion.roofZ(at: ahead))
                    if roof > 0 { c.body.p.z = max(p.z, roof + 6) }
                    for other in crews where other.slot != c.slot && other.air != nil && other.phase != .idle {
                        let d = c.body.p - other.body.p, distance = simd_length(d)
                        let push = Float(Curve.ss(8, 1.5, Double(distance)))
                        c.body.p.z += (d.z == 0 ? (c.slot < other.slot ? -1 : 1) : copysign(1, d.z)) * 8 * push
                        if roof > 0 { c.body.p.z = max(c.body.p.z, roof + 6) }
                    }
                    let wash = Float(c.commit * Curve.ss(16, 6, Double(c.height(1))))
                    if wash > 0 { shock(c.position(1), 6, 2 * wash, 0) }
                }
                c.air = air; continue }
            func free(_ cell: Int) -> Bool { !crews.contains { $0.air == nil && $0.role == c.role && $0.phase != .idle && $0.phase != .returning && $0.goal == cell } }
            if c.phase == .idle { let call: (Int, String)?
                if c.role.isVehicle, c.commit < 0.55 { continue }
                var planned: [CityPathGraph.Edge]?, fireTarget: Int?, engaging = false
                // A blocked berth disqualifies this stop, not every lower-priority
                // call for the same truck. Keep the winning route for dispatch.
                func reachable(_ cell: Int, _ id: String, at point: CGPoint? = nil) -> (Int, String)? {
                    let path = routes.route(to: point ?? field.center(cell), role: c.role, slot: k, crews: crews)
                    guard !path.isEmpty else { return nil }
                    planned = path
                    return (cell, id)
                }
                switch c.role {
                case .kaiju, .ufo, .shuttle, .ambulance: continue
                case .fire:
                    let home = !routes.depot.isNull && !crews.contains { $0.air == nil && $0.role == .fire && $0.deployed && $0.route.isEmpty }
                    func plan(_ fire: FireCluster) -> (FireCluster, [CityPathGraph.Edge])? { guard !field.islands.contains(fire.plotID) else { return nil }
                        // The apron is already a clear berth. Work from there if a hose can reach.
                        if field.inHoseRange(c.position(1), fire.point) { return home ? (fire, []) : nil }
                        let path = routes.route(to: fire.point, role: .fire, slot: k, crews: crews)
                        guard let stop = path.last, field.inHoseRange(stop.end, fire.point) else { return nil }
                        return (fire, path) }
                    guard let (fire, path) = fires.cityFirst({ free($0.id) ? plan($0) : nil })
                        ?? fires.cityFirst({ free($0.id) ? nil : plan($0) }) else { continue }
                    call = (fire.id, fire.plotID); planned = path; fireTarget = fire.cell
                case .tow:
                    call = wrecks.keys.sorted().cityFirst { cell in
                        guard let wreck = wrecks[cell], wreck.tow < 0, free(cell) else { return nil }
                        return reachable(cell, wreck.id)
                    }
                case .golem:
                    // The titan needs wide streets. A site it cannot reach must not keep it from the next one.
                    let origin = c.position(1)
                    call = golemTarget(from: origin).flatMap { next in
                        planned = golemRoute(from: origin, to: next.point)
                        if planned?.isEmpty == false { return (next.cell, next.plot) }
                        if closedToGuardian?.origin != origin || closedToGuardian?.clearance != field.clearanceRevision {
                            closedToGuardian = (origin, field.clearanceRevision, []) }
                        closedToGuardian?.plots.insert(next.plot)
                        return nil }
                case .utility:
                    call = utilityCalls.cityFirst { id in
                        guard safeToRepair(id), let center = field.bounds[id]?.cityCenter, let i = field.index(center) else { return nil }
                        // Stage near the whole recovery site. Choosing the first victim
                        // by storage order can send every bearer across the block twice.
                        if let ord = field.ordinal[id] {
                            var sum = CGPoint.zero, count: CGFloat = 0
                            for b in motion.remains where b.plot == ord && b.target < 0 {
                                sum.x += CGFloat(b.p.x); sum.y += CGFloat(b.p.y); count += 1
                            }
                            if count > 0 {
                                let center = CGPoint(x: sum.x / count, y: sum.y / count)
                                if let pickup = field.index(center), let call = reachable(pickup, id, at: center) { return call }
                            }
                        }
                        return reachable(task(id, from: c.position(1)) ?? i, id) }
                case .military:
                    // A returning convoy must reload before taking another call; initial patrols start supplied.
                    if !c.route.isEmpty && now - c.since < 20 { continue }
                    if let t = thermal, !crews.contains(where: { $0.air == nil && $0.thermal != nil }), let i = field.index(t.center) {
                        let path = routes.route(to: t.center, role: c.role, slot: k, breach: t.breach, crews: crews)
                        if !path.isEmpty { engaging = true; planned = path; call = (i, t.plot); break } }
                    if containments.isEmpty { continue }
                    // Two patrols open new lines. The depot's relief truck can take
                    // over an established cordon when its original squad withdraws.
                    let relief = crews[..<k].count(where: { $0.role == .military && $0.air == nil }) >= 2
                    var candidates: [(priority: Int, id: String, cell: Int)] = []
                    for (id, zone) in containments {
                        guard zone.strength > 0, !relief || !zone.blueprint.isEmpty, !field.islands.contains(id),
                              let status = phase(id), status != .cleared || wallWork(id) else { continue }
                        let rank = status == .spreading ? 0 : status == .holding ? 1 : 2
                        guard let r = field.bounds[id], let i = field.index(r.cityCenter), free(i) else { continue }
                        candidates.append((rank, id, i))
                    }
                    candidates.sort { ($0.priority, $0.id) < ($1.priority, $1.id) }
                    call = candidates.cityFirst { reachable($0.cell, $0.id) } }
                guard let (i, id) = call else { continue }
                var path = planned ?? golemRoute(from: c.position(1), to: field.center(i))
                guard !path.isEmpty || fireTarget != nil else { continue }
                // Reserve the actual curb cut, not each vehicle’s private berth.
                if c.role.isVehicle, let first = path.first {
                    if crews.contains(where: { $0.air == nil && $0.role.isVehicle && $0.phase == .rolling &&
                        ($0.edge == 0 || $0.position(1).cityDistance(first.start) < 3) }) { continue }
                    if c.position(1) != first.start { path = CityPathGraph.Edge.rounded([.init(c.position(1), first.start, reversing: false)] + path) }
                }
                // A failed route or occupied apron must not reserve the incident indefinitely.
                if engaging, let t = thermal { c.thermal = .init(x: t.center.x, y: t.center.y, z: 8) }
                c.mission.assign(i)
                (c.target, c.plot, c.since) = (fireTarget ?? i, id, now)
                if path.isEmpty { c.route = []; c.phase = .onScene }
                else { c.approach(path, nearby: false) }
            } else if !c.deployed { if c.phase == .returning && motion.awaitingBoarding(c.slot) { continue }
                if c.route.isEmpty { c.phase = .idle } else {
                    let prior = c
                    Locomotion.step(&c, at: now, motion: motion, field: field)
                    if c.role == .golem {
                        let p = c.position(1), held = prior.position(1).cityDistance(p) < 0.001, stride = c.body.desired * Float(WorldClock.dt)
                        guardianBlocked = held ? guardianBlocked + WorldClock.dt : 0
                        if held { c.clearing = .disc(.init(x: p.x + CGFloat(stride.x), y: p.y + CGFloat(stride.y)), CityScale.titanRadius + Locomotion.giantClearance) }
                        // The walk is long. Shuttles can finish the job first, and a closed street can end it.
                        if c.phase == .rolling, guardianBlocked >= KaijuPatrol.breath || clock.step.isMultiple(of: 16) && !needsGuardian(c.plot, c.target) {
                            guardianBlocked = 0; redirect(&c, now) } }
                    if let hull = c.groundHull(1) {
                        // Reject distant positions before loading controller/route data
                        // or testing the oriented hull. Street rosters can be very large.
                        let extent = (hull.style.length + hull.style.width) / 2 + 0.02
                        func blocks(_ bodies: [Locomotion.Body], zombies: Bool? = nil) -> Bool {
                            for j in bodies.indices {
                                let p = bodies[j].p, radius = bodies[j].kind.trait.radius
                                let limit = extent + 2 * CGFloat(radius)
                                guard abs(CGFloat(p.x) - hull.center.x) <= limit, abs(CGFloat(p.y) - hull.center.y) <= limit,
                                      bodies[j].surface == .ground, !bodies[j].winching,
                                      zombies.map({ $0 == (bodies[j].kind == .zombie && bodies[j].vitality > 0) }) != false else { continue }
                                if hull.push(p, radius: radius - 0.002) != p { return true }
                            }
                            return false }
                        if blocks(motion.table.active) || blocks(motion.table.street) {
                            // A live pack can occupy its own cordon's shoulder indefinitely. Hold the
                            // line from the clear approach instead of driving over them or waiting
                            // for the outbreak to end. The truck must retrace only the edges it drove.
                            let blockedDock = c.phase == .rolling && c.role == .military && c.thermal == nil
                                && c.route[c.edge...].dropLast().allSatisfy { $0.curvature != 0 } // the last stretch, or the bend into it
                                && (c.edge == prior.edge + 1 || c.lane.curvature != 0)
                            let people = blocks(motion.table.street) || blocks(motion.table.active, zombies: false)
                            c = prior
                            if people { c.clearing = .hull(hull) }
                            if blockedDock, let stand = c.groundHull(1), routes.permitsStop(stand),
                               blocks(motion.table.active, zombies: true) {
                                c.clearing = nil
                                c.route.removeSubrange((c.edge + 1)...); c.edge = c.route.count; c.prevS = c.s
                                c.phase = .onScene; c.since = now; c.syncBody() }
                        } } }
                if c.phase == .idle, c.role.isVehicle { c.lane = c.berth; c.s = 0; c.prevS = 0; c.syncBody() }
                if c.role == .tow && c.phase == .idle { wrecks[c.goal] = nil } }
            else {
                c.phase = .working
                let i = c.goal, age = now - c.since
                switch c.role {
                case .kaiju, .ufo, .shuttle, .ambulance: continue
                case .fire:
                    let station = c.position(1)
                    func reachable(_ fire: FireCluster) -> Bool { !field.islands.contains(fire.plotID) && field.inHoseRange(station, fire.point) }
                    if let fire = fires.first(where: { $0.id == i && reachable($0) }) ?? fires.first(where: reachable) {
                        (c.target, c.plot) = (fire.cell, fire.plotID)
                    } else if age >= 4, !crews.contains(where: {
                        $0.role == .fire && $0.air == nil && $0.goal == i && $0.phase == .rolling
                    }) { c.depart(now) }
                case .tow:
                    // Let the engine clear the hitch before taking the same route home.
                    if age >= 8 && field.fire[i] == 0 && !crews.contains(where: {
                        $0.role == .fire && $0.air == nil && $0.phase != .idle && $0.position(1).cityDistance(c.position(1)) < 7 }) {
                        wrecks[i]?.tow = Int8(k); field.depositRubble(i, 0); field.water[i] = 153; field.activate(i); c.depart(now) }
                case .golem:
                    c.prevS = c.s
                    if c.s < c.lane.length { Locomotion.step(&c, at: now, motion: motion, field: field) }
                    else { let end = c.lane.end, position = c.position(1)
                        // Finish the survey with the same hand already at the lot.
                        // Replanning here reset the kneeling clock every field step.
                        if plots[c.plot]?.life == .swept, let bounds = field.bounds[c.plot], bounds.cityDistance(to: position) <= CityScale.titanReach {
                            if let cell = task(c.plot, from: position) {
                                if position.cityDistance(field.center(cell)) <= CityScale.titanReach + 3 { c.target = cell; break }
                            } else { break }
                        }
                        if let next = golemTarget(from: end) {
                            let distance = end.cityDistance(next.point)
                            if distance > CityScale.titanReach + 3 {
                                let lanes = golemRoute(from: position, to: next.point)
                                if let stop = lanes.last?.end, stop.cityDistance(position) >= 0.03 {
                                    (c.plot, c.target) = (next.plot, next.cell)
                                    c.approach(c.route + lanes, nearby: false, from: c.route.count); break
                                } }
                            if position.cityDistance(next.point) <= CityScale.titanReach + 3 {
                                (c.plot, c.target) = (next.plot, next.cell); break
                            } }
                        if let road = c.route.last?.end, road != end { c.route.append(.init(road, end, reversing: false)) }
                        updateUtility(c.plot); c.depart(now) }
                case .utility:
                    let id = c.plot
                    if c.onTask == nil && motion.bodies.contains(where: { $0.slot == k && $0.aim != nil }) { c.onTask = now }
                    if let zone = containments[id], zone.strength == 0, wallWork(id) {
                        if !zone.recovered, let next = utilityCalls.first, containments[next]?.recovered == true { c.depart(now) }; break }
                    if motion.hasCargo(c.slot) && age < 30 || age < Crew.loadWindow && c.reserve > 0 && safeToRepair(id) && motion.needsHaul(field.ordinal[id]!) { break }
                    let healing = plots[id].map { $0.life == .occupied && $0.buildings.contains { $0.integrity < 1 } } == true
                    if age >= (healing ? 18 : 12) || !healing && !incidents.contains(id) && now - (c.onTask ?? now) >= 3 || !safeToRepair(id) {
                        c.depart(now); utilityCalls.removeAll { $0 == id }
                        incidents.remove(id); stalled.remove(id); updateUtility(id)
                    } else if field.rubble[c.target] == 0 && field.blight[c.target] == 0 && field.infection[c.target] == 0
                                && (plots[id]?.allocated != true || field.moss[c.target] == 0)
                                || motion.utilityStance(c.target, from: c.position(1), field: field) == nil {
                        let origin = motion.bodies.first { $0.slot == k }.map { CGPoint(x: CGFloat($0.p.x), y: CGFloat($0.p.y)) } ?? c.lane.end
                        c.target = task(id, from: origin) ?? field.bounds[id].flatMap { field.index($0.cityCenter) } ?? i }
                    if plots[id]?.repairing != c.deployed { plots[id]?.repairing = c.deployed; revise(id) }
                case .military where c.thermal != nil:
                    // The beast can turn to a new facade during the drive. Keep
                    // the berth only while it still satisfies the dispatch envelope.
                    guard thermal?.center != c.thermal?.cityFoot else { break }
                    guard let t = thermal, c.role.thermalStandoff.contains(c.position(1).cityDistance(t.center)),
                          let cell = field.index(t.center) else { c.depart(now); continue }
                    c.mission.assign(cell)
                    (c.target, c.plot) = (cell, t.plot)
                    c.thermal = .init(x: t.center.x, y: t.center.y, z: 8)
                case .military:
                    let spent = c.reserve == 0 && !motion.bodies.contains { $0.slot == k && $0.hp > 0 && ($0.kind == .heavy || $0.kind == .hazmat) }
                    if (spent || (containments[c.plot]?.strength ?? 0) == 0 || phase(c.plot) == .cleared && !wallWork(c.plot)) && !loading(&c, now) { c.depart(now) } } } } }
    private mutating func reclaim() {
        if clock.step.isMultiple(of: 12) {
            for (id, plot) in plots where plot.soot > 0 || plot.wear != nil {
                let target = UInt8(((plot.wear ?? 0) * 255).rounded()), soot = plot.soot
                let crew = soot > 0 && crews.contains { c in
                    guard c.deployed, c.plot == id, let rect = field.bounds[id] else { return false }
                    if c.role == .golem { return rect.insetBy(dx: -3, dy: -3).contains(c.position(1)) }
                    return c.role == .utility && motion.bodies.contains { $0.slot == c.slot && $0.kind == .worker && $0.surface == .ground && $0.hp > 0 && rect.contains(CGPoint(city: $0.p)) } }
                if crew { plots[id]?.soot = max(2, soot) - 2 }
                else if soot < target { plots[id]?.soot = soot + min(2, target - soot) } } }
        guard !succession.isEmpty else { return }
        let k = max(0, clock.step - 1) % succession.count, goal = succession[k], r = field.plotRects[k+1], inner = r.cityInset(field.cell)
        for i in field.cells(in: r) where Int(field.plot[i]) == k + 1 { let moss = field.moss[i], char = field.scorch[i]
            if char < goal.y { field.scorch[i] = char + min(16, goal.y - char) }
            let delta = Int(goal.x) * (255 - Int(field.scorch[i])) / 255 - Int(moss)
            if delta != 0 { var grows = !inner.contains(field.center(i))
                if !grows && delta > 0 { field.neighbors(i) { if field.moss[$0] > moss { grows = true } } }
                if delta < 0 || grows && field.fire[i] == 0 { field.moss[i] = UInt8(Int(moss) + delta.clamped(to: -16...16)) } }
            if field.flags[i] & WorldField.building == 0, field.moss[i] >> 1 > field.fuel[i] { field.fuel[i] = field.moss[i] >> 1 } } }
    mutating func settleSnow() {
        let a = sky.atmosphere, floor = Float(CityPalette.snowFloor(dayOfYear: a.dayOfYear)), air = Float(a.tempC)
        snowSeeded = true
        snowRoofSums = [Float](repeating: 0, count: field.plotSnow.count)
        snowRoofCounts = [Int](repeating: 0, count: field.plotSnow.count)
        guard floor > 0 else { return }
        var landCover = 0.0, landCells = 0
        for i in field.flags.indices where field.flags[i] & WorldField.riverWater == 0 {
            let t = field.columnTemperature(i, air: air)
            field.snow[i] = LogByte.encode(t > 0 ? 0 : floor * Curve.ss(1, -3, t))
            let water = UInt8(clamping: Int(120 * Curve.ss(0, 4, t)))
            field.water[i] = max(field.water[i], water)
            let ord = Int(field.plot[i])
            if field.flags[i] & WorldField.building == 0 {
                landCover += Double(field.snowCover(i)); landCells += 1
            }
            if ord > 0 {
                snowRoofSums[ord] += field.snowCover(i); snowRoofCounts[ord] += 1 }
            if ord > 0, water > 0 { field.meltSteam[ord] += Float(water) / 120 * 0.01 }
        }
        // The very first, possibly paused frame needs the same cover as the ground field.
        sky.atmosphere.snowCover = landCover / Double(max(1, landCells))
        sky.atmosphere.grade = sky.atmosphere.surfaceGrade
        publishSnowRoofs()
        field.snowEpoch &+= 1
    }
    private mutating func publishSnowRoofs() {
        for ord in 1..<field.plotSnow.count {
            let n = snowRoofCounts[ord]
            field.plotSnow[ord] = n == 0 ? 0 : UInt8(clamping: Int((15 * snowRoofSums[ord] / Float(n)).rounded()))
            snowRoofSums[ord] = 0; snowRoofCounts[ord] = 0
        } }
    mutating func stepSnow() {
        let a = sky.atmosphere, floor = Float(CityPalette.snowFloor(dayOfYear: a.dayOfYear))
        guard floor > 0 || a.precip > 0 || a.snowCover > 0 || a.wetness > 0 || snowChanged else { return }
        let step = clock.step, rowEpoch = (step - 1) & 3, epoch = (step - 1) >> 2
        let air = Float(a.tempC), liquid = Float(a.liquid), frozen = Float(a.frozen)
        let rainOnly = floor == 0 && frozen == 0, flood = 2 * Curve.phi(max(0, liquid - 1))
        for row in stride(from: rowEpoch, to: field.h, by: 4) { for col in 0..<field.w {
            let i = row * field.w + col, flags = field.flags[i]
            guard flags & WorldField.riverWater == 0 else { continue }
            @inline(__always) func dither(_ value: Float) -> UInt8 { WorldField.dither(value, column: col, row: row, epoch: epoch) }
            let old = field.snow[i], water = field.water[i], ord = Int(field.plot[i])
            // No snow input or inventory: retain rain, flood, blood and steam,
            // but don't round-trip a zero depth through log/exponential dithering.
            let bare = rainOnly && old == 0
            let h = bare && air >= 25 && ord == 0 ? 0 : field.columnHeat(i)
            let t = air + 16 * h + (field.fire[i] == 0 ? 0 : 6 * Curve.lg(LogByte.decode(field.fire[i]) / 8))
            var melt: Float = 0, burial: Float = 0, cover: Float = 0
            if !bare {
                let s = LogByte.decode(old), precip = 0.06 * frozen * (1 - Curve.ss(0, 4, t))
                let settle = max(0, floor - s) * Curve.ss(1, -3, t) / 600
                melt = min(s, 0.012 * max(0, t) + 0.03 * liquid * s / (s + 1))
                let road = flags & WorldField.road != 0
                let depth = max(0, s + precip + settle - melt) * (road ? 0.99445985 : 1)
                let next = dither(LogByte.encoded(depth))
                if next != old {
                    field.snow[i] = next
                    let factor: Float = road ? 12 : 16
                    if Int(factor * Curve.psi(s / 1.5)) != Int(factor * field.snowCover(i)) { snowChanged = true } }
                if next > 0 { cover = field.snowCover(i) }
                if field.blood[i] > 0 { burial = 4 * max(0, LogByte.encoded(s + precip) - Float(old)) }
            }
            if !field.isActive(i) {
                let evaporation = (1.5 + 3 * Curve.ss(5, 25, t)) * (1 - 0.75 * Curve.ss(0.5, -0.5, t))
                let meltRing: Float = floor > 0 ? 120 * Curve.ss(0, 4, t) * Curve.ss(0.05, 0.30, h) : 0
                let value = dither(max(meltRing, Float(water) + melt * 9 + liquid * 6 - evaporation))
                if value != water {
                    field.water[i] = value
                    if water / 16 != value / 16, field.snow[i] > 0 { snowChanged = true } }
                if flags & WorldField.lowGround != 0, field.waterLevel[i] > 0 || flood > 0.5 {
                    let level = dither(max(0, Float(field.waterLevel[i]) + flood - 0.5))
                    if level != field.waterLevel[i] { field.waterLevel[i] = level } }
            }
            let blood = field.blood[i]
            if blood > 0 {
                let remaining = dither(max(0, Float(blood) - 3 * liquid - burial))
                if remaining != blood {
                    field.blood[i] = remaining } }
            if field.spores[i] > 0 {
                field.spores[i] = dither(max(0, Float(field.spores[i]) - 2 * liquid - 1.2 * frozen)) }
            if flags & WorldField.building == 0 { snowTotals.x += Double(cover); snowTotals.y += 1 }
            if ord > 0 { snowRoofSums[ord] += cover; snowRoofCounts[ord] += 1 }
            if flags & WorldField.walkable != 0 { snowTotals.z += Double(field.water[i]); snowTotals.w += 1 }
            if ord > 0 {
                field.meltSteam[ord] += melt * h + liquid * Curve.ss(20, 35, t)
                if floor > 0 { field.meltSteam[ord] += 0.002 * h * Curve.ss(0, 6, t) } }
        } }
        if rowEpoch == 3 {
            sky.atmosphere.snowCover = snowTotals.x / max(1, snowTotals.y)
            sky.atmosphere.wetness = snowTotals.z / max(1, snowTotals.w * 255)
            snowTotals = .zero
            for ord in field.meltSteam.indices { field.meltSteam[ord] *= 0.5 }
            if step.isMultiple(of: 8) { publishSnowRoofs() }
            if step.isMultiple(of: 16), snowChanged { field.snowEpoch &+= 1; snowChanged = false }
        } }
    private mutating func burn() { var rng = SplitMix64(state: seed ^ UInt64(clock.step))
        let liquid = sky.atmosphere.liquid
        // Only a live fire radiates. Hot telemetry alone must not leave a permanent active fringe.
        let radiating = field.active.contains { field.fire[Int($0)] > 0 }
        if radiating { for k in field.active.indices { let i = Int(field.active[k])
            if field.fire[i] > 0 || field.heat[i] > 160 {
                WorldField.visitNeighbors(i, width: field.w, count: field.w * field.h) { field.activate($0) } } } }
        burnSparks.removeAll(keepingCapacity: true); burnEmbers.removeAll(keepingCapacity: true); burnHeat.removeAll(keepingCapacity: true)
        var keep = 0; let fade = clock.step.isMultiple(of: 12) ? 1 : 0
        let rain = Curve.ss(0.0, 1.0, liquid), dry = Int((5 - 3.5 * rain).rounded()), wet = Int((9 * liquid).rounded())
        let washBlood = clock.step.isMultiple(of: 6)
        for k in field.active.indices { let i = Int(field.active[k]), old = Int(field.fire[i]), ordinal = Int(field.plot[i])
            let ambient = ordinal == 0 || succession.isEmpty ? 0 : Int(succession[ordinal - 1].z)
            var sum = 0, count = 0, peak = 0, burning = false
            if radiating { field.neighbors(i) { j in
                let h = Int(field.heat[j])
                sum += h; count += 1; peak = max(peak, h); burning = burning || field.fire[j] > 0 } }
            let priorWater = Int(field.water[i]), damp = max(priorWater, Int(field.waterLevel[i]))
            let evaporation = dry + (old > 0 ? Int(field.heat[i]) >> 3 : 0)
            let water = max(0, priorWater + (old > 0 || burning ? wet : 0) - evaporation)
            if priorWater != water {
                field.water[i] = UInt8(clamping: water) }
            if washBlood, field.blood[i] > 0, damp > 0 {
                field.blood[i] -= min(field.blood[i], 3) }
            var fire = 0
            if old > 0 { let fuel = max(0, Int(field.fuel[i]) - max(1, (old + 25) / 50))
                if field.moss[i] > 0 { field.moss[i] = UInt8(clamping: Int(field.moss[i]) - old / 8) }
                field.fuel[i] = UInt8(fuel)
                if fuel > 0, max(damp, water) < 77 { fire = min(255, max(0, old + 13 - Int(Double(damp) * (1 + 2 * liquid) / 25))) }
                if i == sustained { fire = damp > 0 ? 166 : 255; field.fuel[i] = 180 }
                if fire == 0 {
                    anchors[i] = nil; sources[i] = nil
                    if let id = hotBreaches.removeValue(forKey: i), let n = plots[id.plotID]?.buildings[id.slot].breaches.count {
                        for k in 0..<n { plots[id.plotID]?.buildings[id.slot].breaches[k].burn = 0 }
                        revise(id.plotID) } }
                if let id = field.buildings[i] { damage(id, by: 0.004 * Float(fire) / 255) }
            } else if burning, sum * 100 > 55 * 255 * count, field.fuel[i] > 25, max(damp, water) < 51, rng.next() & 3 == 0 { burnSparks.append(i) }
            field.setFire(i, UInt8(fire))
            if fire > 0 {
                let oldChar = Float(field.burnt[i]), increment = (255 - oldChar) * Curve.psi(Float(fire) / 3200)
                field.burnt[i] = UInt8((oldChar + increment).rounded())
            } else if field.burnt[i] > 0 {
                let g = 0.25 + 0.75 * Float(field.moss[i]) / 255
                let decay = 0.0015 * Float(WorldClock.dt) * Float(field.burnt[i]) * g
                if rng.unitFloat() < decay { field.burnt[i] -= 1 } }
            if field.gouge[i] > 0, field.flags[i] & WorldField.road == 0 {
                let g = 0.25 + 0.75 * Float(field.moss[i]) / 255, value = LogByte.decode(field.gouge[i])
                let decay = 32 * 0.002 * Float(WorldClock.dt) * value * g / (1 + value)
                if rng.unitFloat() < decay { field.setGouge(i, field.gouge[i] - 1) } }
            if fire > 200 && wind != .zero && rng.next() & 31 == 0 { burnEmbers.append(i) }
            let target = radiating ? min(255, max(Int(Double(peak) * (0.8 - 0.4 * rain)), fire + ambient)) : ambient
            let h = Int(field.heat[i]), next = UInt8(h + (target - h).clamped(to: -32...64))
            if next != h { burnHeat.append((i, next)) }
            let before = field.scorch[i], after = UInt8(max(fire * 4 / 5, Int(before) - fade))
            if before != after { field.scorch[i] = after }
            if fire > 0 || water > 0 || after > 0 || next != ambient || burning || field.blood[i] > 0 ||
                field.burnt[i] > 0 || field.gouge[i] > 0 && field.flags[i] & WorldField.road == 0 {
                if keep != k { field.active[keep] = Int32(i) }; keep += 1
            } else { field.activeBits[i >> 6] &= ~(1 << (i & 63)) } }
        if keep != field.active.count { field.active.removeLast(field.active.count - keep) }
        for (i, h) in burnHeat { field.heat[i] = h }
        for k in burnSparks.indices { ignite(burnSparks[k], strength: 38) }
        for k in burnEmbers.indices { let i = burnEmbers[k], a = anchors[i], p = a?.cityFoot ?? field.center(i), d = wind * Float(3 + rng.next() % 6)
            lob(i, at: p, z: (a?.z ?? field.plotZ[Int(field.plot[i])]) + 0.5, to: CGPoint(x: p.x + CGFloat(d.x), y: p.y + CGFloat(d.y)), mass: 38, target: .scatter) }
        if radiating || !fires.isEmpty { cluster() } }
    private mutating func cluster() { let previous = fires
        fires = []
        // The spark list is consumed. Reuse its buffer as the BFS queue; every
        // bit set here is cleared by the traversal, including isolated cells.
        for raw in field.active where field.fire[Int(raw)] > 0 {
            let i = Int(raw); burningBits[i >> 6] |= 1 << (i & 63) }
        func take(_ i: Int) -> Bool {
            let word = i >> 6, mask = UInt64(1) << (i & 63)
            guard burningBits[word] & mask != 0 else { return false }
            burningBits[word] &= ~mask; return true }
        for raw in field.active { let start = Int(raw)
            guard take(start) else { continue }
            burnSparks.removeAll(keepingCapacity: true); burnSparks.append(start)
            var peak = start, total = 0, cursor = 0
            while cursor < burnSparks.count { let i = burnSparks[cursor]
                cursor += 1; total += Int(field.fire[i])
                if field.fire[i] > field.fire[peak] { peak = i }
                field.neighbors(i) { if field.plot[$0] == field.plot[start], take($0) { burnSparks.append($0) } } }
            let a = anchors[peak], ordinal = Int(field.plot[peak]), point = a.map { CGPoint(x: $0.x, y: $0.y) } ?? field.center(peak)
            let plot = sources[start] ?? sources[peak] ?? (ordinal == 0 ? "" : field.plotIDs[ordinal - 1])
            fires.append(.init(id: start, cell: peak, point: point, z: a?.z ?? field.plotZ[ordinal], plotID: plot,
                               intensity: Double(field.fire[peak]) / 255, mass: Double(total) / 255)) }
        fires.sort { $0.mass == $1.mass ? $0.id < $1.id : $0.mass > $1.mass }
        fireMass = fires.reduce(0.0) { $0 + $1.mass }
        for f in previous where !fires.contains(where: { $0.id == f.id }) { log.append(.extinguished(Int32(f.id))) }
        for f in fires where !previous.contains(where: { $0.id == f.id }) { log.append(.ignite(Int32(f.id))) } } }
final class CityWorldSimulation {
    typealias Director = CityWorldDirector
    typealias ByPlot<T> = [String: T]
    nonisolated static let exitPuffDuration = 1.45, arrivalDuration = 2.4
    private enum Cue { case gentleExit(String), hazardExit(String), arrival(String) }
    /// Who of the crowd stands in the way of cars. Their drivers see it at the next tick.
    func watch(_ road: RoadNews) { guard worldState != nil else { return }; func points(_ a: [SIMD2<Float>]) -> [CGPoint] { a.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) } }
        (worldState.motion.people, worldState.motion.honks) = (points(road.stops), points(road.honks)) }
    private var presentation: [(Cue, Date)] = []
    private var pendingCrashes: [Crash] = []
    private(set) var ferryHorn: Date?
    private(set) var campfireStokes: [Int: Date] = [:]
    private(set) var titanWinkUntil: Date?
    private(set) var nextWorldBoundary: Date?
    private(set) var stages: ByPlot<Int> = [:]
    private(set) var vitals = ClusterVitals()
    private(set) var mood = ClusterMood.calm
    private(set) var cpuPending: [PendingJob] = []
    private(set) var campground = LaborLedger.Camps()
    private var campCenters: [CGPoint] = []
    private var emptyCampCount: Int?
    private var streetScratch: [Locomotion.Body] = []
    private var leisure = LeisureRoster()
    private struct LeisureRoster {
        private var source: [String] = [], available: [String] = [], errands: [String] = []
        private var campers = Set<String>(), drivers = Set<String>()
        mutating func residents(_ ids: [String], campers: Set<String>, errands: Set<String>, drivers: Set<String>) -> [String] {
            if campers.isEmpty && errands.isEmpty && drivers.isEmpty { return ids }
            // One ordered result. The ledger clears and refills errands each tick;
            // keep its keys, not its storage, so the producer can refill in place.
            if source == ids, self.campers == campers, self.drivers == drivers,
               self.errands.count == errands.count, self.errands.allSatisfy(errands.contains) { return available }
            source = ids; self.campers = campers; self.drivers = drivers
            self.errands.removeAll(keepingCapacity: true)
            self.errands.append(contentsOf: errands)
            available = ids.filter { !campers.contains($0) && !errands.contains($0) && !drivers.contains($0) }
            return available
        }
    }
    private func reconcileCamps(_ roster: inout LaborLedger.Camps, _ plots: [CityPlot], _ date: Date) {
        // Empty groups stay empty until a release. Packing groups still need their
        // normal date updates even after the last active member has left.
        let labor = crewLedger.labor
        if emptyCampCount == campCenters.count && !labor.hadReleases { return }
        roster.reconcile(plots, sites: sites, camps: campCenters, date: date, labor: labor)
        emptyCampCount = campCenters.indices.allSatisfy { roster.tents($0).isEmpty } ? campCenters.count : nil
    }
    private var ufoVisit: Date?
    private var burner: Date?
    private var wakeSignal = Director.EasedSignal<Double>(from: 0, to: 0, start: .distantPast)
    private(set) var recentEvents: [StampedWorldEvent] = [] {
        didSet {
            guard recentEvents.count != oldValue.count || recentEvents.last != oldValue.last else { return }
            terminalSigns.removeAll(keepingCapacity: true)
            for stamp in recentEvents {
                guard let event = SiteState.terminal(stamp.event) else { continue }
                for id in event.sites { terminalSigns[id] = event.code }
            }
        }
    }
    private var terminalSigns: [String: SiteState.Code] = [:]
    private(set) var mythicEvents: [StampedWorldEvent] = []
    private(set) var eventSerial = 0
    private(set) var sites: ByPlot<SiteState.Observation> = [:]
    private var syncLinks: [WorldField.Conduit] = []
    private var relayOrders = [String: ErrandMarket.RelayOrder]()
    private(set) var crewLedger = CrewLedger()
    private(set) var vehicles = CityVehicleSystem()
    var worldState: WorldState!
    private var fieldLayout: UUID?
    private var takeoff: CityWildlife.Takeoff?
    var benchmarkInputs: ((inout WorldState, inout WorldInputs) -> Void)?
    var airOverride: Double?
    /// Set only in a God Box. The city of the real cluster has none, and then `wield` does nothing.
    var decree: CityDecree?
    private var commanded: CityDecree.Weather?, wrecksOrdered = 0
    private func syncPlans(_ state: inout WorldState, _ scape: CityScape, reconciled: Bool = false) {
        guard reconciled || state.structureRevision != planRevision || !deferredPlans.isEmpty ||
            state.motion.boxRange.count != scape.plots.count + 1 else { return }
        let changed = refreshPlans(scape, state, reconciled: reconciled)
        state.revisedSites.removeAll(keepingCapacity: true)
        guard !changed.isEmpty else { return }
        state.motion.configure(scape.plots, plans: buildingPlans, field: &state.field, changed: changed) }
    private var pressureChanged = true
    private var skySample: (queue: Double, date: Date)?
    private var salute: Director.KaijuSalute?
    private var lastRipple: Date?
    private var lure: Director.KaijuLure?
    private typealias Strike = (pose: KaijuPose, route: [CityPathGraph.Edge]?)
    private struct StrikeKey: Equatable, Sendable {
        let layout: UUID, plot: String?, showcase: Bool, clearance: Int, barriers: Int
    }
    private var displaying = false
    private typealias StrikeReply = OSAllocatedUnfairLock<(ready: Bool, selection: Strike?)>
    private var strikeJob: (key: StrikeKey, origin: Int?, reply: StrikeReply, task: Task<Void, Never>)?
    private var strikeCache: (key: StrikeKey, origin: Int?, selection: Strike?)? {
        didSet { if strikeCache == nil { cancelStrike() } }
    }
    func beginPresentation() { displaying = true }
    func endPresentation() { displaying = false; cancelStrike() }
    private func cancelStrike() { strikeJob?.task.cancel(); strikeJob = nil }
    private var leaseRoof: (layout: UUID, revision: Int, court: CGPoint, hover: CGFloat)?
    private var titanLoad = 0.0
    private var titanReason = "Resting over the Works Quarter"
    private var drift: (date: Date, distance: Double)?
    private var observedSignals = CityMythicSignals()
    private var incoming: ByPlot<Impact> = [:]
    private var evidence = DeviceEvidence()
    private var disconnected = false
    private struct Ingress { var observation: WorldObservation
        let date: Date, allocations: AllocationLedger, leases: CityLeaseLedger, identity: ClusterIdentity, fresh: Bool }
    let siteLedger: SiteLifecycleLedger
    private var ingress: Ingress?
    private var clusterID: String?
    private var telemetryCache: (GPUTelemetryFreshness, CityTelemetryDirectives)? {
        didSet { activityIndices = nil }
    }
    var previousObservation: WorldObservation? { ingress?.observation }
    private var identity: ClusterIdentity { ingress?.identity ?? ClusterIdentity() }
    private var roadWear: ByPlot<Wear> = [:]
    private var roadRevision = 0
    private var reclaimed = Set<String>()
    private var vacancies = Set<String>()
    private var queueLedger = QueueLedger.empty
    private var roadCache: (layout: UUID, revision: Int, rubble: WorldSpace.Closures, base: CityRoadCondition?, condition: CityRoadCondition?)?
    private var plans: ByPlot<[BuildingPlan]> = [:]
    private var buildingPlans: [BuildingID: BuildingPlan] = [:]
    private var planBlocked = Set<String>()
    private var planInputs: ByPlot<PlanInput> = [:]
    private var deferredPlans: ByPlot<[BuildingPlan]> = [:]
    private var planRevision = Int.min
    private var roomsDirty = false
    private var crewFreshness: GPUTelemetryFreshness?
    private var crewPending: [PendingJob] = []
    private var festivalPlots: ByPlot<Double> = [:]
    private var sitePoses: ByPlot<SitePose> = [:]
    private var poseLayout: UUID?
    private var poseRuins: ByPlot<RuinTier> = [:]
    private var civicIDs: [String] = []
    private var ownIDs: [String] = []
    private var activityPlots: [ActivitySite] = [] {
        didSet { activityIndices = nil }
    }
    private var activityIndices: [Int]?
    private var ambulanceReasons = [CityMedicine.Ambulance.Phase: String]()
    private typealias ActivitySite = (plot: CityPlot, courier: Bool, starting: Bool)
    private struct PlanInput: Equatable { let bounds: CGRect, buildings: [BuildingSpec], district: CityDistrict, civic: CivicArchetype?
        let civicLandform: CivicLandform.Identity?
        let state: SiteState.BuildingUse, worksite: Bool, era: SiteState.Era, condition: BuildingPlan.Condition, cleared: Bool }
    init(defaults: UserDefaults? = nil) { siteLedger = .init(defaults: defaults) }
    func interruptObservations() {
        siteLedger.interrupt()
        (telemetryCache, evidence, disconnected) = (nil, .init(), true) }
    func beat(at date: Date) -> Double { worldState?.clock.beat(at: date) ?? WorldClock.dt + max(0, date.timeIntervalSince(ingress?.date ?? date)) }
    func cloudTravel(at date: Date) -> Double { drift.map { $0.distance + max(0, date.timeIntervalSince($0.date)) * CityWeatherFX.cloudDriftSpeed(wind: decree?.speed ?? mood.wind) } ?? 0 }
    private struct WalkKey: Equatable { let layout: UUID, inactive: [CGRect]
        init(_ p: CitySceneStaticPaths, _ c: CityRoadCondition?) { (layout, inactive) = (p.agentLayoutID, c?.inactivePropSurfaces ?? []) } }
    private struct WalkableWorld {
        let key: WalkKey, occupancy: WorldSpace.Statics, placement: CityPlacementPlan
        let system: CityAgentSystem, navigation: WorldNavigation
    }
    private var agentCache: WalkableWorld?
    private var fantasyCache: (key: WalkKey, layout: CityFantasyLayout)?
    func roadCondition(scape: CityScape, staticPaths p: CitySceneStaticPaths) -> CityRoadCondition? {
        let layout = p.agentLayoutID, old = roadCache.flatMap { $0.layout == layout ? $0 : nil }
        var rubble = worldState?.field.closures ?? .empty
        let base: CityRoadCondition?
        for (index, hospital) in (worldState?.medicine.hospitals ?? []).enumerated() where p.hospitalSites.indices.contains(index) {
            guard hospital.spillCount > 0 || hospital.ambulances.count > CityHospitalSite.baseBays else { continue }
            var closures = p.hospitalSites[index].spill.closures(throughCell: hospital.spillCount - 1).map(\.rect)
            for a in hospital.ambulances where a.bay >= CityHospitalSite.baseBays { closures.append(p.hospitalSites[index].stall(a.bay)) }
            if !closures.isEmpty { rubble = .init(footprints: rubble.footprints + closures) }
        }
        if let old, old.revision == roadRevision {
            if old.rubble == rubble { return old.condition }; base = old.base
        } else { base = CitySceneStaticPaths.roadCondition(scape, p.roadFrontages, roadWear, reclaimed, old?.base?.closures) }
        // A moving fire changes traversability, not asphalt, puddles or podiums.
        var result = base
        if !rubble.isEmpty {
            if result == nil { result = .init(paint: p.roadBatches, lamps: [:], asphalt: p.asphalt, closures: rubble) }
            else { result?.closures = .init(footprints: base!.closures.footprints + rubble.footprints) } }
        roadCache = (layout, roadRevision, rubble, base, result)
        return result }
    nonisolated private static func build(_ scape: CityScape, _ p: CitySceneStaticPaths, _ c: CityRoadCondition?,
                                          _ system: CityAgentSystem, navigation: WorldNavigation? = nil) -> WalkableWorld {
        let plan = p.placement.keepingIntactProps(c, scape: scape)
        system.updateBenches(plan)
        return .init(key: .init(p, c), occupancy: p.occupancy.keepingIntactProps(c), placement: plan, system: system,
                     navigation: navigation ?? WorldNavigation(survey: p.pathGraph)) }
    nonisolated static func makeAgentSystem(scape: CityScape, staticPaths p: CitySceneStaticPaths) -> CityAgentSystem {
        .init(scape: scape, graph: p.pathGraph, placement: p.placement, campgrounds: p.campgrounds.map(\.center)) }
    func installAgentSystem(_ system: CityAgentSystem, for p: CitySceneStaticPaths, scape: CityScape) {
        agentCache = Self.build(scape, p, roadCondition(scape: scape, staticPaths: p), system) }
    private func walking(_ scape: CityScape, _ p: CitySceneStaticPaths, _ roads: CityRoadCondition?) -> WalkableWorld {
        let key = WalkKey(p, roads)
        if agentCache?.key != key {
            let same = agentCache?.key.layout == key.layout ? agentCache : nil
            let system = same?.system ?? Self.makeAgentSystem(scape: scape, staticPaths: p)
            (agentCache, fantasyCache) = (Self.build(scape, p, roads, system, navigation: same?.navigation), nil) }
        let world = agentCache!, live = fieldLayout == key.layout
        if world.navigation.update(roads?.closures ?? .empty, state: live ? worldState : nil) {
            world.system.receiveNavigation(world.navigation.graph)
            if live { worldState.field.pathGraph = world.navigation.graph }
            fantasyCache = nil
        }
        return world }
    func agentSystem(scape: CityScape, staticPaths p: CitySceneStaticPaths) -> CityAgentSystem { walking(scape, p, roadCondition(scape: scape, staticPaths: p)).system }
    func fantasyLayout(scape: CityScape, staticPaths p: CitySceneStaticPaths) -> CityFantasyLayout {
        let roads = roadCondition(scape: scape, staticPaths: p), world = walking(scape, p, roads)
        if let c = fantasyCache, c.key == world.key { return c.layout }
        let layout = CityFantasyLayout.make(scape: scape, staticPaths: p, graph: world.navigation.graph, occupancy: world.occupancy, roadCondition: roads)
        fantasyCache = (world.key, layout)
        return layout }
    func triggerFerryHorn(at date: Date) { if ferryHorn != date { ferryHorn = date } }
    func triggerCampfireStoke(index: Int, at date: Date) { guard index >= 0, campfireStokes[index] != date else { return }
        campfireStokes = campfireStokes.filter { $0.value + CityCampgroundState.stokeDuration > date }
        campfireStokes[index] = date }
    nonisolated static func eventProgress(since start: Date?, duration: TimeInterval, at date: Date) -> Double? { start.map(date.timeIntervalSince).flatMap { $0 >= 0 && $0 < duration ? $0 / duration : nil } }
    func triggerKaijuRoar(at date: Date) {
        if salute.map({ $0.start < date }) ?? true { salute = .init(start: date, reasonText: "Saluting a visitor") } }
    func triggerUFOInvestigate(at date: Date) { if ufoVisit != date { ufoVisit = date } }
    func triggerBalloonBurner(at date: Date) { if burner != date { burner = date } }
    func triggerTitanWink(at date: Date) { if titanWinkUntil != date.addingTimeInterval(3.5) { titanWinkUntil = date.addingTimeInterval(3.5) } }
    func triggerCorgiJoy(plotID: String, at date: Date) { agentCache?.system.reactToActivityCorgi(plotID: plotID, at: date) }
    func telemetryDirectives(scape: CityScape, telemetry: GPUTelemetrySnapshot, date: Date) -> CityTelemetryDirectives {
        let freshness = telemetry.freshness(at: date)
        if let (f, cues) = telemetryCache, f == freshness, cues.nextLeaseExpiry.map({ date < $0 }) != false { return cues }
        let cues = CityTelemetryDirectives.make(scape: scape, mood: mood, telemetry: telemetry, date: date, observation: previousObservation,
            identity: identity, stalledPlotIDs: evidence.stalledPlotIDs, leases: ingress?.leases ?? .empty, queueLedger: queueLedger)
        telemetryCache = (freshness, cues)
        return cues }
    func reconcile(scape: CityScape, date: Date, reduceMotion: Bool, identity: ClusterIdentity = .init(), telemetry: GPUTelemetrySnapshot = .empty, pending: [PendingJob] = [], cpuPending: [PendingJob] = []) {
        var snapshot = ClusterSnapshot(generatedAt: date, nodes: [], pending: pending, cpuPending: cpuPending), seen = Set<String>()
        for b in scape.blocks where seen.insert(b.node.name).inserted { if b.node.kind == .cpu { snapshot.cpuNodes.append(b.node) } else { snapshot.nodes.append(b.node) } }
        reconcile(scape: scape, date: date, reduceMotion: reduceMotion, identity: identity, observation: .init(snapshot: snapshot, telemetry: telemetry)) }
    func reconcile(scape: CityScape, date: Date, reduceMotion still: Bool, identity: ClusterIdentity = .init(), observation next: WorldObservation, clusterID source: String = "fixture") {
        if let clusterID, clusterID != source {
            interruptObservations()
            (ingress, vehicles, crewLedger, agentCache, strikeCache) = (nil, .init(), .init(), nil, nil)
            (recentEvents, mythicEvents, incoming, presentation, pendingCrashes) = ([], [], [:], [], [])
            (worldState, fieldLayout, roadCache, campground) = (nil, nil, nil, .init())
            emptyCampCount = nil; streetScratch = []; leisure = .init() }
        clusterID = source; pressureChanged = true; prune(date)
        crewLedger.labor.open(scape)
        let previous = previousObservation, old = previous?.snapshot, snap = next.snapshot, telemetry = next.telemetry, fresh = telemetry.freshness(at: date)
        if snap.generatedAt != old?.generatedAt || snap.queue10m != old?.queue10m ||
            (snap.queue10m == nil && snap.pending != old?.pending) { skySample = (SiteState.queue(snap), date) }
        if !next.crashes.isEmpty, next.crashes != previous?.crashes || old?.generatedAt != snap.generatedAt { pendingCrashes += next.crashes }
        let same = previous.map(next.hasSameContent) ?? false, boundary = nextWorldBoundary.map { $0 <= date } ?? false
        let leases = if same, !boundary, let ingress { ingress.leases } else { CityLeaseLedger(observation: next, allocations: scape.allocations, at: date) }
        let priorQueue = queueLedger, queue = same && priorQueue.nextBoundary.map({ date < $0 }) != false ? priorQueue : QueueLedger(snapshot: snap, scape: scape, date: date)
        queueLedger = queue; disconnected = false
        let nodes = old?.nodes != snap.nodes || old?.cpuNodes != snap.cpuNodes, queues = old?.pending != snap.pending || old?.cpuPending != snap.cpuPending
        let sensor = previous?.telemetry != telemetry, owner = ingress?.identity != identity
        let moodChanged = owner || ingress?.fresh != (fresh == .fresh)
        let state = ClusterState.build(scape: scape, observation: next, identity: identity, lifecycle: siteLedger,
            clusterID: source, date: date, tier: worldState?.sky.tier ?? .calm, previous: evidence,
            leases: leases, queue: queue, world: worldState?.plots ?? [:], fresh: fresh, layoutChanged: nodes)
        let live = state.sites, removed = state.reclaimed, empty = state.vacancies
        syncLinks = state.links
        relayOrders.removeAll(keepingCapacity: true)
        func order(_ before: String, _ after: String) {
            guard let from = scape.allocations.primaryPlotID(for: before) else { return }
            relayOrders[from] = .init(predecessor: before, successor: after, destinationPlot: scape.allocations.primaryPlotID(for: after))
        }
        for job in [snap.pending, snap.cpuPending].joined() {
            for edge in DependencyEdge.parse(job.dependency) where edge.kind != .singleton { order(edge.jobID, job.id) }
        }
        for lease in snap.leases ?? [] { if let before = lease.jobID, let after = lease.successorJobID { order(before, after) } }
        let health = observedSignals.ruinTiers != state.signals.ruinTiers
        let inventory = state.roads != roadWear || removed != reclaimed || empty != vacancies, rebuild = nodes || inventory || health
        if state.roads != roadWear || removed != reclaimed { roadRevision &+= 1 }
        (sites, roadWear, reclaimed, vacancies) = (live, state.roads, removed, empty)
        (observedSignals, evidence, lure, telemetryCache) = (state.signals, state.evidence, state.signals.thermal, (fresh, state.telemetry))
        if same, queue == priorQueue, !moodChanged, !boundary, !inventory, !health {
            if snap.generatedAt != old?.generatedAt { ingress?.observation = next }
            return }
        if nodes || owner { ownIDs = state.ownIDs }
        if nodes || queues {
            if vitals != state.vitals { vitals = state.vitals }
            if queues {
                cpuPending = queue.cpu.map(\.job)
                crewPending = queue.gpu.map(\.job) + cpuPending
            }
            if nodes { (civicIDs, stages) = (state.civicIDs, state.stages) }
            reconcileTitan(snap, scape, date) }
        if nodes || sensor || moodChanged {
            let m = state.mood
            if drift == nil || mood.wind != m.wind { drift = (date, cloudTravel(at: date)) }
            if mood != m { mood = m } }
        let events = ClusterWorldEvent.diff(previous: previous, current: next, identity: identity,
            at: date, previousAt: ingress?.date, previousAllocations: ingress?.allocations, currentAllocations: scape.allocations, previousLeases: ingress?.leases, currentLeases: leases)
        let origins = vehicles.promoteQueuedCars(for: events, scape: scape, at: date, reduceMotion: still)
        if queues || owner || queue != priorQueue { vehicles.setQueue(queue.gpu, own: identity, at: date, reduceMotion: still) }
        let prior = ingress?.allocations, exits = events.isEmpty ? [:] : apply(events, scape, date)
        if nodes || health || !origins.isEmpty || !exits.isEmpty {
            if still { vehicles.settle(pickup: false) }
            if let prior { for id in prior.sites.keys where scape.allocations.sites[id] == nil { vehicles.removePlot(id) } }
            for plot in scape.plots { let id = plot.id
                vehicles.reconcile(plot: plot, previous: prior?.curbJobs(at: id) ?? [], current: scape.allocations.curbJobs(at: id),
                    queuedOrigins: origins[id] ?? [:], endedJobs: exits[id] ?? [], date: date, animate: prior != nil && !still) } }
        let nextDate = [leases.nextBoundary(after: date), queue.nextBoundary].compactMap { $0 }.min()
        if nextWorldBoundary != nextDate { nextWorldBoundary = nextDate }
        ingress = .init(observation: next, date: date, allocations: scape.allocations, leases: leases, identity: identity, fresh: fresh == .fresh)
        if rebuild { poseLayout = nil }
        let cues = state.telemetry
        var dependencies = Set<String>()
        for cue in cues.queue.values where cue.kind == .dependency { dependencies.formUnion(cue.targetPlotIDs) }
        activityPlots = scape.plots.compactMap { plot in let id = plot.id, courier = dependencies.contains(id), starting = plot.hasStartingJob
            return courier || starting || cues[id]?.isStalled == true || live[id]?.era == .kickoff || live[id]?.occupancy == .allocated ? (plot, courier, starting) : nil }
        if nodes || inventory { festivalPlots = live.reduce(into: [:]) {
            if $1.value.era == .citadel && !removed.contains($1.key) && !empty.contains($1.key) { $0[$1.key] = 1 } } }
        if rebuild || queues || owner || sensor || crewFreshness != fresh {
            rooms(scape, rebuild, cues, fresh, commuteAt: still ? nil : date) } }
    private func refreshPlans(_ scape: CityScape, _ world: WorldState?, reconciled: Bool = false) -> Set<UInt16> {
        let cold = world.map { $0.motion.boxRange.count != scape.plots.count + 1 } ?? false, revision = world?.structureRevision ?? Int.min
        let scan = reconciled || cold || revision != planRevision
        var changed = Set<UInt16>()
        func install(_ id: String, _ next: [BuildingPlan], _ ordinal: UInt16?) { let old = plans[id] ?? []
            for plan in old { buildingPlans[plan.id] = nil }
            for plan in next { buildingPlans[plan.id] = plan }
            plans[id] = next
            activityIndices = nil
            if let ordinal, cold || !old.elementsEqual(next, by: { $0.id == $1.id && $0.solids == $1.solids }) { changed.insert(ordinal) }
            roomsDirty = true; strikeCache = nil; leaseRoof = nil }
        func apply(_ id: String, _ next: [BuildingPlan], _ ordinal: UInt16?) {
            let old = plans[id] ?? [], topologyChanged = old.first?.civicTopology != next.first?.civicTopology
            if !topologyChanged, let world, world.motion.hasPedestrians {
                let growth = next.flatMap { plan in plan.solids.filter { box in
                    !(old.first { $0.id == plan.id }?.solids.contains { prior in
                        prior.minX <= box.minX && prior.maxX >= box.maxX && prior.minY <= box.minY && prior.maxY >= box.maxY
                            && prior.minZ <= box.minZ && prior.maxZ >= box.maxZ
                    } ?? false) } }
                if !growth.isEmpty && !world.motion.canBuild(growth) { deferredPlans[id] = next; return } }
            deferredPlans[id] = nil
            install(id, next, ordinal) }
        if scan {
            planRevision = revision
            if reconciled || cold { for id in planInputs.keys where scape.allocations.sites[id] == nil {
                install(id, [], nil); planInputs[id] = nil; deferredPlans[id] = nil; plans[id] = nil } }
            for p in scape.plots where reconciled || cold || world?.revisedSites.contains(p.id) != false {
                let id = p.id, ordinal = world?.field.ordinal[id], site = world?.plots[id], pose = sitePoses[id]
                let deckZ = p.isCivic ? ordinal.flatMap { world?.field.plotZ[Int($0)] } ?? pose?.deckZ : nil
                let crashed = p.isCivic && (world.flatMap { w in ordinal.flatMap { w.isles.slot($0) }.map { w.isles.wreck[$0] > 0.5 } } ?? pose.map { $0.wreck > 0.5 } ?? (p.mode == .unknown || p.mode == .closed))
                let court = world?.court.flatMap { $0.plotID == id ? $0.footprint : nil }, decay = sites[id]?.surfaceWear ?? 0
                let condition = site?.condition(deckZ: deckZ, crashed: crashed, court: court, wear: decay)
                    ?? .init(ruin: observedSignals.ruinTiers[id], decay: decay, deckZ: deckZ, crashed: crashed, court: court)
                let input = PlanInput(bounds: p.footprint, buildings: p.buildings, district: CityAtlasLayout.kind(for: p.node),
                    civic: p.isCivic ? p.civicArchetype : nil, civicLandform: p.isCivic ? p.civicLandform.identity : nil,
                    state: SiteState.buildingUse(p), worksite: p.hasStartingJob,
                    era: sites[id]?.era ?? .idle, condition: condition,
                    cleared: site?.life == .surveyed || (!p.isCivic && (decay.footingsOnly || (vacancies.contains(id) && condition.progress == nil && world?.craters[id] == nil))))
                if cold, let ordinal { changed.insert(ordinal) }
                guard planInputs[id] != input else { continue }
                planInputs[id] = input
                let next = input.cleared ? [] : BuildingPlan.plans(for: p, ruin: condition.ruin, reusing: plans[id] ?? [], condition: condition, era: input.era)
                apply(id, next, ordinal) } }
        for id in deferredPlans.keys.sorted() { if let next = deferredPlans[id] { apply(id, next, world?.field.ordinal[id]) } }
        return changed }
    private func rooms(_ scape: CityScape, _ rebuild: Bool, _ cues: CityTelemetryDirectives, _ fresh: GPUTelemetryFreshness, commuteAt date: Date? = nil) {
        if rebuild, worldState == nil { _ = refreshPlans(scape, nil, reconciled: true) }
        var blocked = Set(observedSignals.ruinTiers.keys)
        if let worldState { for (id, plot) in worldState.plots where plot.life != .occupied && plot.life != .vacant { blocked.insert(id) } }
        guard roomsDirty || pressureChanged || fresh != crewFreshness || blocked != planBlocked else { return }
        if rebuild || blocked != planBlocked { strikeCache = nil }
        (crewFreshness, planBlocked, roomsDirty) = (fresh, blocked, false)
        crewLedger.reconcile(scape: scape, plans: plans, pending: crewPending, identity: identity, telemetry: cues, commuteAt: date, blockedPlots: blocked)
    }
    private func apply(_ events: some Collection<ClusterWorldEvent>, _ scape: CityScape, _ date: Date) -> ByPlot<Set<String>> {
        var exits: ByPlot<Set<String>> = [:]
        func mark(_ ids: [String], _ job: ClusterJob, _ cue: ((String) -> Cue)?) {
            for id in ids {
                exits[id, default: []].insert(job.id)
                if let cue, let site = scape.allocations.sites[id], site.mode != .unknown { presentation.append((cue(id), date)) } } }
        func finish(_ job: ClusterJob, _ ids: [String], own: Bool, violent: Bool) {
            // Allocation endpoints are per host. Keep the whole device footprint, but drop just one meteor.
            guard let id = ids.first, let allocations = ingress?.allocations.byJobID[job.id],
                  sites[id]?.health == nil, scape.allocations.sites[id]?.mode != .unknown, !queueLedger.fortified(id),
                  let block = scape.blocks.first(where: { $0.plotIDs.contains(id) }),
                  !block.facts.jobs.contains(where: { $0.holdsAllocation && $0.id != job.id }) else { return }
            let released = allocations.flatMap(\.plotIDs)
            incoming[id] = .init(job: job.id, grand: own || (job.requestedGPUCount ?? released.count) >= 2,
                handoff: !violent && released.contains(where: queueLedger.hasHandoffCandidate),
                siblings: released.filter { $0 != id }, violent: violent) }
        for (index, event) in events.enumerated() { let stamp = StampedWorldEvent(event: event, date: date)
            if index >= events.count - 32 { recentEvents.append(stamp) }
            if event.inMythicMemory { mythicEvents.append(stamp) }
            switch event {
            case let .jobStarted(_, ids, _, _):
                for id in ids { if incoming[id]?.handoff == false { incoming[id] = nil }
                    presentation.append((.arrival(id), date)) }
            case let .jobCompleted(job, ids, confirmed, own, _):
                crewLedger.noteTerminal(job.id, "COMPLETED")
                mark(ids, job, Cue.gentleExit)
                if confirmed { finish(job, ids, own: own, violent: false) }
            case let .jobFailedOrCancelled(job, ids, state):
                crewLedger.noteTerminal(job.id, state)
                let violent = CityBlockPower.isIncident(state)
                if violent { crewLedger.noteFailure(date) }
                mark(ids, job, violent ? Cue.hazardExit : Cue.gentleExit)
                if violent { finish(job, ids, own: false, violent: true) }
            case let .departedUnknown(job, ids):
                crewLedger.noteTerminal(job.id, job.state)
                mark(ids, job, nil)
            default: break } }
        eventSerial += events.count
        if recentEvents.count > 32 { recentEvents.removeFirst(recentEvents.count - 32) }
        if mythicEvents.count > 48 { mythicEvents.removeFirst(mythicEvents.count - 48) }
        return exits }
    private func prune(_ date: Date) {
        func trim(_ list: inout [StampedWorldEvent], _ limit: Double) {
            let cutoff = date - limit
            if let first = list.first, first.date < cutoff { list.removeAll { $0.date < cutoff } } }
        trim(&mythicEvents, CityMythicSignals.memory)
        trim(&recentEvents, 30)
        if let titanWinkUntil, date >= titanWinkUntil { self.titanWinkUntil = nil } }
    static let titanWakeEase = 1.6
    var titanWakeTarget: Double { wakeSignal.to }
    func titanWake(at date: Date) -> Double { wakeSignal.sample(at: date, over: Self.titanWakeEase) }
    nonisolated static func titanWakeTarget(cpuFraction: Double) -> Double { Curve.ss(0.5, 0.8, cpuFraction) }
    private func reconcileTitan(_ snapshot: ClusterSnapshot, _ scape: CityScape, _ date: Date) {
        let totals = snapshot.cpuCoreTotals.flatMap { $0.total > 0 ? $0 : nil }
        let cpu = max(totals.map { min(1, max(0, Double($0.allocated) / Double($0.total))) } ?? 0, scape.plots.lazy.filter(\.isCivic).map { p in
            p.facts.scheduledFill
        }.max() ?? 0)
        let target = Self.titanWakeTarget(cpuFraction: cpu), reason = totals.map { "Guarding \($0.allocated)/\($0.total) CPU cores" } ?? "Resting over the CPU valley"
        (titanLoad, titanReason) = (cpu, reason + (cpuPending.isEmpty ? "" : " · \(cpuPending.count) CPU jobs queued"))
        if target != titanWakeTarget { wakeSignal = .init(from: wakeSignal.sample(at: date, over: Self.titanWakeEase), to: target, start: date) } }
    private func strike(_ paths: CitySceneStaticPaths, _ plots: [CityPlot], _ id: String?, _ showcase: Bool,
                        state: WorldState) -> (pose: KaijuPose, route: [CityPathGraph.Edge]?)? {
        guard id != nil || showcase else { cancelStrike(); return nil }
        let field = state.field, start = state.kaijuPosition, origin = showcase ? nil : field.index(start)
        let key = StrikeKey(layout: paths.agentLayoutID, plot: id, showcase: showcase,
                            clearance: field.clearanceRevision, barriers: field.barrierRevision)
        if let job = strikeJob, job.key == key {
            let result = job.reply.withLock { $0 }
            guard result.ready else { return nil }
            strikeJob = nil
            strikeCache = (key, job.origin, result.selection)
        }
        if let c = strikeCache, c.key == key {
            if showcase || c.selection == nil && c.origin == origin { return c.selection }
            if var selection = c.selection, let first = selection.route?.first {
                if start == first.start { return selection }
                // The patrol can advance while planning. Join its new foot to
                // the validated approach only when the swept connector is clear.
                if displaying, start.cityDistance(first.start) <= field.cell,
                   state.motion.kaijuWalkable(from: start, to: first.start, field: field) {
                    selection.route?.insert(.init(start, first.start, reversing: false), at: 0)
                    return selection
                }
            }
        }
        cancelStrike()
        let scene = StrikeScene(groundWorldBounds: paths.groundWorldBounds, occupancy: paths.occupancy,
                                plans: plans, buildingPlans: buildingPlans, planBlocked: planBlocked)
        if displaying {
            // The planner returns a value. Only the simulation owner may
            // accept it, after checking the layout and route revision again.
            let reply = StrikeReply(initialState: (false, nil))
            let task = Task.detached(priority: .utility) {
                let answer = scene.select(plots, id, showcase, state)
                reply.withLock { $0 = (true, answer) }
            }
            strikeJob = (key, origin, reply, task)
            return nil
        }
        // Deterministic offline replays have no presentation run loop.
        let selection = scene.select(plots, id, showcase, state)
        strikeCache = (key, origin, selection)
        return selection
    }
    private struct StrikeScene: Sendable {
        let groundWorldBounds: CGRect, occupancy: WorldSpace.Statics
        let plans: ByPlot<[BuildingPlan]>, buildingPlans: [BuildingID: BuildingPlan], planBlocked: Set<String>
        func select(_ plots: [CityPlot], _ id: String?, _ showcase: Bool, _ state: WorldState) -> Strike? {
        let field = state.field, start = state.kaijuPosition
        let pose: KaijuPose?
        var route: [CityPathGraph.Edge]?
        var component: [CGFloat]?
        func reaches(_ base: CGPoint, _ budget: CGFloat) -> CGFloat? {
            // A live response is a journey, not a photo shoot. A nearby wall
            // can be on the far side of a parking row or an entire canyon.
            let speed = CGFloat(Locomotion.Kind.kaiju.trait.vmax)
            if !showcase && start.cityDistance(base) >= budget * speed { return nil }
            // A failed A* exhausts the starting component. Reuse it for the
            // next aperture, but always sweep the exact off-centre final edge.
            if let component, let goal = field.index(base), !component[goal].isFinite {
                guard let source = field.index(start), field.walkerNeighbors(of: goal, radius: CityScale.kaijuRadius, where: { i in
                    component[i].isFinite && state.motion.kaijuWalkable(from: i == source ? start : field.center(i), to: base, field: field)
                }) else { return nil }
            }
            let path = showcase ? state.kaijuStagePath(to: base) : state.kaijuPath(from: start, to: base) { distances, goal in
                // The failed goal used the proposed foot instead of its cell
                // centre. Don't cache a partition if the centre opens a path.
                guard component == nil, let source = field.index(start),
                      !field.walkerNeighbors(of: goal, radius: CityScale.kaijuRadius, where: { i in
                    distances[i].isFinite && state.motion.kaijuWalkable(from: i == source ? start : field.center(i), to: field.center(goal), field: field)
                }) else { return }
                component = distances
            }
            guard path.last?.end == base else { return nil }
            let seconds = showcase ? 0 : path.reduce(CGFloat.zero) { $0 + $1.length } / speed
            guard seconds < budget else { return nil }
            route = path
            return seconds
        }
        if showcase {
            // Ground responders use the same paved standoff planner as dispatch.
            // Prefer an answerable shot; a genuinely isolated threat can still be staged.
            let military = Crew.groundFleet.firstIndex(of: .military)
            func response(_ base: CGPoint, _ aim: CGPoint) -> Bool {
                guard let military, let depot = field.routes else { return false }
                return !depot.route(to: base, role: .military, slot: military, breach: aim).isEmpty
            }
            var chosen: (pose: KaijuPose, groundResponse: Bool)?
            if let id {
                chosen = vantage(plots, id, field, dry: true, response: response, reachable: reaches)
                if chosen?.groundResponse != true {
                    let dryRoute = route
                    if let wet = vantage(plots, id, field, dry: false, response: response, reachable: reaches),
                       chosen == nil || wet.groundResponse { chosen = wet }
                    else { route = dryRoute }
                }
                pose = chosen?.pose
            } else {
                pose = vantage(plots, nil, field, dry: true, response: response, reachable: reaches)?.pose
            }
        } else {
            pose = vantage(plots, id, field, dry: false, reachable: reaches)?.pose
        }
        return pose.map { (pose: $0, route: route) } }
        private func vantage(_ plots: [CityPlot], _ id: String?, _ field: WorldField,
                         dry: Bool, response: ((CGPoint, CGPoint) -> Bool)? = nil,
                         reachable: (CGPoint, CGFloat) -> CGFloat?) -> (pose: KaijuPose, groundResponse: Bool)? {
        if let id, plans[id]?.isEmpty != false || planBlocked.contains(id) { return nil }
        let solid: Set<WorldSpace.Statics.Tag> = [.building, .shop, .terrain, .bridge, .campground]
        // Live attacks can plant their feet on an open apron. Only the dry
        // presentation reserves the whole parcel, including empty lawns.
        let blockers = WorldSpace.Statics.TagTable(dry ? solid.union([.plot]) : solid)
        var best: KaijuPose?, score = (1, 1, 1, CGFloat.infinity)
        // A camera broadside uses the windowed fronts. A thermal lure can draw the
        // beast around a packed district to the solid rear wall of the same hall.
        let fronts = [8, 9, 7, 6, 5, 12, 11, 13, 14, 15]
        let rears: [(yaw: Int, east: Bool)] = [(2, true), (3, false), (3, true), (1, true), (0, true),
                                               (4, false), (5, false), (6, false), (1, false), (2, false)]
        for rank in 0..<(fronts.count + (id == nil ? 0 : rears.count)) {
            if Task.isCancelled { return nil }
            let rear = rank >= fronts.count
            let (yaw, east) = rear ? rears[rank - fronts.count] : (fronts[rank], fronts[rank] < 10)
            let cost = CGFloat(rank) * 0.75, heading: CGFloat = east ? -1 : 1
            if (0, 0, 0, cost) >= score { break }
            let a = CityVoxelStack.heading(angleStep: yaw), forward = CGVector(dx: cos(a), dy: sin(a))
            var sample = KaijuPose(x: 0, y: 0, heading: heading, bob: 0, stride: 0, liveliness: 0, target: CGPoint.zero.cityShift(forward, 1))
            let ready = KaijuRig(sample, still: true)
            sample.skyBeam = 1
            let loaded = KaijuRig(sample, still: true), (left, right) = loaded.strikeLegs
            let extent = ready.strikeFootprint.union(loaded.strikeFootprint)
            let jaw = loaded.mouth, muzzleZ = CGFloat(jaw.z), height = loaded.geometry.world.maxZ
            // The beam starts at the jaws, not at the hips. Measure the range from the loaded
            // muzzle so it lands a few units in front of the wall: never behind the target, and
            // never a whole street short of it.
            let reach = CGFloat(jaw.x) * forward.dx + CGFloat(jaw.y) * forward.dy
            for p in plots where !p.isCivic && (id == nil || p.id == id) && !planBlocked.contains(p.id) {
                for plan in plans[p.id] ?? [] where plan.operational {
                    guard let m = plan.pavilion, let roof = plan.roofSockets.first?.anchor.z else { continue }
                    let z = min(CityScale.world(m.height - 5), (roof - CityScale.plotSlabHeight) * 0.78)
                    let level = CityScale.texels(z) + CityScale.plotSlabHeightTexels, hitZ = CityScale.world(level)
                    guard z > 2, let tier = m.tiers.first(where: { $0.span.z >= level }),
                          let hall = tier.halls.last(where: { $0.bottom <= level && level <= $0.span.z && (east || $0.span.x == tier.span.x) }) else { continue }
                    let wall = hall.shape.wall(east).0, openings = east ? hall.side : hall.front
                    guard let last = openings.last else { continue }
                    let row = plan.apertures[last].position.z, bounds = plan.physicalBounds.footprint
                    // The renderer's opening inventory is the facade authority.
                    // Use each bay of its upper row, not arbitrary wall fractions.
                    for i in openings.reversed() {
                        let opening = plan.apertures[i]
                        guard opening.position.z == row else { break }
                        let aperture = opening.anchor.cityFoot, inset = CityScale.world(1)
                        let target = if rear {
                            // Follow the bay to the near wall, not through the
                            // whole building to the window on the far side.
                            east ? CGPoint(x: aperture.x - CityScale.world(wall.w + 2), y: aperture.y)
                                 : CGPoint(x: aperture.x, y: aperture.y - CityScale.world(wall.d + 2))
                        } else {
                            east ? CGPoint(x: min(aperture.x - inset, bounds.maxX.nextDown), y: aperture.y)
                                 : CGPoint(x: aperture.x, y: min(aperture.y - inset, bounds.maxY.nextDown))
                        }
                        guard bounds.contains(target), rear || !dry || target.cityDistance(aperture) < CityScale.world(2) else { continue }
                        let lane = CGFloat(wall.along(opening.position, side: east)) / CGFloat(max(1, east ? wall.d : wall.w))
                        // A showcase favors a close-up over a distant broadside. Keep the
                        // long shots available when every close stance is occluded.
                        for gap: CGFloat in [4, 3, 5, 2, 6, 7, 8, 11, 15, 21, 28, 36, 45, 55] {
                            let band = dry && gap > 8 ? 1 : 0
                            let range = reach + gap
                            let grade = cost + abs(hitZ - 11) * 0.65 + abs(gap - 4) * 0.25 + abs(lane - 0.5) * 2
                            if (0, band, 0, grade) >= score { break }
                            let base = target.cityShift(forward, -range), body = extent.offsetBy(dx: base.x, dy: base.y)
                            guard groundWorldBounds.contains(body), occupancy.isClear(body, against: blockers),
                                  !dry || !occupancy.touchesWater(body, margin: 0),
                                  let index = field.index(base), field.clearance(index) >= CityScale.kaijuRadius else { continue }
                            let delta = IsoProjection.project(base.x, base.y), dx = delta.x - IsoProjection.ox, dy = delta.y - IsoProjection.oy
                            let legs = (left.offsetBy(dx: dx, dy: dy), right.offsetBy(dx: dx, dy: dy)), stand = body.cityBox(0, height)
                            let muzzle = CGPoint(x: base.x + CGFloat(jaw.x), y: base.y + CGFloat(jaw.y))
                            let from = IsoProjection.project(muzzle.x, muzzle.y, muzzleZ), hit = IsoProjection.project(target.x, target.y, hitZ)
                            let beam = CGRect.citySpan(target, muzzle).cityBox(min(muzzleZ, hitZ), max(muzzleZ, hitZ))
                            guard !buildingPlans.values.contains(where: { other in
                                let b = other.physicalBounds, screen = b.projectedBounds.cityInset(-2)
                                if b.footprint.intersects(body) { return true }
                                // Include the target's roof: a clear footprint alone doesn't make an open shot.
                                if CityWorldBox.isBehind(b, stand) != true, screen.intersects(legs.0) || screen.intersects(legs.1) { return true }
                                guard other.id != plan.id else { return false }
                                return b.maxZ >= beam.minZ && citySegmentIntersects(muzzle, target, b.footprint)
                                    || CityWorldBox.isBehind(b, beam) != true && citySegmentIntersects(from, hit, screen)
                            }) else { continue }
                            let misses = response?(base, target) == false ? 1 : 0
                            // Unprompted broadside shots must stay close; an explicit thermal
                            // preview can trade some framing for a real ground approach.
                            let rank = (id == nil ? 0 : misses, band, misses, grade)
                            if Task.isCancelled { return nil }
                            guard rank < score else { continue }
                            let sameBand = (rank.0, rank.1, rank.2) == (score.0, score.1, score.2)
                            guard let travel = reachable(base, sameBand ? score.3 - grade : .infinity) else { continue }
                            score = (rank.0, rank.1, rank.2, grade + travel)
                            best = .init(x: base.x, y: base.y, heading: heading, bob: 0,
                                stride: 0, liveliness: 0, target: target, strike: plan.id, targetZ: hitZ) }
                    } } } }
        return best.map { ($0, score.2 == 0) } }
    }
    private func leaseDestination(_ leases: CityLeaseLedger?, _ plots: [CityPlot], _ date: Date, _ visitor: Date?,
                                  layout: UUID, revision: Int) -> WorldState.UFOLease? {
        guard let lease = leases?.entries.values.lazy.filter({ entry in
            ["acquiring", "active", "expiring"].contains(entry.row.state?.lowercased() ?? "") &&
                entry.plotID != nil && entry.row.expiresAt.map { $0 > date } != false
        }).min(by: { ($0.warning(at: date) == nil ? 1 : 0, $0.row.id) < ($1.warning(at: date) == nil ? 1 : 0, $1.row.id) }),
            let plot = plots.first(where: { $0.id == lease.plotID }) else { return nil }
        let warning = lease.warning(at: date) != nil || lease.row.state?.lowercased() == "expiring"
        let state = warning ? "expiring" : lease.isAcquiring ? "acquiring" : "active"
        return beamDown(on: plot, plots, layout: layout, revision: revision, tint: warning ? .amber : .marigold,
                        reason: "Tractor beam · \(state) lease · \(plot.node.name)", boost: Self.eventProgress(since: visitor, duration: 4, at: date) != nil) }
    /// Where a saucer hangs over a plot: clear of every roof about its court.
    private func beamDown(on plot: CityPlot, _ plots: [CityPlot], layout: UUID, revision: Int, tint: CityWorldDirector.UFOBeamTint,
                          reason: String, boost: Bool) -> WorldState.UFOLease {
        let p = plot.leaseCourt, hover: CGFloat
        if let cached = leaseRoof, (cached.layout, cached.revision, cached.court) == (layout, revision, p) { hover = cached.hover }
        else {
            let hull = p.citySquare(4.1)
            var roof: CGFloat = 0
            for q in plots where q.footprint.intersects(hull) {
                for (slot, b) in q.buildings.enumerated() {
                    let box = CityVoxelBuildings.worldBounds(plot: q, building: b)
                    if box.footprint.intersects(hull) { roof = max(roof, box.maxZ) }
                    if let actual = buildingPlans[.init(plotID: q.id, slot: slot)]?.physicalBounds, actual.footprint.intersects(hull) { roof = max(roof, actual.maxZ) } } }
            hover = max(15, roof + 3.85); leaseRoof = (layout, revision, p, hover) }
        return .init(plotID: plot.id, court: p, hover: hover, tint: tint, reason: reason, boost: boost) }
    private func ripple(_ k: Director.KaijuPose, _ agents: CityAgentSystem, _ date: Date) {
        guard k.state == .roarSalute, let start = salute?.start, lastRipple != start else { return }
        lastRipple = start
        agents.react(near: .init(x: k.x, y: k.y), radius: 32, kind: .cheer, at: date) }
    // The same deck (not the hoist rider) owns both the work tick and the worker pose.
    private func buildEnvelopes(_ state: inout WorldState, _ policy: CityWorldPolicy) {
        guard !state.remodels.isEmpty, policy.scaffoldWorkersActive else { return }
        for (p, _, _) in activityPlots where state.remodels.contains(p.id) {
            guard let plot = state.plots[p.id], plot.life == .occupied, plot.allocated, !plot.locked,
                  let plan = plans[p.id]?.first(where: { $0.scaffold != nil }), let site = plan.scaffold else { continue }
            guard policy.permitsScaffoldWork(brownout: state.field.unpowered(p.id)) else { continue }
            let origin = CityVoxelBuildings.origin(plot: p, building: p.buildings[plan.id.slot])
            if !CityRenderer.scaffoldWorkerPlacements(for: site, origin: origin, lift: nil).isEmpty { state.work(p.id) } } }
    private func activities(_ masons: inout [CityActivityCitizen], _ world: WalkableWorld, _ d: CityWorldDirectives, _ policy: CityWorldPolicy, scape: CityScape, canyon: CanyonTerrain?, _ date: Date, _ still: Bool) -> [CityActivityCitizen] {
        typealias Art = CityRenderer
        typealias Buildings = CityVoxelBuildings
        var result: [CityActivityCitizen] = []
        let time = still ? 0 : d.world.beat, queue = d.telemetry.ledger
        var afloat = Set<String>()
        for boat in queue.moorings(canyon: canyon, time: time, identity: identity, avoidance: d.hazards.current) {
            afloat.insert(boat.entry.job.id)
            let p = boat.foot, foot = CityWorldAnchor(x: p.x - 0.32, y: p.y, z: p.z + 0.20)
            result.append(CityAgentSystem.stagedCitizen(boat.entry, at: foot, tangent: .init(dx: 1, dy: 0), afloat: true,
                own: identity.isOwn(boat.entry.job.user), date: date)) }
        let plan = world.placement, stop = world.system.queueStop
        let pitch = CGFloat(Locomotion.Kind.civilian.trait.radius) * 2
        let columns = max(1, Int(ceil(sqrt(Double(queue.entries.count)))))
        var shared = 0
        for entry in [queue.gpu, queue.cpu].joined() where !afloat.contains(entry.job.id) {
            let foot: CityWorldAnchor, tangent: CGVector
            if let id = entry.primaryPlotID, let front = plan.telemetryFrontages[id] {
                tangent = front.tangent
                let anchor = front.worker, slot = entry.position
                let shift = CGFloat((slot + 1) / 2) * pitch * (slot.isMultiple(of: 2) ? 1 : -1)
                foot = .init(x: anchor.x + shift * tangent.dx, y: anchor.y + shift * tangent.dy, z: anchor.z)
            } else {
                let x = stop.x + CGFloat(shared % columns - columns / 2) * pitch, y = stop.y + CGFloat(shared / columns) * pitch
                foot = .init(x: x, y: y, z: scape.groundZ(x: x, y: y)); tangent = .init(dx: 1, dy: 0)
                shared += 1
            }
            result.append(CityAgentSystem.stagedCitizen(entry, at: foot, tangent: tangent, afloat: false, own: identity.isOwn(entry.job.user), date: date))
        }
        // Rebuild in scape order when the sites, telemetry or installed plans change.
        // Reclamation, vacancies, life and power still vary within that interval.
        if activityIndices == nil {
            activityIndices = activityPlots.indices.filter { i in
                let (p, courier, _) = activityPlots[i]
                return courier || d.telemetry[p.id]?.isStalled == true ||
                    !p.isCivic && plans[p.id]?.contains(where: { $0.scaffold != nil }) == true
            }
        }
        for i in activityIndices! {
            let (p, courier, _) = activityPlots[i]
            guard !reclaimed.contains(p.id), !vacancies.contains(p.id) else { continue }
            let id = p.id, plot = d.world.plots[id]
            guard plot?.life == .occupied || plot?.life == .foundations else { continue }
            let stalled = d.telemetry[id]?.isStalled == true, progress = plot?.life == .foundations ? plot?.progress : nil
            if stalled || courier, let s = plan.telemetryFrontages[id], d.ruinTiers[id]?.dark != true {
                let v = s.tangent, heading = CityVehicleHeading(direction: v).angle, run = s.workerRun
                func append(_ role: AgentArchetype, _ a: CityWorldAnchor, _ shift: CGFloat, _ state: AgentState, _ turn: Int, _ emote: String, _ why: String) {
                    let xy = a.cityFoot.cityShift(v, shift)
                    let z = p.isCivic ? d.world.surfaceZ(ordinal: d.world.field.ordinal[id]!, at: xy) : a.z
                    let foot = CityWorldAnchor(x: xy.x, y: xy.y, z: z)
                    result.append(.init(id: "telemetry-\(id)-\(role.rawValue)", role: role, pose: .init(kind: .telemetry, foot: foot,
                        state: state, heading: .from(dx: v.dx, dy: v.dy), angle: (heading + turn) & 15, plotID: id, emote: "emote." + emote, reason: why, afloat: p.isCivic))) }
                if stalled { append(.worker, s.worker, courier ? -run : 0, .repair, 4, "question", "Repairing the stalled job") }
                if courier {
                    append(.courier, stalled ? s.stationaryCourier ?? s.worker : s.worker, stalled ? run : 0,
                           .wait, stalled ? 8 : 0, "dependency", "Checking on a job dependency") } }
            guard !p.isCivic else { continue }
            let working = plot?.locked != true && policy.permitsScaffoldWork(brownout: d.power.brownout(id))
            for building in plans[id] ?? [] { guard let s = building.scaffold else { continue }
                let slot = building.id.slot, b = p.buildings[slot]
                let origin = Buildings.origin(plot: p, building: b), lift = Art.scaffoldLift(for: s, origin: origin, time: time, reduceMotion: still, working: working)
                let apron = s.worldRect(origin: origin, s.deckX, 0, s.right + 4 - s.deckX, s.deckFront)
                for (i, w) in Art.scaffoldWorkerPlacements(for: s, origin: origin, lift: lift).enumerated() {
                    let worker = CityActivityCitizen(id: "scaffold-\(id)-\(slot)-\(i)", role: .worker, pose: .init(kind: .scaffold, foot: w.foot,
                        state: w.onLift ? .idle : .workRepair, angle: s.design.scaffoldFace.alongX ? 0 : 4, plotID: id, opacity: working ? (still ? progress ?? 1 : 1) : 0,
                        reason: w.onLift ? "Riding the site hoist" : "Working on the scaffold", footprint: apron, scaffoldLift: w.onLift ? lift : nil))
                    if plot?.renovating == true { if working { masons.append(worker) } } else { result.append(worker) } }
            } }
        return result }
    func frame(scape: CityScape, staticPaths p: CitySceneStaticPaths, date: Date, band: ZoomBand, lod: CrowdLOD? = nil, reduceMotion still: Bool,
        moodOverride override: ClusterMood? = nil, lightningFlashOverride flash: Double? = nil, gameFlash: [LightningStrike]? = nil,
        sample: CityPalette.Sample? = nil, fantasyShowcase show: CityFantasyShowcase? = nil, sky prepared: Director.Sky? = nil, demo: Bool = false) -> CityFrameState {
        prune(date)
        let time = beat(at: date), layout = p.agentLayoutID, telemetry = previousObservation?.telemetry ?? .empty
        func makeSky(_ m: ClusterMood) -> Director.Sky {
            worldSky(date: date, beat: time, mood: m, sample: sample ?? CityPalette.frame(date: date, demo: false).sample, showcase: show, reduceMotion: still) }
        var m = override ?? mood
        if let decree { m.wind = decree.speed }
        var sky = prepared ?? makeSky(m)
        let cues = telemetryDirectives(scape: scape, telemetry: telemetry, date: date), fresh = telemetry.freshness(at: date), ruins = sky.signals.ruinTiers
        if poseLayout != layout || poseRuins != ruins {
            (sitePoses, poseLayout, poseRuins) = (CanyonTerrain.sitePoses(plots: scape.plots, ruinTiers: ruins, terrain: p.canyon, reclaimed: reclaimed), layout, ruins)
            pressureChanged = true }
        let showcase = show == .kaijuBeam || show == .eldritch || previousObservation?.kaijuStrike == true
        let wake = still ? titanWakeTarget : titanWake(at: date), stamp = skySample?.date ?? ingress?.date ?? date
        let sitesLayout = fantasyLayout(scape: scape, staticPaths: p), crater = show == .meteor ? sitesLayout.sites.crater : nil
        if fieldLayout != layout {
            campCenters = p.campgrounds.map(\.center)
            let seed = (clusterID ?? "fixture").utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
            if worldState?.field.matches(scape, p) != true {
                var initial = WorldState(field: .init(scape: scape, paths: p), seed: seed, wardCenter: sitesLayout.wardCenter, census: crewLedger.labor)
                // Populate the static field from the already planned layout. The first telemetry tick only restamps deltas.
                initial.motion.configure(scape.plots, plans: buildingPlans, field: &initial.field)
                if let gate = scape.worksGate {
                    initial.motion.gatePiers = CityPlacementResolver.worksGatePiers(gate: gate).map { $0.cityInset(-0.31) } }
                initial.fixtures = .init(scape: scape, paths: p, plans: buildingPlans, field: &initial.field, seed: seed)
                initial.camps = campCenters; initial.activities = p.placement.activities
                if let oldSky = worldState?.sky { initial.sky = oldSky }
                initial.plots.reserveCapacity(scape.plots.count); worldState = initial
                worldState.advance(to: min(date, stamp) - WorldClock.dt) }
            (fieldLayout, pressureChanged) = (layout, true)
            worldState.field.pathGraph = agentCache!.navigation.graph }
        let drill = previousObservation?.islandDrill == true || show == .zombies || show == .eldritch
        // Time each fixed step, including its inputs and plan updates, separately from cold layout creation and other catch-up steps.
        var started: UInt64 = 0
        CityFrameProfiler.beginSteps()
        func advance(_ date: Date, presenting: Bool) -> CityFrameState? {
        let step = worldState.clock.step
        // Short gaps can still finish active site work; the presentation followers never replay the whole gap.
        let settle = !worldState.clock.isWake(at: date, after: 240) &&
            (pressureChanged || !worldState.changing.isEmpty || !worldState.containments.isEmpty || !worldState.remodels.isEmpty)
        worldState.advance(to: date, coalescingWake: !settle, inputs: { state, tick in
            if started != 0 { CityFrameProfiler.stop(.world, started) }; started = CityFrameProfiler.start()
            if started != 0 { if state.combatTiming == nil { state.combatTiming = .init() }; state.combatTiming?.reset() }
            if let sample = skySample, tick >= sample.date { skySample = nil; state.sky.queueTarget = sample.queue }
            // The copy has a sky of its own. Its queue is scenery, not a forecast.
            let previous = state.sky.tier
            if let decree {
                if decree.weather != commanded { state.sky.command(decree.weather ?? .sun) }
                commanded = decree.weather
                state.sky.queueTarget = decree.weather?.storm ?? 0
            }
            let dread = 0.6 * state.cthulhuRise + 0.4 * state.dread
            state.sky.advance(queue: state.sky.queueTarget, at: tick, dt: state.clock.tickDuration, demo: demo, dayFraction: demo ? sample?.t : nil,
                stormOverride: decree.map { $0.weather?.storm ?? 0 } ?? override.map { CityAtmosphere.storm(tier: $0.tier) }, airOverride: decree?.weather?.tempC ?? airOverride, dread: dread,
                fire: state.fireMass, wind: m.wind)
            if let decree { state.sky.atmosphere.wind = SIMD2<Double>(decree.wind) }
            // He stays with a building while it runs hot.
            if let hot = decree?.godzilla {
                if tick < hot.until { state.plots[hot.plotID]?.thermal = 1 } else { decree?.godzilla = nil }
            }
            if state.sky.tier != previous {
                drift = (tick, cloudTravel(at: tick))
                mood = mood.withWeatherTier(state.sky.tier)
                if override == nil {
                    m = mood
                    if let decree { m.wind = decree.speed }
                    if prepared == nil { sky = makeSky(m) } }
                _ = apply(CollectionOfOne(ClusterWorldEvent.weatherTierChanged(from: previous, to: state.sky.tier)), scape, tick) }
            if pressureChanged, tick >= stamp || state.plots.isEmpty { for (id, payload) in incoming { state.schedule(id, payload) }
                incoming.removeAll(keepingCapacity: true)
                state.prepareFleet(scape, sites: sites)
                state.field.configureConduits(syncLinks, sites: sites)
                state.field.growDistricts(scape.plots, sites: sites, paths: p)
                state.reconcile(scape.plots, sites, cues, sky.signals, decks: sitePoses, reclaimed: reclaimed)
                state.combatTiming?.mark(.reconcile); syncPlans(&state, scape, reconciled: true); state.combatTiming?.mark(.configure)
                pressureChanged = skySample != nil }
            state.advanceFleet(crewLedger, agents: agentCache?.system, closures: roadCache?.condition?.closures ?? state.field.closures)
            let reserved = max(queueLedger.highwaySlots, vehicles.reservedHighwaySlots)
            state.fleet?.stageOverflow(p.placement.queueAnchors.dropFirst(reserved))
            buildEnvelopes(&state, sky.policy)
            let t = state.clock.simTime, light = flash ?? CityWeatherFX.lightningFlash(time: t, rate: state.sky.atmosphere.strikeRate, reduceMotion: still)
            let accept = tick >= stamp || show != nil, proposed = show == nil || showcase ? sky.signals.thermal : nil
            // First publish the traffic hulls for this layout. Otherwise a cold
            // start certifies a shortcut through a not-yet-indexed garage.
            let lure = accept && !showcase ? state.thermalOrder(state.clock.step > 1 ? proposed : nil) : proposed
            let staged = accept && (showcase || lure?.plotID != state.kaijuStrike?.strike?.plotID) ? strike(p, scape.plots, lure?.plotID, showcase, state: state) : nil
            if staged == nil, accept, let id = decree?.godzilla?.plotID, state.isKaijuShut(from: id) || strikeCache.map({ $0.key.plot == id && $0.selection == nil }) == true { redirectGodzilla(scape, state) }
            state.urgeKaiju(decree?.godzilla != nil)
            let pose = state.stepKaiju(toward: staged?.pose, approach: staged?.route, lure: lure, showcase: showcase,
                applySignals: accept, salute: salute, date: tick, still: still, flash: light)
            state.latch(pose: pose, plots: scape.plots, showcase: showcase ? .kaijuBeam : show, crater: crater,
                abyss: sitesLayout.abyssEdge, drill: drill, applySignals: accept)
            state.omens(sky, sitesLayout, show, applySignals: accept, cold: step == 0 && state.clock.step == 1 && show == nil)
            let lease = accept ? decree?.saucer(at: tick).flatMap { id in scape.plots.first { $0.id == id } }.map {
                beamDown(on: $0, scape.plots, layout: layout, revision: state.structureRevision, tint: .cyan, reason: "Flying saucer · your doing", boost: true)
            } ?? leaseDestination(ingress?.leases, scape.plots, tick, ufoVisit, layout: layout, revision: state.structureRevision) : nil
            state.stepUFO(lease, applySignals: accept)
            var inputs = WorldInputs(crashes: vehicles.takeCrushed(state.motion.planted, field: state.field))
            if let crash = vehicles.takeCrash() { inputs.crashes.append(crash) }
            if !inputs.crashes.isEmpty { vehicles.indexHulls(into: &state.motion) }
            if tick >= stamp, !pendingCrashes.isEmpty { inputs.crashes += pendingCrashes; pendingCrashes.removeAll(keepingCapacity: true) }
            if !state.camps.isEmpty {
                if let arrivals = agentCache?.system.indoors, !arrivals.isEmpty { campground.finish(arrivals) }
                if state.campers.count != state.camps.count || state.camps.indices.contains(where: { state.campers[$0] != campground.count($0) }) {
                    inputs.campers = state.camps.indices.map(campground.count) } }
            let wind = decree?.wind ?? simd_normalize(SIMD2<Float>(1, -0.48)) * Float(m.wind.clamped(to: 0...1))
            if state.wind != wind { inputs.wind = wind }; benchmarkInputs?(&state, &inputs)
            return inputs }, sync: { syncPlans(&$0, scape) })
        if started != 0 { CityFrameProfiler.stop(.world, started); started = 0 }
        if let agents = agentCache?.system, crewLedger.labor.transferStreet(worldState.motion.takeStreetTransfers(), agents: agents) { roomsDirty = true }
        let copying = CityFrameProfiler.start()
        if worldState.clock.step != step || crewFreshness != fresh { rooms(scape, false, cues, fresh) }
        let roads = roadCondition(scape: scape, staticPaths: p)
        // The river runs along the fast isometric diagonal. Keep the boat and its riders below street-scale walking jitter.
        let world = walking(scape, p, roads), agents = world.system, tempo = 0.38 + 0.18 * vitals.allocationFraction
        if showcase, worldState.clock.step == step, let staged = strike(p, scape.plots, sky.signals.thermal?.plotID, true, state: worldState) {
            worldState.stageKaiju(staged.pose, lure: sky.signals.thermal, approach: staged.route) }
        if worldState.clock.step == step && (show == .cthulhu || show == .yellowKing || show == .eldritch) {
            worldState.omens(sky, sitesLayout, show, stageOnly: true) }
        let snapshot = worldState.snapshot(showcase: showcase)
        CityFrameProfiler.stop(.snapshot, copying)
        let directing = CityFrameProfiler.start()
        let policy = sky.policy
        let monster = worldState.kaijuPose(salute: salute, date: date, still: still, alpha: snapshot.alpha)
        ripple(monster, agents, date)
        var exits: ByPlot<Date> = [:], hazards: ByPlot<Date> = [:], arrivals: ByPlot<Date> = [:]
        presentation.removeAll { cue, start in
            let age = date.timeIntervalSince(start)
            guard age < Self.arrivalDuration else { return true }
            guard age >= 0 else { return false }
            switch cue {
            case .gentleExit(let id) where age < Self.exitPuffDuration: exits[id] = start
            case .hazardExit(let id) where age < Self.exitPuffDuration: hazards[id] = start
            case .arrival(let id): arrivals[id] = start
            default: break }
            return false }
        let livePoses = snapshot.livePoses(sitePoses, sites: sites)
        var d = Director.frame(sky: sky, layout: sitesLayout, plots: scape.plots, date: date, reduceMotion: still,
            showcase: show, wind: m.wind, events: recentEvents, kaiju: monster, roarAt: salute?.start,
            burner: burner, telemetry: cues, sites: sites, world: snapshot, decks: livePoses)
        let brineDrag = CitySkyOmens.phi(d.world.abyssLevel / 0.5) * Curve.ss(0.87, 0.4, Double(d.world.tentacleReach))
        let ferry = vehicles.sampleFerry(date: Motion.date(d.world.beat), reduceMotion: still, speedMultiplier: tempo / (1 + 4 * brineDrag))
        CityFrameProfiler.stop(.director, directing)
        let traffic = CityFrameProfiler.start()
        vehicles.reconcileCommutes(crewLedger.commuteOrders)
        var cars = vehicles.frame(scape: scape, graph: world.navigation.graph, placement: p.placement, date: date, reduceMotion: still, riverTempo: tempo,
            ferry: ferry, telemetry: d.telemetry, layoutID: layout, directives: d, authority: worldState.clock,
            waitingCrosswalks: agents.waitingCrosswalks)
        // Catch-up consumes assets, dropoffs and the ferry, not the vehicle poses.
        if presenting {
            if let fleet = d.world.fleet {
                fleet.appendRoadVehicles(alpha: d.world.alpha, to: &cars.ambient)
                fleet.appendQueueVehicles(to: &cars.queue)
            }
            for h in d.world.medicine.hospitals {
                for a in h.ambulances {
                    let heading = a.heading, lights = CityVoxelVehicles.ambulanceBar(seconds: d.world.beat, responding: a.responding,
                        standby: a.phase == .idle && d.world.medicine.demand > 0, reduceMotion: still, night: sample?.night ?? 0)
                    let reason: String
                    if let known = ambulanceReasons[a.phase] { reason = known }
                    else { reason = "Ambulance · \(a.phase)"; ambulanceReasons[a.phase] = reason }
                    cars.ambient.append(.init(id: a.id, x: a.p.x, y: a.p.y, alongX: abs(heading.dx) >= abs(heading.dy),
                        kind: .ambient(direction: heading, forward: true, brightness: 1), parked: a.phase == .idle,
                        reasonText: reason, response: .ambulance, paintRow: .ambulance,
                        loaded: a.phase == .returning && a.patient != nil, lightBar: lights))
                }
            }
            cars.conformToBridge(d.world.field)
        }
        CityFrameProfiler.stop(.traffic, traffic)
        let boat = CityPathGraph.Watercraft.rowboatPose(time: still ? 0 : time, policy: policy, riverAvoidance: d.hazards.current, canyon: p.canyon); let f = d.fantasy
        var stepping = CityFrameProfiler.start()
        if worldState.clock.step != step || crewFreshness != fresh { let start = stepping
            agents.worldSeed = worldState.seed
            agents.labor = crewLedger.labor
            crewLedger.labor.advance(beat: d.world.beat, ferry: cars.ferry.portCall, agents: agents, fatalities: d.world.motion.table.fatalities)
            reconcileCamps(&campground, scape.plots, date)
            agents.plans = worldState.motion.plans; agents.plans.begin(worldState.clock.step)
            var masons: [CityActivityCitizen] = []
            let activity = activities(&masons, world, d, policy, scape: scape, canyon: p.canyon, date, still)
            var citizens = crewLedger.advance(vehicles: cars, activities: activity, policy: policy, evacuating: f.doomsday, agents: agents, at: date, beat: d.world.beat,
                reduceMotion: still, scape: scape, sites: d.sites, campers: campground.memberIDs,
                campSites: campCenters, relayOrders: relayOrders,
                moduleIntegrity: Dictionary(uniqueKeysWithValues: d.world.field.hardware.lazy.map { (d.world.field.plotIDs[$0.key], Double($0.value.x)) }))
            worldState.field.repairStaff = crewLedger.repairStaff
            citizens.append(contentsOf: masons)
            CityFrameProfiler.stop(.population, start)
            stepping = CityFrameProfiler.start()
            citizens.append(contentsOf: CityAgentSystem.watercraftCitizens(ferry: cars.ferry, rowboat: boat, directives: d))
            agents.lod = lod ?? CrowdLOD(); agents.districts = crewLedger.districts
            agents.population = crewLedger.census(at: date, night: policy.night)
            agents.advance(to: date, drivers: .init(pedestrianUmbrellas: policy.pedestrianUmbrellas, pedestrianHurryFactor: policy.pedestrianHurryFactor,
                pendingGPU: vitals.pendingJobs, pendingCPU: cpuPending.count, ownJobPlotIDs: override?.ownJobPlotIDs ?? ownIDs, activePlotIDs: m.activePlotIDs,
                drainedPlotIDs: m.drainedPlotIDs, civicPlotIDs: civicIDs, celebrations: exits, arrivals: arrivals, busyPlotIDs: m.busyPlotIDs,
                events: recentEvents, eventSerial: eventSerial, reduceMotion: still, celebrationPulse: d.celebrationPulse,
                ruinTiers: d.ruinTiers, workerPace: crewLedger.workerPace, roster: campground,
                leisureIDs: leisure.residents(crewLedger.leisureIDs, campers: campground.memberIDs,
                    errands: crewLedger.errandIDs, drivers: crewLedger.drivers)),
                stimuli: d.hazards, ferry: cars.ferry.portCall,
                world: d.world, authority: worldState.clock, evacuating: f.doomsday, ward: f.golem, vacantPlots: vacancies, power: d.power, policy: policy, activityCitizens: citizens,
                vehiclesInCrosswalks: vehicles.occupiedCrosswalks(using: scape.trafficControl))
            worldState.motion.plans = agents.plans
            agents.react(to: d, layout: sitesLayout, wet: policy.wet, at: date)
            vehicles.indexHulls(into: &worldState.motion)
            // The decision snapshot still owns the pre-walk array. Refill the
            // previous buffer instead; retained frames remain protected by COW.
            swap(&streetScratch, &worldState.motion.citizens)
            agents.index(into: &worldState.motion)
            if presenting { d.publishStreet(worldState.snapshot(showcase: showcase)) } }
        let travel = override == nil ? cloudTravel(at: date) : time * CityWeatherFX.cloudDriftSpeed(wind: m.wind)
        // Catch-up still applies twilight, watch and chat state before the next step.
        let people = agents.response(directives: d, date: date, still: still, presenting: presenting)
        CityFrameProfiler.stop(.agents, stepping)
        guard presenting else { return nil }
        var framePlans = buildingPlans
        for (id, pose) in livePoses {
            let key = BuildingID(plotID: id, slot: 0)
            if let plan = buildingPlans[key], pose.deckZ != plan.physicalBounds.minZ || pose.tilt != .zero {
                framePlans[key] = plan.onDeck(pose.plane)
            }
        }
        return .init(vitals: vitals, mood: m, policy: policy, cloudTravel: still ? 0 : travel, identity: identity, telemetry: telemetry, agents: people,
            vehicles: cars, buildingPlans: framePlans, occupiedRooms: crewLedger.occupiedRooms, sitePoses: livePoses, ruinAprons: observedSignals.ruinAprons,
            observed: date, failuresInDay: crewLedger.failuresInDay, terminalSigns: terminalSigns, activeCrewByPlot: crewLedger.activeCrewByPlot, crowd: lod,
            wildlife: .init(d, policy: policy, paths: p, date: date, still: still,
                            riverTempo: vitals.riverTempo, takeoff: &takeoff),
            roadCondition: roads, rowboat: boat, campground: campground, campfireStokes: campfireStokes, ferryHorn: ferryHorn, cpuPending: cpuPending,
            titanWake: wake, titanLoad: titanLoad,
            titanReasonText: f.golem.ward > 0 ? f.golem.reasonText ?? titanReason : titanReason, directives: d, titanWinkUntil: titanWinkUntil,
            gentlePuffsByPlot: exits, hazardSighsByPlot: hazards,
            arrivalsByPlot: arrivals, lightningFlashOverride: flash, strikes: gameFlash, festivalLights: festivalPlots) }
        if displaying { worldState.clock.coalesceDisplayGap(to: date) }
        var ticks = worldState.clock
        if !ticks.isWake(at: date) { ticks.advance(to: date, paused: false) { timer, stamp in
            if timer.acc + 1e-7 >= WorldClock.dt { _ = advance(stamp, presenting: false) } } }
        return advance(date, presenting: true)! }
    private func worldSky(date: Date, beat: Double, mood m: ClusterMood, sample: CityPalette.Sample, showcase: CityFantasyShowcase?, reduceMotion: Bool) -> Director.Sky {
        var s: CityMythicSignals
        if let decree {
            // Copy the ruins, not the outages, load and job history that summoned their omens.
            s = CityMythicSignals(ruinTiers: observedSignals.ruinTiers, ruinAprons: observedSignals.ruinAprons)
            decree.order(&s, at: date)
        } else {
            s = observedSignals
            s.thermal = ingress?.observation.telemetry.freshness(at: date) == .fresh ? lure : nil
            s.shroud = disconnected || previousObservation.map {
                $0.snapshot.hasMissingHubSchedulerData || date.timeIntervalSince($0.snapshot.generatedAt) > 150
            } == true
            s.cpuLoad = titanLoad
            if !mythicEvents.isEmpty { s = s.applying(events: mythicEvents, date: date) }
        }
        s.tier = m.tier
        var sky = Director.Sky(policy: .init(sample: sample, weatherTier: m.tier, storm: m.tier == .storm, wind: m.wind),
              signals: s,
              date: date, beat: beat, showcase: showcase, reduceMotion: reduceMotion)
        if decree?.cthulhu == true { sky.omens.abyssLevel = CitySkyOmens.phi(9) }
        sky.isGuarded = decree?.golem == true
        sky.dragon = decree?.dragon.map { date.timeIntervalSince($0) }.flatMap { (0..<Director.dragonFlight).contains($0) ? $0 : nil }
        return sky } }
extension CityPlot { var hasStartingJob: Bool { facts.jobs.contains { $0.state == "CONFIGURING" || $0.state == "STARTING" } } }
struct CityWorldAnchor: Equatable, Sendable { let x, y, z: CGFloat }
/// The compact published transform for a walking, driving, flying or swimming rig.
/// Role-specific state stays in the typed frame; reading a transform never copies
/// actor arrays, advances clocks, or allocates a type-erased payload.
struct WorldActorPose: Sendable {
    let foot: CityWorldAnchor
    let angle: Int
    var phase: Int = 0
}
extension CityAgentFrame {
    var pose: WorldActorPose {
        let yaw = angle ?? (heading == .se ? 0 : heading == .sw ? 4 : heading == .nw ? 8 : 12)
        return .init(foot: .init(x: x, y: y, z: z), angle: yaw)
    }
}
extension CityVehicle {
    var pose: WorldActorPose { .init(foot: .init(x: x, y: y, z: surfaceZ), angle: voxelHeading.angle) }
}
extension CityWildlife.Bird {
    var pose: WorldActorPose { .init(foot: .init(x: x, y: y, z: z), angle: CityVoxelStack.angleStep(heading: heading), phase: beat) }
}
extension CityWorldDirector.KaijuPose {
    /// Walking distance drives both forests of joints, whether a road or a hand picks the route.
    static func travelling(at p: CGPoint, heading: CGFloat, step: Double, cycle: CGFloat, walking: Bool,
                           height: CGFloat, recoil: CGFloat, still: Bool, time: Double, breath: Double) -> Self {
        Self(x: p.x, y: p.y, heading: heading,
             bob: height + (still ? 0 : 0.16 * Motion.wave(step, hz: 1) - 0.62 * recoil), step: step, stride: walking ? cycle / 4 : 0,
             tailPhase: still ? 1.1 : time * .pi * 2 / breath, liveliness: walking ? 0.72 : 0)
    }
}
extension CityFantasyFrame.Dragon {
    func pose(still: Bool) -> WorldActorPose {
        .init(foot: .init(x: x, y: y, z: z), angle: CityVoxelStack.angleStep(heading: heading),
              phase: still ? 1 : CityVoxelFantasy.dragonWing(phase: wing))
    }
}
extension CityFantasyFrame.Cthulhu {
    var elevation: CGFloat { CityVoxelEldritch.cthulhuBaseZ - CityScale.world(28) * CityVoxelEldritch.cthulhuScale * CGFloat(1 - CitySkyOmens.phi(abyss / 0.17)) }
    func pose(still: Bool) -> WorldActorPose {
        .init(foot: .init(x: site.x, y: site.y, z: elevation), angle: 0, phase: still ? 0 : Int(clock * 1.3) & 3)
    }
}
extension CityFantasyFrame.YellowKing {
    var pose: WorldActorPose { .init(foot: .init(x: court.throne.x, y: court.throne.y, z: z), angle: 0, phase: Int(clock * 1.7)) }
    var theaterPhase: Int { Int(clock * 2.8) & 3 }
}
extension CityFrameState {
    struct Warden {
        let pose: WorldActorPose, wake: Double, wink: Double?
    }
    func warden(in scape: CityScape, at date: Date) -> Warden {
        let golem = fantasy.golem, center = golem.location ?? golem.center, focus = golem.recoverySite ?? golem.threat
        let crater = CityVoxelGolemMeadow.elevation(.init(x: center.x - golem.center.x, y: center.y - golem.center.y))
        let z = crater < 0 ? crater : scape.groundZ(x: center.x, y: center.y)
        let wink = golem.heading != nil ? nil : titanWinkUntil.flatMap {
            CityWorldSimulation.eventProgress(since: $0.addingTimeInterval(-3.5), duration: 3.5, at: date)
        }
        let wake = wink != nil || golem.heading != nil || golem.ward > 0 ? 1 : max(titanWake, golem.runes)
        // On guard he keeps his face to the viewer and leans toward the threat's side; his home shore lies
        // in front of everything, so squaring up to it would only ever show his back. Moving, he faces his way.
        let angle = golem.heading.map { CityVoxelStack.angleStep(heading: $0 - .pi / 2) }
            ?? focus.map { $0.x - $0.y < center.x - center.y ? 15 : 13 } ?? CityVoxelTitan.angle
        return .init(pose: .init(foot: .init(x: center.x, y: center.y, z: z), angle: angle, phase: golem.strideStep), wake: wake, wink: wink)
    }
}
struct CityFrameState { let vitals: ClusterVitals, mood: ClusterMood, policy: CityWorldPolicy, cloudTravel: Double
  let identity: ClusterIdentity, telemetry: GPUTelemetrySnapshot, agents: [CityAgentFrame]
  let vehicles: CityVehicleFrame
  let buildingPlans: [BuildingID: BuildingPlan], occupiedRooms: Set<RoomID>, sitePoses: [String: SitePose], ruinAprons: [CGRect]
  var observed: Date? = nil, failuresInDay = 0, terminalSigns: [String: SiteState.Code] = [:]
  var activeCrewByPlot: [String: Int] = [:], crowd: CrowdLOD? = nil
  var wildlife = CityWildlife()
  let roadCondition: CityRoadCondition?, rowboat: CityPathGraph.Watercraft.RowboatPose?, campground: LaborLedger.Camps, campfireStokes: [Int: Date]
  let ferryHorn: Date?, cpuPending: [PendingJob]
  let titanWake, titanLoad: Double, titanReasonText: String, directives: CityWorldDirectives
  var beat: Double { directives.world.beat }
  var atmosphere: CityAtmosphere { directives.world.sky.atmosphere }
  var kaiju: CityWorldDirector.KaijuPose { directives.kaiju }
  var ufo: CityWorldDirector.UFOEvent { directives.ufo }
  var balloon: CityWorldDirector.Balloon { directives.balloon }
  var kaijuReasonText: String { kaiju.reasonText }
  let titanWinkUntil: Date?, gentlePuffsByPlot, hazardSighsByPlot, arrivalsByPlot: [String: Date]
  let lightningFlashOverride: Double?, strikes: [LightningStrike]?, festivalLights: [String: Double]
  var fantasy: CityFantasyFrame { directives.fantasy }
  var riverAvoidance: WorldSpace.Hazards.Current? { directives.hazards.current }
  func runtimeEra(plotID: String) -> SiteState.Era { directives.sites[plotID]?.era ?? .idle }
  func activityText(for id: String, includesQueue: Bool = true) -> String { let rooms = occupiedRooms.count { $0.building.plotID == id }
    let queue = directives.telemetry.ledger
    var text = "\(activeCrewByPlot[id, default: 0]) active crew · \(rooms) occupied rooms"
    if includesQueue, queue.stagingDepth(id) > 0 { text += " · \(queue.stagingDepth(id)) queued here" }
    if let r = queue.reservations[id] {
      let duration = DurationText.compact(Int(r.end.timeIntervalSince(r.start)))
      text += " · \(r.title): \(r.name) · \(r.start.formatted(date: .abbreviated, time: .shortened)) · \(duration)" }
    return text }
  func lightningFlash(reduceMotion: Bool) -> Double {
    if reduceMotion { return 0 }
    if let strikes { return strikes.reduce(0.0) { max($0, Double($1.pulse)) } }
    return lightningFlashOverride ?? CityWeatherFX.lightningFlash(time: beat, rate: atmosphere.strikeRate, reduceMotion: false)
  } }
struct ClusterVitals: Equatable, Sendable {
  var riverTempo: Double { 1 + 1.2 * allocationFraction }
  var pendingJobs = 0, totalGPUs = 0, usedGPUs = 0, allocationFraction = 0.0
  static func build(scape: CityScape, pendingCount: Int) -> Self { var vitals = Self(pendingJobs: pendingCount)
    for plot in scape.plots where !plot.isCivic {
      switch plot.mode {
      case .vacant: vitals.totalGPUs += 1
      case .lit, .half: vitals.totalGPUs += 1; vitals.usedGPUs += 1
      default: break } }
    if vitals.totalGPUs > 0 { vitals.allocationFraction = Double(vitals.usedGPUs) / Double(vitals.totalGPUs) }
    return vitals } }
enum CitySiteSuccession { static let scale = CityScale.successionScale
    private static let canopySlots = [4, 0, 8, 2, 6, 1, 7], gravel: [UInt32] = [0xA89B85, 0xAEA18B, 0xA09780, 0xA99D87]
    private static let civicMoss: [UInt32] = [0x647A54, 0x738659, 0x859264, 0x9BA48B], verge: [UInt32] = [0x778D56, 0x879766, 0x929D72, 0x9BA499]
    struct Growth { let weeds, moss, saplings: Int
        init(_ green: Double, area: Int) {
            weeds = Int((Double(area) / 125 * Curve.ss(0.08, 0.30, green)).rounded())
            moss = Int((Double(area) / 150 * Curve.ss(0.20, 0.50, green)).rounded())
            saplings = Int(8 * Curve.ss(0.35, 0.70, green)) }
        static func canopy(_ green: Double) -> Int {
            green <= 0.55 ? 0 : max(1, Int((7 * Curve.ss(0.55, 1, green)).rounded())) } }
    static func trees(for plot: CityPlot, green: Double) -> [Tree] {
        let count = Growth.canopy(green)
        guard count > 0 else { return [] }
        let inner = plot.footprint.cityInset(plot.w / 6), start = Tree.plotSizes.lowerBound
        let size = start + (0.9 - start) * CGFloat(Curve.ss(0.75, 1, green))
        var rng = CityRandom.Mulberry32(seed: UInt32(truncatingIfNeeded: cityStableByteHash(plot.id)))
        return canopySlots.prefix(count).map { slot in
            let x = inner.minX + inner.width * (CGFloat(slot % 3) + 0.25 + 0.5 * CGFloat(rng.next())) / 3
            let y = inner.minY + inner.height * (CGFloat(slot / 3) + 0.25 + 0.5 * CGFloat(rng.next())) / 3
            return Tree(x: x, y: y, size: size) } }
    static func vacant(width w: Int, depth d: Int, wear: Wear, down: Bool, variant: Int, growth: Growth) -> CityVoxelStack {
        guard w >= 30, d >= 30 else { return CityVoxelStack(silhouetteInk: false) }
        let seed = UInt32(variant) &+ 7103, settlement = 1 - wear.wearIntegrity, sunken = wear.shellLost
        let age = Int((3 * Curve.ss(0, 0.50, wear)).rounded())
        let slabBase = 1 - Int(settlement.rounded()), slabTop = 3 - Int((2 * settlement).rounded())
        var rng = CityRandom.Mulberry32(seed: seed), s = CityVoxelStack(silhouetteInk: false)
        func roll(_ n: Int) -> Int { Int(rng.next() * Double(n)) }
        let x = w / 6, y = d / 6, a = w - 2 * x, b = d - 2 * y
        if !wear.footingsOnly { s.lay(.init(age < 2 ? 0xAA9B84 : 0x999374, .hardscape), (2, 1, 0, w - 4, d - 2, 1), (1, 5, 0, w - 2, d - 11, 1)) }
        for _ in 0..<w * d / 275 { let px = 5 + roll(w - 12), py = 5 + roll(d - 12)
            s.paint(px, py, 0, 2 + roll(5), 1 + roll(4), 1, .init(gravel[roll(4)], .hardscape)) }
        if sunken && down {
            StructuralDamage(span: .init(x: x, y: y, w: a, d: b, z: min(a, b) / 2), bottom: 1, seed: seed).collapse(&s, wear: wear, cold: true)
        } else {
            let height = slabTop + 1 - slabBase
            s.place((x, y + 2, slabBase, a, b - 4, height, .init(0x969085, .hardscape)), (x + 2, y, slabBase, a - 4, b, height, .init(0xADA79A, .hardscape)))
            for i in 0..<(1 + age) { var px = x + a * (i + 1) / (2 + age) + roll(a / 10) - a / 20
                let end = min(b - 2, d / 4 + Int(Float(d / 4) * Curve.ss(0, 0.30, wear)) + roll(d / 5)), fissure = CityVoxelStack.Paint(0x716C60, .hardscape)
                let start = y + (i % 2 == 0 ? 1 : b - end), branch = start + 3 * (end / 6)
                for py in stride(from: start, to: y + (i % 2 == 0 ? end : b - 1), by: 3) { let q = min(x + a - 5, max(x + 4, px + roll(5) - 2))
                    if py == branch {
                        let spur = (q + (i % 2 == 0 ? 5 : -5)).clamped(to: (x + 2)...(x + a - 3)), vein = CityVoxelStack.Paint(0x928A7C, .hardscape)
                        s.paint(min(spur, q), py + 1, slabTop, abs(spur - q) + 1, 1, 1, vein)
                        s.paint(spur, py + 1, slabTop, 1, 3, 1, vein) }
                    s.paint(min(px, q), py, slabTop, abs(px - q) + 1, 1, 1, fissure)
                    s.paint(q, py, slabTop, 1, 3, 1, fissure)
                    px = q } } }
        if !sunken {
            for (px, py) in [(x - 4, y - 4), (x + a + 3, y - 4), (x - 4, y + b + 3), (x + a + 3, y + b + 3)] where age < 2 || (px + py) % 3 == 0 {
                s.paint(px, py, 1, 2, 2, 10 - Int(6 * Curve.ss(0.15, 0.35, wear)), .timber(0x846145))
                if wear < 0.15 { s.paint(px, py, 8, 2, 2, 2, .timber(0xD2B995)) } }
            s.place((0, 0, 1, 6, 7, 6, .metal(0x70766E)), (-1, -1, 7, 8, 9, 1, .metal(0x989889)), x: max(2, x - 9), y: y + b - 4) }
        rng = CityRandom.Mulberry32(seed: seed &+ 1)
        let sprouts: [UInt32] = sunken ? CityGround.greens : [0x939155, 0xAC9F5A, 0xAFA05F, 0xABA46D]
        for i in 0..<max(growth.weeds, growth.moss, growth.saplings) { let px = 6 + roll(w - 13), py = 6 + roll(d - 13)
            let inside = px >= x && px < x + a && py >= y && py < y + b
            let z = inside && !down ? slabTop + 1 : 1, green = sprouts[roll(4)], width = 4 + roll(3), depth = 3 + roll(4)
            if i < growth.moss { CityGround.clump(&s, w - 1 - px - 5, d - 1 - py - 4, z, 10, 8, sunken ? verge[i % 4] : 0xA5A178, tuft: 0) }
            if i < growth.saplings { CityVoxelTree.sapling(&s, x: px, y: py, z: z, size: 10 + i % 4) }
            guard i < growth.weeds else { continue }
            CityGround.clump(&s, px - width / 2, py - depth / 2, z, width, depth, green, tuft: (sunken ? 2 : 0) + roll(2 + age))
            if age > 0, i % 4 == 1 { s.paint(px, py, z + 4, 2, 2, 1, .leaf(i % 3 == 1 ? 0xDABA66 : 0xC4A0AF)) } }
        return s }
    static func ground(width w: Int, depth d: Int, civic: Bool, wear: Wear, variant: Int, foundations: [CGRect] = [], silo: CGRect? = nil) -> CityVoxelStack {
        typealias Ruins = CityVoxelRuins
        var stack = CityVoxelStack(silhouetteInk: false)
        guard wear > 0, w >= 12, d >= 12 else { return stack }
        let seed = UInt32(variant) &+ 371, width = min(w, d)
        let spread = Curve.ss(0, 0.50, wear), meadow = Curve.ss(0.50, 0.90, wear)
        let density: Float = spread / 240 + meadow * (1.0 / 155 - 1.0 / 240)
        let count = Int(Float(w * d) * density)
        var rng = CityRandom.Mulberry32(seed: seed)
        func roll(_ n: Int) -> Int { Int(rng.next() * Double(max(1, n))) }
        let moss = civic ? civicMoss : verge
        for i in 0..<count { let a = 5 + roll(min(w / 6, 14)), b = 5 + roll(min(d / 6, 13)), rim = !wear.shellLost && i % 3 == 0
            let rx = 1 + roll(w - a - 1), ry = 1 + roll(d - b - 1), x = rim && i % 2 == 0 ? w - a - 1 : rx, y = rim && i % 2 == 1 ? d - b - 1 : ry, edge = min(x, y, w - x - a, d - y - b)
            if edge < width / 7 && (civic || meadow > 0 && Float(roll(4)) < 3 * meadow) { continue }
            let tint = moss[wear.footingsOnly && edge < width / 5 ? 3 : roll(3)]
            CityGround.clump(&stack, x, y, 0, a, b, tint, tuft: i % 2 == 0 ? Int(Float(3 + roll(4)) * spread) : 0)
            if wear.shellLost && i % 11 == 0 && edge > 7 { CityVoxelTree.sapling(&stack, x: x + a / 2, y: y + b / 2, z: 0, size: 9 + roll(8)) }
            if wear >= 0.25 && !wear.footingsOnly && i % 5 == 0 && edge > 3 { Ruins.rubbleChip(&stack, x: x + 1, y: y + 1, z: 0, seed: seed &+ UInt32(i)) } }
        if wear.footingsOnly {
            for (i, r) in foundations.enumerated() { Ruins.footings(&stack, x: Int(r.minX), y: Int(r.minY), w: Int(r.width), d: Int(r.height), z: 0, unit: 1, seed: seed &+ UInt32(i) &* 829) }
            if let r = silo { Ruins.siloFootings(&stack, radius: Int(r.width / 2), x: Int(r.midX), y: Int(r.midY), unit: 1, seed: seed) } }
        return stack } }
typealias Wear = Float
extension Wear {
    // Retained geometry is keyed at voxel precision. The observation itself stays unbounded.
    var wearByte: UInt8 { UInt8(Swift.min(255, self * 64)) }
    var voxelWear: Wear { wearByte == 0 ? 0 : (Wear(wearByte) + 0.5) / 64 }
    var wearIntegrity: Float { 1 - Curve.ss(0.40, 0.55, self) }
    var shellLost: Bool { wearIntegrity < 0.5 }
    var footingsOnly: Bool { self >= 0.75 }
    var walkScale: Float { 1 - Curve.ss(0.60, 0.90, self) }
}
/// One reduction per observed slot. Nil means no evidence, including between deep polls.
struct SlotEvidence: Equatable, Sendable {
    var nv, fabric, pci, throttle, fault, scar, vault, freight, relay, serve, train, eval: Double?
    var writes, fan, ioRate: Double?
    var mixVault = 0.0, elapsed = 0.0, pulse = 0.0, pips = 0, verdict = 0
    var stale = false, distributed = false
    static func strongest(_ x: Double?, _ y: Double?) -> Double? {
        guard let x else { return y }; return max(x, y ?? 0)
    }
    var sync: Double? { Self.strongest(Self.strongest(nv, fabric), pci.map { 0.6 * $0 }) }

    init() {}
    init(device d: GPUDeviceTelemetry?, host: GPUNodeTelemetry?, node: ClusterNode, job: ClusterJob?,
         lease: SnapshotLease?, successor: Bool, multiHost: Bool, slots: Int, stale: Bool, since: (Date) -> Double) {
        self.stale = stale
        distributed = multiHost || slots > 1
        elapsed = max(Double(job?.elapsedSeconds ?? 0), job?.startTime.map(since) ?? 0)
        func rate(_ a: Double?, _ b: Double?, _ lo: Double, _ hi: Double) -> Double? {
            a == nil && b == nil ? nil : Curve.ss(lo, hi, (a ?? 0) + (b ?? 0))
        }
        nv = rate(d?.nvlinkTxBps, d?.nvlinkRxBps, 0.5e9, 25e9)
        fabric = rate(host?.fabricTxBps, host?.fabricRxBps, 0.1e9, 10e9).map { multiHost ? $0 : 0 }
        pci = rate(d?.pcieTxBps, d?.pcieRxBps, 0.5e9, 12e9)
        fan = d?.fanPercent.map { $0 / 100 } ?? d?.temperatureCelsius.map { Curve.ss(50, 85, $0) }
        if let utilization = d?.utilizationPercent {
            let u = utilization / 100
            throttle = d?.clockRatio.map { Curve.ss(0.05, 0.35, 1 - $0) * Curve.ss(0.2, 0.5, u) }
            if let mask = d?.throttleMask {
                throttle = max(throttle ?? 0, mask & 4 == 0 ? 0 : 0.5 * Curve.ss(0.3, 0.7, u),
                               mask & 0x60 == 0 ? 0 : Curve.ss(0.1, 0.4, u))
            }
        }
        fault = Self.strongest(SiteState.hardwareFault(node), d?.eccUncorrected.map { Curve.ss(0, 3, $0) })
        fault = Self.strongest(fault, d?.throttleMask.map { $0 & 0x88 != 0 ? 0.7 : 0 })
        let e = job?.efficiency
        var memory, cpu: Double?
        if let rss = e?.rssMB, let req = e?.reqMemMB, req > 0 {
            memory = Curve.ss(0.4, 0.85, 1 - rss / req) * Curve.ss(8192, 32768, req)
        }
        if let efficiency = e?.cpuEfficiency, let count = job?.cpus {
            cpu = Curve.ss(0.5, 0.9, 1 - min(1, efficiency)) * Curve.ss(4, 16, Double(count))
        }
        vault = Self.strongest(memory, cpu)
        mixVault = (memory ?? 0) / max(1e-6, (memory ?? 0) + (cpu ?? 0))
        scar = Self.strongest(SiteState.incidentHistory(node).map { Curve.ss(0, 4, $0) }, e?.restarts.map { Curve.ss(0, 3, Double($0)) })
        let count = Double(max(1, slots))
        writes = e?.diskWriteBps.map { $0 / count }
        ioRate = e?.diskBps.map { $0 / count }
        freight = Self.strongest(e?.diskBps.map { Curve.ss(5e6, 5e8, $0 / count) }, pci.map { 0.5 * $0 })
        if let lease {
            let failed = (lease.lastExitCode ?? 0) != 0 || ["failed", "timed_out", "timeout", "cancelled", "rejected"].contains(lease.stage ?? "")
            if failed { scar = max(0.5, scar ?? 0) }
            verdict = failed ? 2 : (lease.lastExitCode == 0 || lease.stage == "completed" || lease.stage == "stage_completed" ? 1 : 0)
            pips = verdict == 1 ? 1 : 0
            relay = max(0.4, 0.75 * Curve.ss(0, 3, Double(lease.queuedCount ?? 0)))
        }
        if successor || lease?.successorJobID != nil { relay = 1 }
        if node.kind == .gpu {
            var total = 0.0, serving = 0.0, training = 0.0, evaluating = 0.0
            for app in d?.apps ?? [] {
                let used = app.usedMiB ?? 0; total += used
                switch app.archetype {
                case .serve: serving += used
                case .train: training += used
                case .eval: evaluating += used
                default: break }
            }
            if total > 0 { (serve, train, eval) = (serving / total, training / total, evaluating / total) }
            else if let kind = d?.archetype ?? lease?.runKind {
                (serve, train, eval) = (kind == .serve ? 1 : 0, kind == .train ? 1 : 0, kind == .eval ? 1 : 0) }
            else if d?.apps?.isEmpty == true { (serve, train, eval) = (0, 0, 0) }
        }
    }
}

extension SiteState {
    // Ledger input is immutable to the stepper. Keep the large duration bank
    // out of fixed-step physics and reduce it once per accepted observation.
    struct Observation: Equatable, Sendable {
        enum Occupancy: String, Codable, Sendable { case unknown, allocated, reserved, free, unavailable }
        var health: RuinTier?, occupancy: Occupancy = .unknown, lastConfirmedBusyAt, lastVerifiedAt: Date?
        var uncertain: Bool, fortified: Bool, axes = DurationBank.zero
        var deep = SlotEvidence()
        func depth(_ axis: DurationBank.Axis) -> Double { axes[axis].depth(tau: LadderKit(axis).tau) }
        mutating func advanceDeep(_ evidence: SlotEvidence, node: ClusterNode, dt: Double, held: Bool) {
            deep = evidence
            let active: Double = held ? 1 : 0
            func advance(_ axis: DurationBank.Axis, _ x: Double?, wake: Double, seed: Double = 0, gated: Bool = true) {
                guard let x else {
                    if evidence.stale { axes[axis].step(x: 0, dt: dt, wake: 4 * wake) }
                    return
                }
                let drive = gated ? active * x : x
                axes[axis].step(x: drive, dt: dt, wake: wake)
                if drive > 0, seed > 0 { axes[axis].sync(seed * drive, dt: dt) }
            }
            let elapsed = evidence.elapsed
            advance(.sync, evidence.sync, wake: 120, seed: evidence.distributed ? elapsed : 0)
            advance(.throttle, evidence.throttle, wake: 300, seed: 1800 * Curve.ss(0.6, 0.9, SiteState.thermalHistory(node) ?? 0), gated: false)
            advance(.fault, evidence.fault, wake: 3600, seed: (SiteState.hardwareFault(node) ?? 0) > 0 ? downFor : 0, gated: false)
            advance(.scar, evidence.scar, wake: 7200, seed: 86400 * Curve.ss(0, 4, SiteState.incidentHistory(node) ?? 0), gated: false)
            advance(.vault, evidence.vault, wake: 600, seed: elapsed)
            advance(.freight, evidence.freight, wake: 120)
            advance(.relay, evidence.relay, wake: 900, seed: elapsed)
            advance(.serve, evidence.serve, wake: 300, seed: elapsed)
            advance(.train, evidence.train, wake: 900, seed: elapsed)
            advance(.eval, evidence.eval, wake: 120, seed: elapsed)
        }
        var era = Era.idle, utilization = 0.0
        init(health: RuinTier? = nil, occupancy: Occupancy = .unknown, lastConfirmedBusyAt: Date? = nil,
             lastVerifiedAt: Date? = nil, verifiedIdle: Double = 0, uncertain: Bool = true, fortified: Bool = false, downFor: Double = 0) {
            (self.health, self.occupancy, self.uncertain, self.fortified) = (health, occupancy, uncertain, fortified)
            (self.lastConfirmedBusyAt, self.lastVerifiedAt) = (lastConfirmedBusyAt, lastVerifiedAt)
            self.verifiedIdle = occupancy == .free ? verifiedIdle : 0
            if !fortified { axes[.down].seed(downFor) }
        }
        // Local continuity is diagnostic only. It must never drive a finish, a
        // building module, a lamp, or a count of people on the street.
        var verifiedIdle = 0.0
        var economy = SiteState.Economy.none
        struct Customer: Equatable, Sendable {
            let id, jobID: String
        }
        var customers = [Customer]()
        var openingJob: String?, latestObservedStart: Date?
        var arrivals = Set<String>()
        var activeJobs, activeUsers: Int?
        var parked: DurationIntegrator { axes[.parked] }
        var downFor: Double { health == nil || fortified ? 0 : axes[.down].age }
        mutating func updateDurations(node: ClusterNode, activity: SiteActivity, elapsed dt: Double, since: (Date) -> Double,
                                      reservation: Date?, pending: QueueLedger.Demand?, calm: Double, cold: Bool, deep: SlotEvidence = .init()) {
            let util = activity.verifiedCompute ?? 0
            utilization = util
            func age(_ date: Date?) -> Double { date.map { max(0, since($0)) } ?? 0 }
            let held = health == nil && (occupancy == .allocated || occupancy == .reserved)
            let parked = held && activity.verifiedCompute != nil ? 1 - Curve.ss(0.02, 0.08, util) : 0
            let hot = activity.burnDrive
            let waiting = pending.map { Curve.ss(0.0, 1.0, $0.pressure) } ?? 0
            if cold {
                let job = node.jobs.lazy.filter(\.holdsAllocation).max { ($0.elapsedSeconds ?? 0) < ($1.elapsedSeconds ?? 0) }
                let heldSince = reservation ?? job?.startTime
                axes[.parked].seed(parked * age(SiteState.lastActive(node) ?? node.lastBusyAt ?? heldSince))
                axes[.burn].seed(hot * max(age(job?.startTime), Double(job?.elapsedSeconds ?? 0)))
                axes[.queue].seed(waiting * age(pending?.oldest))
            }
            axes[.parked].step(x: parked, dt: dt, wake: 600)
            // Integrate hot-equivalent seconds, including partial loads. The blended
            // wake law otherwise equilibrates at 900*x/(1-x) even during a long job.
            axes[.burn].step(drive: hot, dt: dt, decayHalfLife: 900 * log(2.0))
            axes[.calm].step(x: calm, dt: dt, wake: 300)
            axes[.queue].step(x: waiting, dt: dt, wake: 300)
            advanceDeep(deep, node: node, dt: dt, held: held)
        }
        private var outageDepth: Double { axes[.down].depth(tau: 7200, delay: 7200) }
        var scorchTarget: UInt8 {
            UInt8(clamping: downFor > 7200 ? Int(200 * Curve.extend(outageDepth / log1p(5.0), headroom: 0.275)) : 0)
        }
        /// Operational slot with zero measured allocation (per-GPU on GPU nodes, per-node on CPU islands).
        var idleDestroyed: Bool {
            health == nil && !fortified && occupancy != .reserved && occupancy != .unavailable
                && economy.operational && economy.panes?.allocated == 0
        }
        var wear: Wear {
            let down = axes[.down]
            // Continue past the last knot at the log slope, independent of decal saturation.
            let s = 200 * outageDepth / log1p(5.0)
            let outage = down.age <= 7200 ? 0.1 * max(0, down.age - 3600) / 3600 :
                s <= 67 ? 0.1 + 0.15 * s / 67 : 0.25 + 0.20 * (s - 67) / 67
            guard idleDestroyed else { return Wear(outage) }
            // Idle slots immediately drop to collapsed cold ruins (0.50 -> shellLost)
            // and wear to razed footings (0.75..0.80 -> footingsOnly) from real 7d idle share.
            return max(Wear(outage), Wear(0.50 + 0.30 * (economy.fade ?? 0)))
        }
        var reclaimed: Bool { (health?.dark == true || idleDestroyed) && surfaceWear.footingsOnly }
        var green: Double {
            guard reclaimed else { return 0 }
            if health?.dark == true { return min(1, outageDepth / log1p(672.0)) }
            return economy.verge ?? economy.fade ?? 0
        }
        var surfaceWear: Wear { downFor > 0 || idleDestroyed ? wear.voxelWear : 0 }

    }
}
final class SiteLifecycleLedger { private struct Resource: Codable, Hashable { let host: String, device: Int?, type: String? }
    // A persisted watermark alone never opens an interval after wake, replay or source switch.
    private struct History: Codable, Equatable { var health: Int?, occupancy: SiteState.Observation.Occupancy = .unknown, busy, verified: Date?, idle = 0.0
        var fortified: Bool?, down: Double?
        var lastHostAllocation: Date?
        mutating func observe(_ state: SiteState.Observation.Occupancy, _ tier: RuinTier?, _ node: ClusterNode, _ stamp: Date,
                              elapsed dt: Double, since: (Date) -> Double, jobEnd: Date?) {
            var outage = DurationIntegrator(age: down ?? 0)
            if tier != nil, health != nil { outage.step(x: 1, dt: dt, wake: 3600) }
            if let began = node.downSince, tier != nil { outage.seed(max(outage.age, since(began))) }
            down = tier == nil ? nil : outage.age
            health = tier?.rawValue
            guard state != .unknown else { return }
            // This interval is diagnostic only; verified accounting owns all finishes.
            let free = state == .free
            let freshVacancy = free && occupancy != .free
            var jobless = DurationIntegrator(age: freshVacancy || occupancy == .unavailable || tier != nil ? 0 : idle)
            var seconds = !free || occupancy == .free ? dt : 0
            if free, node.status == .idle {
                let last = max(node.lastBusyAt.flatMap { $0 <= stamp ? $0 : nil } ?? .distantPast, jobEnd ?? .distantPast)
                if last > (busy ?? .distantPast) {
                    busy = last
                    if verified == nil, jobEnd != nil { jobless.seed(since(last)) }
                    else if last > (verified ?? .distantPast) {
                        jobless.seed(0)
                        seconds = min(seconds, since(last))
                    }
                }
            } else if state == .allocated { busy = stamp }
            jobless.step(x: free ? 1 : 0, dt: seconds, wake: 1800)
            (idle, occupancy, verified) = (jobless.age, state, stamp)
        } }
    private typealias Records = [Resource: History]
    private let defaults: UserDefaults?, gap: TimeInterval
    private var source, key: String?, history: Records = [:], inactive: [String: Records] = [:], open: [Resource: Date] = [:]
    private var seeds: [String: (idle: Double, down: Double?)] = [:]
    private var durations: [Resource: DurationBank] = [:]
    private var writeEMA: [Resource: Double] = [:]
    private struct Census {
        let stamp: Date, units: SiteState.Economy.Units
        let jobs: [ClusterJob], users: Int?
        var openingJob: String?, latestStart: Date?
        var arrivals = Set<String>()
    }
    private var connected: [String: Census] = [:]
    func inject(_ id: String, idle: Double = 0, down: Double? = nil) { seeds[id] = (idle, down) }
    init(defaults: UserDefaults? = nil, maximumGap: TimeInterval = 60) { (self.defaults, gap) = (defaults, maximumGap) }
    func interrupt() { open.removeAll(keepingCapacity: true); connected.removeAll(keepingCapacity: true) }
    private func select(_ id: String) { guard source != id else { return }
        interrupt()
        if let defaults { let name = "city.site-history.v1." + Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
            (key, history) = (name, defaults.data(forKey: name).flatMap { try? PropertyListDecoder().decode(Records.self, from: $0) } ?? [:])
        } else { if let source { inactive[source] = history }
            history = inactive.removeValue(forKey: id) ?? [:] }
        source = id
        durations.removeAll(keepingCapacity: true); writeEMA.removeAll(keepingCapacity: true) }
    func reconcile(scape: CityScape, observation o: WorldObservation, clusterID: String, date: Date, leases: CityLeaseLedger,
                   queue: QueueLedger, world: [String: SiteState] = [:],
                   record: (CityPlot, SiteState.Observation, SiteActivity) -> Void) -> [String: SiteState.Observation] {
        select(clusterID)
        func current(_ stamp: Date) -> Bool { RefreshLoopPolicy.isCurrent(stamp, at: date, maximumAge: self.gap) }
        let s = o.snapshot, c = s.coverage, time = s.generatedAt, nodes = c?["nodes"]?.observedAt, jobs = c?["jobs"]?.observedAt
        let stamp = min(time, nodes ?? time, jobs ?? time), coverage = c?["reservations"], deadline = date.addingTimeInterval(5)
        let fresh = !s.hasMissingHubSchedulerData && current(time) && current(stamp) && (nodes ?? stamp) <= deadline && (jobs ?? stamp) <= deadline
        // A missing jobs section hides the actors and counts, not an independently observed live allocation.
        let nodeStamp = min(time, nodes ?? time)
        let nodeFresh = !s.incomplete.contains("capacity.nodes") && (c == nil || c?["nodes"]?.isObserved == true)
            && current(time) && current(nodeStamp) && (nodes ?? nodeStamp) <= deadline
        let gap = s.incomplete.contains("leases.leases") || coverage.map { $0.status != .complete || $0.observedAt.map(current) != true } == true
        let telemetry = o.telemetry.isEmpty ? s.telemetry ?? .empty : o.telemetry, measured = telemetry.freshness(at: date) == .fresh
        let leased = leases.protectedPlotIDs
        let stale = telemetry.sampledAt.map { $0.addingTimeInterval(3600) < date } ?? false
        var successors = Set<String>(), leaseByJob = [String: SnapshotLease]()
        for job in [s.pending, s.cpuPending].joined() {
            for edge in DependencyEdge.parse(job.dependency) where edge.kind != .singleton { successors.insert(edge.jobID) }
        }
        for lease in s.leases ?? [] { if let id = lease.jobID { leaseByJob[id] = lease } }
        let timedReservations = Set((s.reservations ?? []).map(\.name))
        let reserved = Set((s.reservationNodes ?? [:]).lazy.filter { !timedReservations.contains($0.key) }.flatMap(\.value))
        var hosts: [String: (tier: RuinTier?, planned: Bool)] = [:]
        var census: [String: Census] = [:]
        for n in [s.nodes, s.cpuNodes].joined() {
            hosts[n.name] = (RuinTier.tier(for: n), n.plannedMaintenance && !n.cityOutage)
            guard nodeFresh, n.status != .unknown, let units = SiteFacts.units(n) else { continue }
            let stamp = nodeStamp
            let active = fresh ? (scape.allocations.activeByHost[n.name] ?? []) : []
            let users = active.contains { $0.user.isEmpty } ? nil : Set(active.lazy.map(\.user)).count
            var sample = Census(stamp: stamp, units: units, jobs: active, users: users)
            if let old = connected[n.name], stamp >= old.stamp, stamp <= old.stamp.addingTimeInterval(self.gap) {
                sample.latestStart = old.latestStart
                if stamp == old.stamp { sample.openingJob = old.openingJob; sample.arrivals = old.arrivals }
                else if units.allocated > 0 {
                    for job in active {
                        guard !old.jobs.contains(where: { $0.id == job.id && $0.submittedAt == job.submittedAt && $0.startTime == job.startTime })
                        else { continue }
                        if let start = job.startTime {
                            guard start >= old.stamp, start <= stamp else { continue }
                            sample.latestStart = max(sample.latestStart ?? start, start)
                        } else if old.units.allocated != 0 { continue }
                        sample.arrivals.insert(job.id)
                        if old.units.allocated == 0 && sample.openingJob == nil { sample.openingJob = job.id }
                    }
                }
            }
            census[n.name] = sample
        }
        connected = census
        func occupancy(_ p: CityPlot, _ tier: RuinTier?, fortified: Bool, jobEnd: Date?, slot: SlotTelemetry?) -> SiteState.Observation.Occupancy { let n = p.node
            if tier != nil || fortified { return tier?.dark == true ? .unavailable : .reserved }
            if p.facts.occupied { return .allocated }
            if leased.contains(p.id) || reserved.contains(n.name) { return .reserved }
            if p.mode == .closed { return .unavailable }
            guard !gap, p.mode == .vacant else { return .unknown }
            if p.isCivic { return p.facts.allocatedCompute == 0 ? .free : .unknown }
            guard p.gres?.used != nil, !n.gres.contains(where: { $0.profile == "mig" }) else { return .unknown }
            if jobEnd != nil, telemetry.isEmpty || measured, telemetry.nodes[n.name] == nil, n.gres.allSatisfy({ $0.used == 0 }) { return .free }
            guard slot?.isDeviceReading == true, let u = slot?.utilizationPercent else { return .unknown }
            return u == 0 ? .free : .unknown }
        var result = [String: SiteState.Observation](minimumCapacity: scape.plots.count), next: [Resource: Date] = [:], changed = false
        let calm = 1 - Curve.ss(0.08, 0.15, SiteState.queue(s))
        func since(_ date: Date) -> Double { stamp.timeIntervalSince(date) }
        for p in scape.plots { let n = p.node, id = Resource(host: n.name, device: p.isCivic ? nil : p.gpuIndex, type: p.gres?.gpuType), old = history[id]
            let elapsed = open[id].map(since)
            let slot = measured ? telemetry.nodes[n.name]?.reading(for: p) : nil
            let activity = SiteActivity(p, slot: slot)
            let dt = elapsed.flatMap { (0...self.gap).contains($0) ? $0 : nil } ?? 0
            let scheduled = queue.fortified(p.id)
            var row = old ?? History(), uncertain = true
            if row.health != nil, row.down == nil { (row.down, row.idle) = (row.idle, 0) } // v1 crashes aged in idle.
            if fresh, let host = hosts[n.name], stamp >= (row.verified ?? .distantPast), n.status != .unknown || host.tier != nil || host.planned {
                let jobEnd = n.status == .idle && (n.cpu?.allocated ?? 0) == 0 && !n.jobs.contains(where: \.holdsAllocation)
                    ? n.lastJobEnd.flatMap { $0 <= stamp ? $0 : nil } : nil
                let tier = scheduled && host.tier == .quarantined ? nil : host.tier
                let state = occupancy(p, tier, fortified: host.planned || scheduled, jobEnd: jobEnd, slot: slot)
                uncertain = state == .unknown
                if !uncertain && (elapsed != nil || row.verified != stamp) { next[id] = stamp }
                row.observe(state, tier, n, stamp, elapsed: dt, since: since, jobEnd: jobEnd)
                if let seed = seeds[p.id] { (row.idle, row.down) = (state == .free ? seed.idle : 0, tier == nil ? nil : seed.down) }
                row.fortified = host.planned ? true : nil }
            if let sample = census[n.name], sample.units.allocated > 0, sample.stamp > (row.lastHostAllocation ?? .distantPast) {
                row.lastHostAllocation = sample.stamp
            }
            if row != old { (history[id], changed) = (row, true) }
            let tier = row.health.flatMap(RuinTier.init(rawValue:)), fortified = tier?.dark != true && (row.fortified == true || scheduled)
            var site = SiteState.Observation(health: fortified ? nil : tier, occupancy: fortified ? .reserved : row.occupancy,
                lastConfirmedBusyAt: row.busy, lastVerifiedAt: row.verified, uncertain: uncertain, fortified: fortified)
            site.era = .init(node: p.node)
            // Missing samples may retain the previous verified reading; a positive
            // device measurement explicitly contradicts an earlier free reading.
            if site.uncertain, site.occupancy == .free, slot?.isDeviceReading == true,
               let utilization = slot?.utilizationPercent, utilization > 0 { site.occupancy = .unknown }
            if let current = census[n.name], current.stamp >= (row.verified ?? .distantPast) {
                let primary = scape.allocations.plotIDsByHost[n.name]?.first == p.id
                let local = p.isCivic ? current.units : .init(allocated: p.facts.occupied ? 1 : 0, total: 1)
                site.economy = .measured(current.units, local: local, frontage: primary,
                    history: n.allocationHistory, vacantSince: row.lastHostAllocation,
                    operational: tier == nil && !fortified && site.occupancy != .reserved && !gap)
                site.latestObservedStart = current.latestStart
                if primary && site.economy.powered {
                    site.openingJob = current.openingJob
                    site.arrivals = current.arrivals
                    site.customers = current.jobs.map { job in
                        let key = "customer-\(p.id)-\(job.id)-\(String(describing: job.submittedAt))-\(String(describing: job.startTime))"
                        return .init(id: key, jobID: job.id)
                    }
                }
                if fresh, s.jobsScope != "owned_running_gpu", current.units.allocated == 0 || !current.jobs.isEmpty {
                    site.activeJobs = current.jobs.count; site.activeUsers = current.users
                }
            }
            let prior = durations[id]
            site.axes = prior ?? .zero
            if site.occupancy == .free { site.verifiedIdle = row.idle }
            if let down = row.down { site.axes[.down].seed(down) }
            else if !uncertain { site.axes[.down].step(x: 0, dt: dt, wake: 3600) }
            site.axes[.hazard] = world[p.id]?.hazard ?? .init()
            if !uncertain {
                let job = scape.allocations.sites[p.id]?.jobs.first
                let bindings = job.flatMap { scape.allocations.byJobID[$0.id] }
                let host = measured && !p.isCivic ? telemetry.nodes[n.name] : nil
                let device = slot?.isDeviceReading == true ? host?.device(at: p.gpuIndex - 1) : nil
                var deep = SlotEvidence(device: device, host: host, node: n, job: job,
                    lease: job.flatMap { leaseByJob[$0.id] }, successor: job.map { successors.contains($0.id) } ?? false,
                    multiHost: (bindings?.count ?? 0) > 1, slots: bindings?.first(where: { $0.host == n.name })?.plotIDs.count ?? 1,
                    stale: stale, since: since)
                if let rate = deep.writes {
                    let prior = writeEMA[id] ?? rate, ema = prior + (rate - prior) * Curve.lag(dt, 900)
                    writeEMA[id] = ema
                    deep.pulse = Curve.ss(2, 6, rate / max(1e6, ema))
                } else if job == nil { writeEMA[id] = nil }
                site.updateDurations(node: n, activity: activity, elapsed: dt, since: since,
                    reservation: scheduled ? queue.reservations[p.id]?.start : nil,
                    pending: queue.demand[p.id], calm: calm, cold: prior == nil, deep: deep)
                durations[id] = site.axes
            }
            result[p.id] = site
            record(p, site, activity)
        }
        (open, seeds) = (next, [:])
        if changed, let defaults, let key, let data = try? PropertyListEncoder().encode(history) { defaults.set(data, forKey: key) }
        return result } }
enum BindingConfidence: String, Sendable { case schedulerConfirmed = "Scheduler confirmed", deterministicEstimate = "Estimated placement", hostOnly = "Host only"
    var label: String { rawValue } }
struct Allocation: Equatable, Sendable { let jobID, host: String, plotIDs: [String], deviceIndices: [Int], binding: BindingConfidence }
struct AllocationLedger: Equatable, Sendable {
    struct Site: Equatable, Sendable { let jobs: [ClusterJob], mode: SiteState.Mode, binding: BindingConfidence
        var resource: GPUResource? }
    private(set) var byJobID: [String: [Allocation]] = [:], sites: [String: Site] = [:], plotIDsByHost: [String: [String]] = [:], jobs: [ClusterJob] = []
    private(set) var activeByHost: [String: [ClusterJob]] = [:]
    func anchors(for jobID: String) -> [String] { byJobID[jobID]?.compactMap { $0.plotIDs.first } ?? [] }
    func primaryPlotID(for jobID: String) -> String? { byJobID[jobID]?.first { !$0.plotIDs.isEmpty }?.plotIDs.first }
    fileprivate func curbJobs(at id: String) -> Set<String> { Set((sites[id]?.jobs ?? []).lazy.filter { CityVehicleSystem.occupiesCurb($0) && primaryPlotID(for: $0.id) == id }.map(\.id)) }
    init(snapshot: ClusterSnapshot, previous: AllocationLedger? = nil) {
        let nodes = (snapshot.nodes + snapshot.cpuNodes).sorted { $0.name < $1.name }
        var unique: [String: ClusterJob] = [:], hosts: [String: Set<String>] = [:], assigned: [String: [ClusterJob]] = [:]
        for n in nodes { for j in n.jobs { if unique[j.id] == nil { (unique[j.id], hosts[j.id]) = (j, SlurmParser.expandNodeList(j.nodeList)) }
            hosts[j.id, default: []].insert(n.name)
        } }
        jobs = unique.values.filter(\.holdsAllocation).sorted { $0.id < $1.id }
        for job in jobs { for host in hosts[job.id] ?? [] { assigned[host, default: []].append(job) } }
        activeByHost = assigned
        for n in nodes { let ids = CityAtlasLayout.plotIDs(for: n), active = assigned[n.name] ?? []
            plotIDsByHost[n.name] = ids
            if n.kind == .cpu, let id = ids.first {
                sites[id] = .init(jobs: active, mode: SiteFacts.mode(for: n, jobsHeld: !active.isEmpty), binding: .hostOnly)
                for j in active { byJobID[j.id, default: []].append(.init(jobID: j.id, host: n.name, plotIDs: ids, deviceIndices: [], binding: .hostOnly)) }
            } else { assign(n, ids, active, previous) } } }
    private struct Slot { let group: Int
        var owner: Int?, physical = false
        var claimed: Bool { physical || owner != nil } }
    private mutating func assign(_ n: ClusterNode, _ ids: [String], _ jobs: [ClusterJob], _ previous: Self?) {
        var slots = [Slot](), left = n.gres.map { min($0.count, max(0, $0.used ?? 0)) }, claims: [(job: Int, type: String?, count: Int)] = []
        slots.reserveCapacity(ids.count)
        for (i, g) in n.gres.enumerated() { slots.append(contentsOf: repeatElement(Slot(group: i), count: max(0, g.count))) }
        func matches(_ type: String?, _ i: Int) -> Bool { guard let type, !type.isEmpty else { return true }
            let g = n.gres[slots[i].group]
            return g.matches(type) || g.profile != "other" && g.profile != "mig" && GPUHardwareProfile.lookup(type).profile == g.profile }
        // A sampled GPU index is useful only on a topology with a provable
        // physical index space. Reject conflicting observations as a set;
        // the ordinary aggregate allocator below still owns the exact count.
        func validatedIndices() -> [Int: [Int]] {
            guard n.gres.count == 1, n.gres[0].profile != "mig", let used = n.gres[0].used,
                  used > 0, used <= slots.count else { return [:] }
            var seen = Set<Int>(), result: [Int: [Int]] = [:]
            for (j, job) in jobs.enumerated() {
                if let existing = job.allocatedGPUs?[n.name] {
                    for i in existing.compactMap(\.index) where !seen.insert(i).inserted { return [:] }
                    continue
                }
                guard let indices = job.gpuIndices?[n.name] else { continue }
                guard !indices.isEmpty, indices.count <= used,
                      job.gpuRequests?.allSatisfy({ matches($0.type, 0) }) != false else { return [:] }
                let hosts = SlurmParser.expandNodeList(job.nodeList)
                guard hosts.contains(n.name), hosts.count == 1 ? job.requestedGPUCount == indices.count :
                        (job.requestedGPUCount.map { $0 >= indices.count } == true) else { return [:] }
                for i in indices where !slots.indices.contains(i) || !seen.insert(i).inserted { return [:] }
                result[j] = indices
            }
            return seen.count <= used ? result : [:]
        }
        let sampled = validatedIndices()
        for (j, job) in jobs.enumerated() {
            if let indices = sampled[j] {
                for i in indices { slots[i].owner = j; slots[i].physical = true; left[slots[i].group] -= 1 }
            } else if let devices = job.allocatedGPUs?[n.name] { for d in devices {
                if let i = d.index { guard ids.indices.contains(i), matches(d.type, i) else { continue }
                    if !slots[i].physical { left[slots[i].group] -= 1 }
                    slots[i] = Slot(group: slots[i].group, owner: slots[i].physical ? nil : j, physical: true)
                } else { claims.append((j, d.type, 1)) }
            } } else if let requests = job.gpuRequests { for r in requests where r.count > 0 { claims.append((j, r.type, r.count)) } } else if job.queueKind == .gpu { claims.append((j, nil, 1)) }
        }
        // Constrained jobs first. Retain prior owners before filling unused capacity.
        claims.sort { ($0.type == nil ? 1 : 0, $0.job, $0.type ?? "") < ($1.type == nil ? 1 : 0, $1.job, $1.type ?? "") }
        for retain in [true, false] where !retain || previous != nil { for c in claims.indices where claims[c].count > 0 {
            let claim = claims[c]
            for i in ids.indices where !slots[i].claimed { let group = slots[i].group
                guard left[group] > 0, !retain || previous?.sites[ids[i]]?.jobs.first?.id == jobs[claim.job].id, matches(claim.type, i) else { continue }
                (slots[i].owner, left[group], claims[c].count) = (claim.job, left[group] - 1, claims[c].count - 1)
                if claims[c].count == 0 { break } }
        } }
        var owners = Array(repeating: (plots: [String](), devices: [Int]()), count: jobs.count)
        for (i, id) in ids.enumerated() {
            let s = slots[i], g = n.gres[s.group], used = s.claimed || left[s.group] > 0
            if let j = s.owner {
                owners[j].plots.append(id)
                if s.physical { owners[j].devices.append(i) } } else if !s.physical && used { left[s.group] -= 1 }
            let mode = SiteFacts.mode(for: n, slotUsed: used ? true : g.used == nil ? nil : false)
            sites[id] = .init(jobs: s.owner.map { [jobs[$0]] } ?? [], mode: mode, binding: s.owner == nil ? .hostOnly : s.physical ? .schedulerConfirmed : .deterministicEstimate, resource: g)
        }
        for (job, owner) in zip(jobs, owners) {
            let binding: BindingConfidence = owner.plots.isEmpty ? .hostOnly : owner.plots.count == owner.devices.count ? .schedulerConfirmed : .deterministicEstimate
            byJobID[job.id, default: []].append(.init(jobID: job.id, host: n.name, plotIDs: owner.plots, deviceIndices: owner.devices, binding: binding)) }
    } }
private extension GPUResource { func matches(_ type: String) -> Bool { profile.caseInsensitiveCompare(type) == .orderedSame || gpuType.caseInsensitiveCompare(type) == .orderedSame } }
struct CityLeaseLedger: Sendable {
    struct Entry: Sendable { let row: HarnessLeaseRow, plotID: String?, hasSuccessor: Bool
        var isAcquiring: Bool { ["acquiring", "pending", "submitted"].contains(row.state?.lowercased() ?? "") }
        func warning(at date: Date) -> Date? { row.expiresAt.flatMap { !hasSuccessor && $0 > date && $0.timeIntervalSince(date) <= CityLeaseLedger.warningWindow ? $0 : nil } } }
    static let warningWindow = 1_800.0, empty = Self()
    private(set) var entries: [String: Entry] = [:], protectedPlotIDs: Set<String> = []
    private init() {}
    func nextBoundary(after date: Date) -> Date? {
        entries.values.lazy.compactMap { e -> Date? in
            guard let expiry = e.row.expiresAt, expiry > date else { return nil }
            let start = expiry.addingTimeInterval(-Self.warningWindow)
            return !e.hasSuccessor && start > date ? start : expiry
        }.min() }
    private static let inactive: Set<String> = ["closed", "completed", "expired", "failed", "cancelled", "canceled", "retired", "released", "terminal"]
    init(observation o: WorldObservation, allocations a: AllocationLedger, at date: Date) {
        let s = o.snapshot
        var closed = Set((s.staleLeases ?? []).map(\.id)), rows: [String: HarnessLeaseRow] = [:], successors = Set<String>()
        for r in HarnessLeaseRow.rows(leases: o.harness, board: o.board) { if r.isStale { closed.insert(r.id) }
            rows[r.id] = r }
        for l in o.harness?.leases ?? [] where l.successorJobID?.isEmpty == false { successors.insert(l.id) }
        for l in s.leases ?? [] { if l.successorJobID?.isEmpty == false { successors.insert(l.id) }
            var r = rows[l.id] ?? HarnessLeaseRow(id: l.id)
            (r.jobID, r.profile, r.node, r.state, r.expiresAt) = (l.jobID ?? r.jobID, l.profile ?? r.profile, l.node ?? r.node, l.state, l.expiresAt ?? r.expiresAt)
            rows[l.id] = r }
        for e in o.hubEvents { guard let id = e.leaseID else { continue }
            if e.type == .leaseClosed { closed.insert(id) }
            guard e.type == .leaseExpiring else { continue }
            var r = rows[id] ?? HarnessLeaseRow(id: id)
            (r.node, r.profile, r.jobID, r.state) = (r.node ?? e.node, r.profile ?? e.profile, r.jobID ?? e.jobID, r.state ?? e.state)
            r.expiresAt = r.expiresAt ?? e.expiresAt ?? e.remainingSeconds.map { (e.observedAt ?? s.generatedAt).addingTimeInterval(Double($0)) }
            rows[id] = r }
        func order(_ r: HarnessLeaseRow) -> (Int, String) { (r.jobID.flatMap(a.primaryPlotID) == nil ? 1 : 0, r.id) }
        let active = rows.values.filter { !closed.contains($0.id) && !Self.inactive.contains($0.state?.lowercased() ?? "") && $0.expiresAt.map { $0 > date } != false }
        for r in active.sorted(by: { order($0) < order($1) }) {
            let assigned = r.jobID.flatMap { a.byJobID[$0] } ?? [], known = r.node.map(SlurmParser.expandNodeList) ?? [], hosts = known.isEmpty ? Set(assigned.map(\.host)) : known
            let mapped = assigned.filter { hosts.isEmpty || hosts.contains($0.host) }.flatMap(\.plotIDs)
            var anchor = mapped.first
            if !mapped.isEmpty { protectedPlotIDs.formUnion(mapped) } else {
                func rank(_ id: String) -> Int { let site = a.sites[id], use = site?.mode == .lit && site?.jobs.isEmpty == true ? 0 : site?.mode == .vacant ? 1 : 2
                    return use + (protectedPlotIDs.contains(id) ? 3 : 0) }
                anchor = hosts.sorted().flatMap { a.plotIDsByHost[$0] ?? [] }.filter { id in r.profile.flatMap { a.sites[id]?.resource?.matches($0) } ?? true }.min { rank($0) < rank($1) }
                if let anchor { protectedPlotIDs.insert(anchor) } }
            entries[r.id] = .init(row: r, plotID: anchor, hasSuccessor: successors.contains(r.id)) } } }
private extension SiteState {
    @inline(__always) func building(at slot: Int) -> SiteState.Building? { buildings.indices.contains(slot) ? buildings[slot] : nil }
}
struct WorldObservation: Equatable, Sendable {
    var snapshot: ClusterSnapshot, telemetry: GPUTelemetrySnapshot = .empty, harness: HarnessLeaseStatus? = nil, board: BoardBrief? = nil, hubEvents: [HubWatchEvent] = [], router: RouterState? = nil
    var crashes: [Crash] = [], kaijuStrike = false, islandDrill = false
    func hasSameContent(as previous: WorldObservation) -> Bool { var current = self
        current.snapshot.generatedAt = previous.snapshot.generatedAt
        return current == previous } }
struct StampedWorldEvent: Equatable, Sendable { let event: ClusterWorldEvent, date: Date }
enum ClusterWorldEvent: Equatable, Sendable {
    case jobQueued(job: PendingJob), jobStarted(job: ClusterJob, plotIDs: [String], fromQueue: Bool, isOwn: Bool)
    case jobCompleted(job: ClusterJob, plotIDs: [String], confirmed: Bool, isOwn: Bool, celebrate: Bool)
    case jobFailedOrCancelled(job: ClusterJob, plotIDs: [String], state: String), departedUnknown(job: ClusterJob, plotIDs: [String])
    case nodeThermalHot(plotID: String, tempC: Double, utilPct: Double?), leaseAcquired(leaseID: String, plotID: String?)
    case nodeStateChanged(plotID: String, from: NodeStatus, to: NodeStatus, stateLabel: String)
    case weatherTierChanged(from: WeatherTier, to: WeatherTier)
    var inMythicMemory: Bool {
        switch self {
        case .jobStarted, .jobCompleted, .jobFailedOrCancelled, .nodeStateChanged, .jobQueued: true
        default: false } }
    static func diff(previous: WorldObservation?, current: WorldObservation, identity: ClusterIdentity,
        at date: Date, previousAt: Date? = nil, previousAllocations: AllocationLedger? = nil, currentAllocations: AllocationLedger? = nil,
        previousLeases: CityLeaseLedger? = nil, currentLeases: CityLeaseLedger? = nil) -> [Self] { guard let previous else { return [] }
        func nodes(_ s: ClusterSnapshot) -> [String: ClusterNode] { var result: [String: ClusterNode] = [:]
            for list in [s.nodes, s.cpuNodes] { for n in list { result[n.name] = n } }
            return result }
        func pending(_ s: ClusterSnapshot) -> Set<String> { Set(s.pending.lazy.map(\.id)).union(s.cpuPending.lazy.map(\.id)) }
        let old = previous.snapshot, s = current.snapshot, prior = previousAt ?? old.generatedAt, oldNodes = nodes(old), newNodes = nodes(s)
        let before = previousAllocations ?? .init(snapshot: old), after = currentAllocations ?? .init(snapshot: s, previous: before)
        let oldJobs = Dictionary(uniqueKeysWithValues: before.jobs.lazy.map { ($0.id, $0) }), active = Set(after.jobs.lazy.map(\.id)), priorQueue = pending(old), waiting = pending(s)
        var events: [Self] = [], seen = priorQueue, terminal: [String: String]?
        for list in [s.pending, s.cpuPending] { for j in list where seen.insert(j.id).inserted { events.append(.jobQueued(job: j)) } }
        for j in after.jobs where j.state == "RUNNING" && oldJobs[j.id]?.state != "RUNNING" {
            events.append(.jobStarted(job: j, plotIDs: after.anchors(for: j.id), fromQueue: priorQueue.contains(j.id), isOwn: identity.isOwn(j.user))) }
        let canInfer = !s.hasMissingHubSchedulerData && s.jobsScope == old.jobsScope && (s.queuePublished || !old.queuePublished)
        for j in before.jobs where !waiting.contains(j.id) && !active.contains(j.id) {
            guard let assigned = before.byJobID[j.id] else { continue }
            if terminal == nil { terminal = terminalStates(current) }
            let ids = before.anchors(for: j.id)
            if let state = terminal?[j.id] { events.append(state == "COMPLETED" ? .jobCompleted(job: j, plotIDs: ids, confirmed: true, isOwn: identity.isOwn(j.user), celebrate: true)
                : .jobFailedOrCancelled(job: j, plotIDs: ids, state: state)) }
            else if canInfer, assigned.allSatisfy({ (newNodes[$0.host]?.status ?? .unknown) != .unknown }) { events.append(.departedUnknown(job: j, plotIDs: ids)) }
        }
        let fresh = current.telemetry.freshness(at: date) == .fresh, measured = previous.telemetry.freshness(at: prior) == .fresh, hot = SiteActivity.hotCelsius
        for (name, n) in newNodes.sorted(by: { $0.key < $1.key }) {
            let ids = after.plotIDsByHost[name] ?? []
            if let old = oldNodes[name], old.status != n.status || old.state != n.state || old.stateLabel != n.stateLabel {
                for id in ids { events.append(.nodeStateChanged(plotID: id, from: old.status, to: n.status, stateLabel: n.stateLabel)) } }
            guard fresh, let telemetry = current.telemetry.nodes[name], n.kind == .gpu, !n.gres.contains(where: { $0.profile == "mig" }) else { continue }
            for (i, id) in ids.enumerated() { guard let d = telemetry.device(at: i), let t = d.temperatureCelsius, t >= hot else { continue }
                if measured, let last = previous.telemetry.nodes[name]?.device(at: i)?.temperatureCelsius, last >= hot { continue }
                events.append(.nodeThermalHot(plotID: id, tempC: t, utilPct: d.utilizationPercent)) } }
        let first = previousLeases ?? .init(observation: previous, allocations: before, at: prior), last = currentLeases ?? .init(observation: current, allocations: after, at: date)
        for (id, e) in last.entries.sorted(by: { $0.key < $1.key }) where !e.isAcquiring && first.entries[id]?.isAcquiring != false {
            events.append(.leaseAcquired(leaseID: id, plotID: e.plotID)) }
        return events }
    private static func terminalStates(_ o: WorldObservation) -> [String: String] {
        var result: [String: String] = [:]
        func record(_ id: String?, _ raw: String?) {
            if let id, let code = raw?.uppercased().split(whereSeparator: { $0 == "+" || $0.isWhitespace }).first, SlurmParser.terminalCodes.contains(code) { result[id] = String(code) } }
        if let states = o.snapshot.terminalStates, o.snapshot.queuePublished, !o.snapshot.hasMissingHubSchedulerData {
            for (id, state) in states { record(id, state) } }
        for n in o.snapshot.nodes + o.snapshot.cpuNodes { for j in n.jobs where !j.holdsAllocation { record(j.id, j.state) } }
        for l in o.harness?.leases ?? [] { record(l.jobID, l.schedulerState) }
        for l in [o.snapshot.leases ?? [], o.snapshot.staleLeases ?? []].joined() { record(l.jobID, l.jobState) }
        for e in o.hubEvents where e.type == .jobTerminal { record(e.jobID, e.state) }
        return result } }
/// One publication per observation. Inventory, sensor evidence, cues and world signals
/// all consume the same slot and the same pair of reservation/lease ledgers.
struct ClusterState: Sendable {
    var vitals = ClusterVitals(), signals = CityMythicSignals(), mood = ClusterMood.calm
    var evidence = DeviceEvidence(), telemetry = CityTelemetryDirectives.empty
    var sites: [String: SiteState.Observation] = [:], roads: [String: Wear] = [:]
    var links: [WorldField.Conduit] = []
    var reclaimed = Set<String>(), vacancies = Set<String>(), ownIDs: [String] = [], civicIDs: [String] = []
    var stages: [String: Int] = [:]

    static func build(scape: CityScape, observation: WorldObservation, identity: ClusterIdentity, lifecycle: SiteLifecycleLedger,
                      clusterID: String, date: Date, tier: WeatherTier, previous: DeviceEvidence, leases: CityLeaseLedger,
                      queue: QueueLedger, world: [String: SiteState], fresh: GPUTelemetryFreshness, layoutChanged: Bool) -> Self {
        var state = Self(), mood = ClusterMood.Builder(count: scape.plots.count), score: Float = 0
        state.vitals.pendingJobs = queue.gpu.count
        let telemetry = observation.telemetry
        let cues = CityTelemetryDirectives.reduce(scape: scape, telemetry: telemetry, fresh: fresh, date: date,
                observation: observation, identity: identity, leases: leases, queueLedger: queue) { emit in
            let sites = lifecycle.reconcile(scape: scape, observation: observation, clusterID: clusterID, date: date,
                    leases: leases, queue: queue, world: world) { p, site, activity in
                let id = p.id, node = mood.record(p, identity: identity, activity: activity)
                state.evidence.record(p, activity.slot, sample: telemetry.sampledAt, previous: previous)
                state.signals.record(p, site)
                CityWorldDirector.KaijuLure.consider(p, node, burn: site.axes[.burn], score: &score, best: &state.signals.thermal)
                let wear = site.surfaceWear
                if wear > 0 { state.roads[id] = wear }
                if wear.shellLost { state.reclaimed.insert(id) }
                if !p.isCivic && site.reclaimed { state.vacancies.insert(id) }
                if p.isCivic {
                    if layoutChanged { state.civicIDs.append(id) }
                } else {
                    if layoutChanged { state.stages[id] = CityDensity.stage(for: p.node) }
                    if node.hasOwnJob && p.facts.jobs.contains(where: { $0.state == "RUNNING" && identity.isOwn($0.user) }) { state.ownIDs.append(id) }
                    switch p.mode {
                    case .vacant: state.vitals.totalGPUs += 1
                    case .lit, .half: state.vitals.totalGPUs += 1; state.vitals.usedGPUs += 1
                    default: break
                    }
                }
                emit(p, node, state.evidence.stalledPlotIDs.contains(id))
            }
            state.sites = sites
        }
        state.telemetry = cues
        let source = telemetry.isEmpty ? observation.snapshot.telemetry ?? .empty : telemetry
        state.links = WorldField.Conduit.links(scape: scape, sites: state.sites, telemetry: source)
        state.ownIDs.sort()
        let totals = state.vitals
        state.vitals.allocationFraction = Double(totals.usedGPUs) / Double(max(1, totals.totalGPUs))
        state.mood = mood.finish(load: state.vitals.allocationFraction, tier: tier)
        (state.signals.totalGPUs, state.signals.usedGPUs, state.signals.pendingGPU) = (totals.totalGPUs, totals.usedGPUs, totals.pendingJobs)
        return state
    }
}
struct DeviceEvidence: Sendable {
    private struct Run: Sendable { let jobID: String, startTime: Date?, first: Date
        var last: Date, count = 1
        var stalled: Bool { count >= 3 && last.timeIntervalSince(first) >= 30 } }
    private var runs: [String: Run] = [:]
    private(set) var stalledPlotIDs = Set<String>()
    mutating func record(_ p: CityPlot, _ slot: SlotTelemetry?, sample: Date?, previous: Self) {
            guard let sample, !p.isCivic, let s = slot, s.isDeviceReading else { return }
            guard p.mode == .lit, p.bindingConfidence == .schedulerConfirmed || p.gpuCount == 1,
                  let j = p.facts.jobs.first, j.state == "RUNNING",
                  let used = s.memoryUsedMiB, let total = s.memoryTotalMiB, used.isFinite, total > 0, used >= 0.9 * total,
                  let u = s.utilizationPercent, (0...100).contains(u) else { return }
            var run = Run(jobID: j.id, startTime: j.startTime, first: sample, last: sample)
            if let old = previous.runs[p.id], old.jobID == j.id, old.startTime == j.startTime, (0...GPUTelemetrySnapshot.freshWindow).contains(sample.timeIntervalSince(old.last)) {
                guard sample == old.last || u < (old.stalled ? 20 : 10) else { return }
                run = old
                if sample > old.last { (run.last, run.count) = (sample, old.count + 1) } } else if u >= 10 { return }
            runs[p.id] = run
            if u == 0 || run.stalled { stalledPlotIDs.insert(p.id) } } }
struct QueueLedger: Equatable, Sendable {
    struct Demand: Equatable, Sendable { var pressure = 0.0, oldest: Date? }
    private(set) var demand: [String: Demand] = [:]
    enum Size: Equatable, Sendable { case single, tandem, heavy, distributed }
    enum Wait: Equatable, Sendable { case arriving, boarding, moderate, starved, held, locked }
    struct Entry: Equatable, Sendable {
        let job: PendingJob, plotIDs: [String], primaryHost: String?, position: Int, size: Size, isHighway, boarding: Bool
        var scope: String { primaryHost ?? "Shared stop · \(job.partition ?? "unspecified partition")" }
        var primaryPlotID: String? { primaryHost == nil ? nil : plotIDs.first }
        var trailers: Int { switch size { case .single: 0; case .tandem: 1; case .heavy, .distributed: 2 } }
        fileprivate static func held(_ key: String) -> Bool { key.hasPrefix("dependency") || key.hasPrefix("jobheld") }
        func wait(at date: Date) -> Wait { let reason = Self.reasonKey(job)
            if Self.held(reason) { return .held }
            if boarding { return .boarding }
            let age = job.submittedAt.map { date.timeIntervalSince($0) } ?? 0
            if age > 7_200 { return .locked }
            if age > 1_800 || reason.hasPrefix("priority") || reason.hasPrefix("reqnodenotavail") { return .starved }
            return age >= 300 ? .moderate : .arriving }
        fileprivate static func reasonKey(_ j: PendingJob) -> String {
            j.reason.trimmingCharacters(in: CharacterSet(charactersIn: " ()")).lowercased() } }
    struct Reservation: Equatable, Sendable {
        enum Phase: Int, Equatable, Sendable { case upcoming, active, fortified }
        let name: String, start, end: Date, phase: Phase
        // Duration changes the number of rails, not whether entry is barred.
        var locksSite: Bool { phase != .upcoming }
        var title: String { phase == .fortified ? "Fortified reservation" : phase == .active ? "Active reservation" : "Reservation" }
    }
    static let empty = Self()
    struct FullNodeBlocker: Equatable, Sendable { let jobID, host: String, profile: String?, queued, requested, free, total: Int
        var text: String { let need = requested == total ? "full node" : "\(requested) GPUs on one node"
            return "\(queued) queued (\(requested)g) · waiting for \(need) (\(free)/\(total) free)" } }
    private struct Target: Hashable { let host, profile: String? }
    private var blockers: [FullNodeBlocker] = []
    func fullNodeBlocker(for plot: CityPlot) -> FullNodeBlocker? { guard !plot.isCivic else { return nil }
        return blockers.first { $0.host == plot.node.name && ($0.profile == nil || $0.profile == plot.gres?.profile) } }
    func sharedStop(for plot: CityPlot) -> (rows: Int, typed: Int, generic: Int)? {
        let node = plot.node, resource = plot.gres
        var rows = 0, typed = 0, generic = 0
        for entry in (plot.isCivic ? cpu : gpu) where entry.primaryHost == nil {
            if let partition = entry.job.partition, !node.partitions.isEmpty,
               !node.partitions.contains(where: { $0.caseInsensitiveCompare(partition) == .orderedSame }) { continue }
            rows += 1
            if let resource {
                let requested = Self.profiles(entry.job)
                if requested.contains(resource.profile) { typed += 1 }
                if requested.isEmpty { generic += 1 }
            }
        }
        return rows > 0 ? (rows, typed, generic) : nil
    }
    private static func reservationHosts(_ s: ClusterSnapshot) -> [String: Set<String>] {
        var named = s.reservationNodes ?? [:]
        for r in s.reservations ?? [] where r.end > r.start { named[r.name, default: []].formUnion(r.nodes) }
        return named }
    private static func profiles(_ job: PendingJob) -> Set<String> {
        Set((job.gpuRequests ?? []).lazy.filter { $0.count > 0 }.compactMap { $0.type.map { GPUHardwareProfile.lookup($0).profile } }) }
    private static func explicitHosts(_ j: PendingJob, _ named: [String: Set<String>]) -> Set<String> {
        if let required = j.reqNodes, !required.isEmpty { return required }
        if let forecast = j.schedNodes, !forecast.isEmpty { return forecast }
        let reserved = j.reservation?.split(separator: ",").reduce(into: Set<String>()) {
            $0.formUnion(named[$1.trimmingCharacters(in: .whitespaces)] ?? [])
        } ?? []
        return reserved.isEmpty ? j.nodeList.map(SlurmParser.expandNodeList) ?? [] : reserved }
    static func fullNodeBlockers(snapshot s: ClusterSnapshot, gpu jobs: [PendingJob]) -> [FullNodeBlocker] {
        fullNodeBlockers(nodes: s.nodes, jobs: jobs, named: reservationHosts(s)) }
    private static func fullNodeBlockers(nodes: [ClusterNode], jobs: [PendingJob], named: [String: Set<String>]) -> [FullNodeBlocker] {
        guard !jobs.isEmpty, nodes.contains(where: { $0.freeGPUCount > 0 && $0.allocatedGPUCount > 0 }) else { return [] }
        var queue: [Target: (head: PendingJob, count: Int)] = [:], order: [Target] = [], seen = Set<String>()
        for job in jobs where seen.insert(job.id).inserted && (job.requestedNodes ?? 1) <= 1 {
            let hosts = explicitHosts(job, named), profiles = Self.profiles(job)
            guard hosts.count <= 1, profiles.count <= 1, !hosts.isEmpty || !profiles.isEmpty else { continue }
            let target = Target(host: hosts.first, profile: profiles.first)
            if queue[target] == nil { order.append(target) }
            queue[target, default: (job, 0)].count += 1 }
        // A named node and its hardware tiers overlap; unrelated tiers have independent heads.
        var claimed: [String: Set<String?>] = [:], result: [FullNodeBlocker] = []
        for target in order { guard let (head, queued) = queue[target] else { continue }
            let requested = head.requestedGPUCount ?? 0, held = Entry.held(Entry.reasonKey(head))
            var blocked: [FullNodeBlocker] = [], canFit = false
            for node in nodes where node.acceptsAllocations && !node.plannedMaintenance && (target.host == nil || target.host == node.name) {
                var free = 0, total = 0, unknown = 0
                for gpu in node.gres where target.profile == nil || gpu.profile == target.profile {
                    total += gpu.count
                    if let available = gpu.free { free += available } else { unknown += gpu.count } }
                guard total > 0 else { continue }
                let earlier = claimed[node.name, default: []].contains(nil) ||
                    (target.profile == nil ? !claimed[node.name, default: []].isEmpty : claimed[node.name, default: []].contains(target.profile))
                claimed[node.name, default: []].insert(target.profile)
                canFit = canFit || free + unknown >= requested
                if !held, !earlier, unknown == 0, free > 0, free < requested, requested <= total {
                    blocked.append(.init(jobID: head.id, host: node.name, profile: target.profile,
                                         queued: queued, requested: requested, free: free, total: total)) } }
            if !canFit { result.append(contentsOf: blocked) } }
        return result }
    private(set) var gpu: [Entry] = [], cpu: [Entry] = [], highway: [Entry] = [], entries: [String: Entry] = [:]
    private(set) var highwaySlots = 0
    private(set) var reservations: [String: Reservation] = [:], closedPlotIDs = Set<String>()
    private var depths: [String: Int] = [:], stagedDepths: [String: Int] = [:], candidates = Set<String>(), handoffs = Set<String>()
    private(set) var stagingLeads: [String: Entry] = [:], convoys: [Entry] = [], nextBoundary: Date?
    private var cpuBoatEntries: [Entry] = []
    func stagingDepth(_ id: String) -> Int { stagedDepths[id] ?? 0 }

    func depth(_ plotID: String) -> Int { depths[plotID] ?? 0 }
    func hasHandoffCandidate(_ plotID: String) -> Bool { candidates.contains(plotID) && !reserved(plotID) }
    func handoff(_ plotID: String) -> Bool { handoffs.contains(plotID) }
    func reserved(_ plotID: String) -> Bool { reservations[plotID].map { $0.phase != .upcoming } ?? false }
    func fortified(_ plotID: String) -> Bool { closedPlotIDs.contains(plotID) }
    private init() {}
    struct Mooring { let entry: Entry, foot: CityWorldAnchor, own: Bool
        var hull: CGRect { let size = CityScale.Watercraft.rowboat
            return CGRect(x: foot.x - size.length / 2, y: foot.y - size.width / 2, width: size.length, height: size.width) } }
    // Upstream on the west bank, opposite the ferry dock and short of the bridge.
    private static let riverBerths = CityScape.riverStations.filter { (0.04...0.30).contains($0.s) }.map { CGPoint(x: $0.x + $0.west / 2, y: $0.y) }
    func moorings(canyon: CanyonTerrain?, time: Double, identity: ClusterIdentity, avoidance: WorldSpace.Hazards.Current? = nil) -> [Mooring] {
        guard !cpuBoatEntries.isEmpty else { return [] }
        let pads = canyon?.landingSites.values.map(\.sweptFootprint) ?? []
        var boats: [Mooring] = [], river = 0
        for (i, entry) in cpuBoatEntries.enumerated() {
            let own = identity.isOwn(entry.job.user), bob = 0.055 * Motion.wave(time, hz: 1.85 / (2 * .pi), phase: Double(i))
            func berth(_ p: CGPoint, _ z: CGFloat) -> Mooring? {
                let boat = Mooring(entry: entry, foot: .init(x: p.x, y: p.y, z: z + bob), own: own), hull = boat.hull
                return pads.contains(where: hull.intersects) || boats.contains(where: { hull.intersects($0.hull) }) ? nil : boat }
            if let canyon, let pad = entry.primaryPlotID.flatMap({ canyon.landingSites[$0]?.sweptFootprint }) {
                let count = 1 + Int((pad.width - 4) / 3.2), x = pad.minX + 2 + CGFloat(entry.position % count) * 3.2
                if let boat = berth(.init(x: x, y: pad.maxY + 1.6), CanyonTerrain.waterZ),
                   boat.hull.cityCorners.allSatisfy({ canyon.waterSurface(at: $0) != nil }) {
                    boats.append(boat); continue } }
            while river < Self.riverBerths.count { let p = Self.riverBerths[river]
                river += 1
                if let boat = berth(avoidance?.position(p, bankClearance: 3) ?? p, CityWaterline.surfaceZ) { boats.append(boat); break } } }
        return boats }
    init(snapshot s: ClusterSnapshot, scape: CityScape, date: Date) {
        let allocations = scape.allocations, hosts = allocations.plotIDsByHost
        var ranks: [String: Int] = [:], cpuRank = 0
        let named = Self.reservationHosts(s), gpuJobs = s.gpuPending
        blockers = Self.fullNodeBlockers(nodes: s.nodes, jobs: gpuJobs, named: named)
        func observe(_ boundary: Date) { if boundary > date { nextBoundary = min(nextBoundary ?? boundary, boundary) } }
        for r in s.reservations ?? [] where r.end > r.start { guard date < r.end else { continue }
            let lead = r.start.addingTimeInterval(-21_600)
            if date < lead { observe(lead); continue }
            observe(r.start)
            observe(r.end)
            let phase: Reservation.Phase = date < r.start ? .upcoming : r.end.timeIntervalSince(r.start) >= 14_400 || r.nodes.count > 1 ? .fortified : .active
            for host in r.nodes { for id in hosts[host] ?? [] {
                if let old = reservations[id], (old.phase.rawValue, r.start, old.name) >= (phase.rawValue, old.start, r.name) { continue }
                reservations[id] = .init(name: r.name, start: r.start, end: r.end, phase: phase)
            } } }
        closedPlotIDs = Set(reservations.lazy.filter { $0.value.locksSite }.map(\.key))
        let cpuJobs = s.allCPUPending
        guard !gpuJobs.isEmpty || !cpuJobs.isEmpty else { return }
        let releases = allocations.sites.compactMapValues { site in
            site.jobs.lazy.filter { $0.state == "RUNNING" }.compactMap(\.remainingSeconds).min() }
        func opening(_ seconds: Int) -> Date { s.generatedAt.addingTimeInterval(Double(seconds) - 1_800) }
        for (jobs, civic) in [(gpuJobs, false), (cpuJobs, true)] where !jobs.isEmpty {
            let blocks = scape.blocks.filter { ($0.district == .civic) == civic && $0.node.acceptsAllocations && !$0.node.plannedMaintenance }
            for j in jobs where entries[j.id] == nil { let count = max(1, j.requestedGPUCount ?? 1)
                let explicit = Self.explicitHosts(j, named), reservedNames = j.reservation?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
                let fixed = j.reqNodes?.isEmpty == false || j.schedNodes?.isEmpty == false || reservedNames.isEmpty
                let nodes = max(1, j.requestedNodes ?? 1, fixed ? explicit.count : 0)
                let typed = (j.gpuRequests ?? []).reduce(into: [String: Int]()) { counts, req in
                    if let type = req.type, req.count > 0 { counts[GPUHardwareProfile.lookup(type).profile, default: 0] += req.count } }
                let directed = !explicit.isEmpty || !reservedNames.isEmpty || !typed.isEmpty || !civic && (count > 1 || nodes > 1)
                let perHost = 1 + (count - 1) / nodes, untyped = typed.values.reduce(0, +) < count
                let matches: [(host: String, ids: [String], release: Int)] = directed || civic ? blocks.compactMap { b in
                    let n = b.node
                    guard explicit.isEmpty ? reservedNames.isEmpty : explicit.contains(n.name),
                          j.partition.map({ p in !civic && n.partitions.isEmpty || n.partitions.contains { $0.caseInsensitiveCompare(p) == .orderedSame } }) != false else { return nil }
                    let ids = b.plotIDs.filter { id in
                        if let r = reservations[id], r.phase != .upcoming, !reservedNames.contains(r.name) { return false }
                        return untyped || allocations.sites[id]?.resource.map { typed[$0.profile] != nil } == true }
                    guard !ids.isEmpty else { return nil }
                    let release: Int
                    if civic { let need = 1 + (max(1, j.cpus ?? 1) - 1) / nodes
                        guard n.cpu?.total.map({ $0 >= need }) != false, n.memoryMB?.total.map({ $0 >= (j.memoryMB ?? 0) }) != false else { return nil }
                        release = (n.cpu?.free ?? (n.status == .idle ? need : 0)) >= need ? 0 : releases[ids[0]] ?? .max
                    } else { guard ids.count >= perHost else { return nil }
                        func ready(_ id: String) -> Int { allocations.sites[id]?.mode == .vacant ? 0 : releases[id] ?? .max }
                        var seconds = ids.map(ready).sorted()[perHost - 1]
                        for (profile, need) in typed where untyped || typed.count > 1 {
                            let rank = (need - 1) / nodes
                            let slots = ids.lazy.filter { allocations.sites[$0]?.resource?.profile == profile }.map(ready).sorted()
                            guard slots.indices.contains(rank) else { return nil }
                            seconds = max(seconds, slots[rank]) }
                        release = seconds }
                    return (n.name, ids, release)
                }.sorted { ($0.release, $0.host) < ($1.release, $1.host) } : []
                // Eligibility still informs the scheduler handoff. A forecast,
                // reservation or singleton match does not place a waiting party.
                let viable = matches.count >= nodes ? matches : []
                let host = j.reqNodes?.count == 1 && nodes == 1 ? viable.first?.host : nil
                let size: Size = nodes > 1 ? .distributed : count >= 4 ? .heavy : count >= 2 ? .tandem : .single
                let plots = viable.flatMap(\.ids)
                let slot = host.map { ranks[$0, default: 0] } ?? (civic ? cpuRank : highway.count)
                if civic && host == nil { cpuRank += 1 }
                if let host { ranks[host, default: 0] += 1 }
                let reason = Entry.reasonKey(j)
                let canBoard = !Entry.held(reason) && !["reqnodenotavail", "partitiondown", "assocgrp", "assocmax", "qosgrp", "qosmax"].contains(where: reason.hasPrefix)
                var boarding = false
                if canBoard, host != nil || !directed && !civic {
                    let earliest = j.startEstimate?.addingTimeInterval(-1_800)
                    let targetOpening = reason.hasPrefix("begintime") || reason.hasPrefix("reservation") ? nil :
                        viable.first?.ids.lazy.compactMap { releases[$0] }.min().map(opening)
                    if let start = (earliest.map { min($0, targetOpening ?? $0) } ?? targetOpening) {
                        boarding = start <= date
                        observe(start) } }
                let entry = Entry(job: j, plotIDs: plots, primaryHost: host, position: slot, size: size, isHighway: !civic && host == nil, boarding: boarding)
                entries[j.id] = entry
                if civic {
                    cpu.append(entry)
                    if (entry.primaryPlotID.map { stagedDepths[$0, default: 0] } ?? slot) < 3 { cpuBoatEntries.append(entry) } }
                else { gpu.append(entry); if entry.isHighway { highway.append(entry); highwaySlots += 1 + entry.trailers } }
                if let id = entry.primaryPlotID {
                    if stagingLeads[id].map({ boarding && !$0.boarding }) != false { stagingLeads[id] = entry }
                    stagedDepths[id, default: 0] += 1
                    if !civic && slot == 0 && size == .heavy { convoys.append(entry) } }
                for id in plots { depths[id, default: 0] += 1 }
                if let id = entry.primaryPlotID {
                    let free = max(1, plots.count { allocations.sites[$0]?.mode == .vacant })
                    demand[id, default: .init()].pressure += Double(count) / Double(free)
                    if let date = j.submittedAt, date < (demand[id]?.oldest ?? .distantFuture) { demand[id]?.oldest = date }
                }
                if canBoard { candidates.formUnion(plots) } } }
        for id in candidates where !reserved(id) { guard let seconds = releases[id] else { continue }
            let start = opening(seconds)
            if start <= date { handoffs.insert(id) } else { observe(start) } } } }
struct CityTelemetryDirectives: Equatable, Sendable {
    enum VRAMBand: Equatable, Sendable { case normal, warm, critical }
    struct Lease: Equatable, Sendable, Identifiable { let id: String, jobLabel, purpose, owner: String?
        var state: String?, phase: SiteState.Code = .lease }
    struct Plot: Equatable, Sendable {
        let activity: SiteActivity
        var isStalled = false
        var isHostReading: Bool { activity.slot?.isDeviceReading == false }
        var utilizationPercent: Double? { activity.slot?.utilizationPercent }
        var temperatureCelsius: Double? { activity.slot?.temperatureCelsius }
        var powerWattsPerDevice: Double? { activity.slot?.powerWattsPerDevice }
        var freeingSoonSeconds, tierSoonestFreeSeconds: Int?, routerReleaseSeconds: Double?, routerQuotaReason: String?, isOwn = false, isStale = false, leases: [Lease] = []
        var vramBand: VRAMBand? { activity.vramFraction.map { $0 >= 0.90 ? .critical : $0 >= 0.60 ? .warm : .normal } } }
    struct Link: Equatable, Sendable { let jobID, sourcePlotID, destinationPlotID: String }
    struct QueueCue: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case dependency, reservation, blocked }
        let kind: Kind, targetPlotIDs: [String], reason: String, isQuota: Bool
        var startEstimate: Date? }
    let plots: [String: Plot], links: [Link], queue: [String: QueueCue], nextLeaseExpiry: Date?
    var ledger: QueueLedger, queueReservationPlotIDs: Set<String>
    let closing: Set<String>
    init(plots: [String: Plot], links: [Link], queue: [String: QueueCue], nextLeaseExpiry: Date?,
         ledger: QueueLedger = .empty, queueReservationPlotIDs: Set<String> = [], closing: Set<String>? = nil) {
        self.plots = plots; self.links = links; self.queue = queue; self.nextLeaseExpiry = nextLeaseExpiry
        self.ledger = ledger; self.queueReservationPlotIDs = queueReservationPlotIDs
        self.closing = closing ?? Set(plots.lazy.compactMap { $0.value.freeingSoonSeconds == nil ? nil : $0.key })
    }
    static let empty = Self(plots: [:], links: [], queue: [:], nextLeaseExpiry: nil)
    subscript(plotID: String) -> Plot? { plots[plotID] }
    static func make(scape: CityScape, mood: ClusterMood, telemetry: GPUTelemetrySnapshot, date: Date, observation o: WorldObservation?,
                     identity: ClusterIdentity, stalledPlotIDs: Set<String> = [], leases: CityLeaseLedger? = nil, queueLedger: QueueLedger? = nil) -> Self {
        guard !scape.plots.isEmpty || o != nil else { return .empty }
        let fresh = telemetry.freshness(at: date), a = scape.allocations, ledger = leases ?? o.map { CityLeaseLedger(observation: $0, allocations: a, at: date) } ?? .empty
        let staging = queueLedger ?? o.map { QueueLedger(snapshot: $0.snapshot, scape: scape, date: date) } ?? .empty
        return reduce(scape: scape, telemetry: telemetry, fresh: fresh, date: date, observation: o, identity: identity,
                      leases: ledger, queueLedger: staging) { emit in
            for p in scape.plots { emit(p, mood.nodesByPlotID[p.id], stalledPlotIDs.contains(p.id)) }
        }
    }
    fileprivate static func reduce(scape: CityScape, telemetry: GPUTelemetrySnapshot, fresh: GPUTelemetryFreshness, date: Date,
                                   observation o: WorldObservation?, identity: ClusterIdentity, leases ledger: CityLeaseLedger,
                                   queueLedger staging: QueueLedger, walk: ((CityPlot, NodeMood?, Bool) -> Void) -> Void) -> Self {
        let a = scape.allocations
        var links: [Link] = [], running = Set<String>(), queue: [String: QueueCue] = [:], leased: [String: [Lease]] = [:], expiry: Date?, soon: [GPUTier: Int] = [:]
        var queueReservationPlotIDs = Set<String>()
        for j in a.jobs where j.state == "RUNNING" { let ids = a.anchors(for: j.id)
            running.insert(j.id)
            for (from, to) in zip(ids, ids.dropFirst()) { links.append(.init(jobID: j.id, sourcePlotID: from, destinationPlotID: to)) } }
        if let s = o?.snapshot { for j in s.gpuPending + s.allCPUPending {
            let key = QueueLedger.Entry.reasonKey(j), quota = ["assocgrp", "qosgrp", "assocmax", "qosmax"].contains(where: key.hasPrefix)
            let kind: QueueCue.Kind
            var targets = Set<String>()
            if key.hasPrefix("dependency") || key.hasPrefix("jobheld") {
                kind = .dependency
                for clause in (j.dependency ?? j.reason).split(whereSeparator: { $0 == "," || $0 == "?" }) {
                    let parts = clause.split(separator: ":"), op = parts.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                    guard op.hasPrefix("after") || ["before", "corresponding", "dependency"].contains(op) else { continue }
                    for token in parts.dropFirst() { let id = String(token.trimmingCharacters(in: .whitespaces).prefix { $0.isASCII && ($0.isNumber || $0 == "_" || $0 == ".") })
                        if id.first?.isNumber == true, running.contains(id) { targets.formUnion(a.anchors(for: id)) } } }
            } else if key.hasPrefix("reservation") || key.hasPrefix("begintime") {
                kind = .reservation
                if let entry = staging.entries[j.id] {
                    if let primary = entry.primaryPlotID { targets.insert(primary); queueReservationPlotIDs.insert(primary) }
                } } else {
                kind = .blocked
                if let primary = staging.entries[j.id]?.primaryPlotID { targets.insert(primary) }
                if targets.isEmpty, !quota, !key.hasPrefix("reqnodenotavail"), !key.hasPrefix("partitiondown") { continue } }
            queue[j.id] = .init(kind: kind, targetPlotIDs: targets.sorted(), reason: j.reason, isQuota: quota, startEstimate: j.startEstimate)
        } }
        for id in ledger.entries.keys.sorted() {
            guard let e = ledger.entries[id], let p = e.plotID, e.row.expiresAt.map({ $0 > date }) != false else { continue }
            let r = e.row
            leased[p, default: []].append(.init(id: id, jobLabel: r.jobLabel, purpose: r.purpose, owner: r.owner, state: r.state,
                phase: SiteState.leasePhase(e, at: date, lastExit: o?.snapshot.leases?.first { $0.id == id }?.lastExitCode)))
            if let end = r.expiresAt { expiry = min(expiry ?? end, end) } }
        for section in o?.snapshot.tierSections ?? [] { soon[section.tier] = section.soonestFreeSeconds }
        let routes = Dictionary((o?.router?.estimate.candidates ?? []).lazy.map { ($0.gpuProfile.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var plots = [String: Plot](minimumCapacity: scape.plots.count), closing = Set<String>()
        walk { p, node, stalled in
            let id = p.id, leases = leased[id] ?? [], own = leases.contains { $0.owner.map(identity.isOwn) == true } || node?.hasOwnJob == true
            let sample = fresh == .fresh || p.isCivic ? node?.activity : nil
            var r = Plot(activity: sample ?? SiteActivity(p, slot: nil), isOwn: own, leases: leases)
            if !p.isCivic {
                r.isStale = fresh == .stale && telemetry.nodes[p.node.name]?.reading(for: p) != nil
                r.isStalled = r.activity.slot != nil && stalled
                if p.mode == .lit {
                    r.freeingSoonSeconds = p.facts.jobs.lazy.filter(\.isFreeingSoon).compactMap(\.remainingSeconds).min()
                    if r.freeingSoonSeconds != nil { closing.insert(id) } }
                let profile = p.gres?.profile ?? p.node.profile
                r.tierSoonestFreeSeconds = GPUTier(rawValue: profile).flatMap { soon[$0] }
                if let c = routes[profile.lowercased()] { (r.routerReleaseSeconds, r.routerQuotaReason) = (c.releaseSeconds, c.quotaThrottled ? c.quotaReason ?? "Quota throttled" : nil) }
            }
            plots[id] = r }
        return .init(plots: plots, links: links, queue: queue, nextLeaseExpiry: expiry, ledger: staging, queueReservationPlotIDs: queueReservationPlotIDs, closing: closing) } }
enum WeatherTier: Int, CaseIterable, Comparable, Sendable { case calm, active, surge, storm
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue } }
/// One sample per published site. Scheduler fill may drive demand when a meter
/// is absent; it is never relabelled utilization, heat or evidence of idling.
struct SiteActivity: Equatable, Sendable {
    static let busyThreshold = 0.75
    static let hotCelsius = 72.0
    private static let temperatureOrigin = 35.0, temperatureSpan = 50.0
    static let hotThreshold = Float((hotCelsius - temperatureOrigin) / temperatureSpan)
    let measuredCompute, memory, powerFraction, verifiedCompute: Double?
    let demand: Double, heat: Float
    let hostAllocation: Double?
    let slot: SlotTelemetry?
    var vramFraction: Double? { slot == nil ? nil : memory }
    var isHot: Bool { heat >= Self.hotThreshold }
    let isBusy: Bool
    var burnDrive: Double {
        // Integrate only verified compute; a hot empty board or a large
        // unmetered reservation alone cannot burn out an entire work force.
        Curve.ss(Double(Self.hotThreshold), 1.1, Double(heat)) * Curve.ss(0.60, 0.95, verifiedCompute ?? 0)
    }
    static func power(_ watts: Double?, limit: Double?, fallback: @autoclosure () -> Double?) -> Double? {
        guard let watts, watts.isFinite, watts >= 0,
              let board = limit.flatMap({ $0.isFinite && $0 > 0 ? $0 : nil }) ?? fallback(), board > 0 else { return nil }
        return watts / board
    }
    static func thermal(_ n: ClusterNode, _ celsius: Double?, watts: Double?, limit: Double? = nil) -> (heat: Float, power: Double?) {
        let power = Self.power(watts, limit: limit, fallback: n.boardWatts)
        let temperature = celsius.flatMap { $0.isFinite ? ($0 - temperatureOrigin) / temperatureSpan : nil }
        let raw = SiteState.thermalHistory(n) ?? max(temperature ?? 0, 0.95 * (power ?? 0))
        return (Float(Curve.extend(max(0, raw), headroom: 2)), power)
    }
    init(_ plot: CityPlot, slot: SlotTelemetry?) {
        self.slot = slot
        let facts = plot.facts, n = plot.node
        hostAllocation = facts.hostAllocation
        measuredCompute = slot?.utilizationPercent.flatMap { (0...100).contains($0) ? $0 / 100 : nil }
        let duty = SiteState.recentDuty(n)
        verifiedCompute = slot?.isDeviceReading == true ? measuredCompute ?? duty : duty
        demand = facts.mode == .closed ? 0 : measuredCompute ?? duty ?? facts.allocatedCompute ?? 0
        if plot.isCivic { memory = facts.ramFraction }
        else if let used = slot?.memoryUsedMiB, let total = slot?.memoryTotalMiB,
                used.isFinite, total.isFinite, used >= 0, total > 0 { memory = min(1, used / total) }
        else { memory = nil }
        isBusy = facts.mode != .closed && max(demand, memory ?? 0) >= Self.busyThreshold
        (heat, powerFraction) = Self.thermal(n, slot?.temperatureCelsius, watts: slot?.powerWattsPerDevice, limit: slot?.limitWattsPerDevice)
    }
}
struct SlotTelemetry: Sendable, Equatable {
    let isDeviceReading: Bool, utilizationPercent, temperatureCelsius, powerDrawWatts, memoryUsedMiB, memoryTotalMiB: Double?
    private let deviceCount: Int
    let limitWattsPerDevice, memoryTemperatureCelsius: Double?
    var memoryThermometer: String {
        let label = isDeviceReading ? "Memory temp" : "Peak memory temp"
        return label + " · " + (memoryTemperatureCelsius.map { String(format: "%.1f °C", $0) } ?? "unavailable (not collected)")
    }
    var powerWattsPerDevice: Double? { powerDrawWatts.map { $0 / Double(max(1, deviceCount)) } }
    init(device d: GPUDeviceTelemetry) {
        (isDeviceReading, deviceCount, utilizationPercent, temperatureCelsius) = (true, 1, d.utilizationPercent, d.temperatureCelsius)
        limitWattsPerDevice = d.powerLimitWatts
        memoryTemperatureCelsius = d.memoryTemperatureCelsius
        (powerDrawWatts, memoryUsedMiB, memoryTotalMiB) = (d.powerDrawWatts, d.memoryUsedMiB, d.memoryTotalMiB) }
    init(node n: GPUNodeTelemetry) {
        (isDeviceReading, deviceCount, utilizationPercent, temperatureCelsius) = (false, n.deviceCount, n.utilizationPercent, n.temperatureCelsius)
        limitWattsPerDevice = n.meanPowerLimitWatts
        memoryTemperatureCelsius = n.memoryTemperatureCelsius
        (powerDrawWatts, memoryUsedMiB, memoryTotalMiB) = (n.powerDrawWatts, n.memoryUsedMiB, n.memoryTotalMiB) } }
struct NodeMood: Sendable, Equatable {
    let activity: SiteActivity
    var slotTelemetry: SlotTelemetry? { activity.slot }
    var utilization: Double? { activity.measuredCompute }
    var temperatureCelsius: Double? { slotTelemetry?.temperatureCelsius }
    var isHot: Bool { activity.isHot }
    var hasDome: Bool { isHot }
    let hasOwnJob, isDrained: Bool, runningJobs: Int }
struct ClusterMood: Sendable, Equatable {
    let load: Double, tier: WeatherTier
    var wind: Double
    let nodesByPlotID: [String: NodeMood], cpuLoadByPlotID: [String: Double]
    let ownJobPlotIDs, activePlotIDs, drainedPlotIDs: [String]
    private static let bands: [(wind: Double, gust: Double, tempo: Double)] = [
        (0.08, 0.16, 1), (0.32, 0.18, 1.5), (0.58, 0.16, 1.8), (0.82, 0.18, 2.4)]

    static func wind(tier: WeatherTier, load: Double) -> Double { bands[tier.rawValue].wind + bands[tier.rawValue].gust * Curve.unit(load) }
    static func build(scape: CityScape, identity: ClusterIdentity, telemetry: GPUTelemetrySnapshot, tier: WeatherTier = .calm, now: Date, vitals: ClusterVitals? = nil) -> Self {
        let load = (vitals ?? .build(scape: scape, pendingCount: 0)).allocationFraction
        let readings = telemetry.freshness(at: now) == .fresh ? telemetry.nodes : [:]
        var builder = Builder(count: scape.plots.count)
        for p in scape.plots { let slot = readings[p.node.name]?.reading(for: p)
            builder.record(p, identity: identity, activity: .init(p, slot: slot)) }
        return builder.finish(load: load, tier: tier)
    }
    struct Builder {
        private var nodes: [String: NodeMood], cpu: [String: Double]
        private var own: [String] = [], active: [String] = [], drained: [String] = [], busy: [String] = []
        init(count: Int) { nodes = .init(minimumCapacity: count); cpu = .init(minimumCapacity: min(count, 32)) }
        @discardableResult mutating func record(_ p: CityPlot, identity: ClusterIdentity, activity: SiteActivity) -> NodeMood {
            let n = p.node, id = p.id
            if p.isCivic { cpu[id] = p.facts.allocatedCompute ?? 0 }
            var mine = false, running = 0
            for j in p.facts.jobs { (mine, running) = (mine || identity.isOwn(j.user), running + (j.state == "RUNNING" ? 1 : 0)) }
            if activity.isBusy { busy.append(id) }
            if mine { own.append(id) }
            if running > 0 && !p.isCivic { active.append(id) }
            let outage = n.cityOutage
            if outage { drained.append(id) }
            let node = NodeMood(activity: activity, hasOwnJob: mine, isDrained: outage, runningJobs: running)
            nodes[id] = node
            return node
        }
        func finish(load: Double, tier: WeatherTier) -> ClusterMood {
            .init(load: load, tier: tier, wind: ClusterMood.wind(tier: tier, load: load), nodesByPlotID: nodes,
                  cpuLoadByPlotID: cpu, ownJobPlotIDs: own.sorted(), activePlotIDs: active.sorted(), drainedPlotIDs: drained.sorted(), busyPlotIDs: busy.sorted())
        }
    }
    static let calm = Self(load: 0, tier: .calm, wind: wind(tier: .calm, load: 0), nodesByPlotID: [:], cpuLoadByPlotID: [:], ownJobPlotIDs: [], activePlotIDs: [], drainedPlotIDs: [])
    func withWeatherTier(_ tier: WeatherTier) -> Self {
        .init(load: load, tier: tier, wind: Self.wind(tier: tier, load: load), nodesByPlotID: nodesByPlotID,
              cpuLoadByPlotID: cpuLoadByPlotID, ownJobPlotIDs: ownJobPlotIDs, activePlotIDs: activePlotIDs, drainedPlotIDs: drainedPlotIDs, busyPlotIDs: busyPlotIDs) }
    func slotTelemetry(plotID: String) -> SlotTelemetry? { nodesByPlotID[plotID]?.slotTelemetry }
    var hotPlotIDs: [String] { nodesByPlotID.compactMap { $0.value.isHot ? $0.key : nil }.sorted() }
    private(set) var busyPlotIDs: [String] = [] }

extension WorldState {
    private static let kaijuCycle: CGFloat = 2.4
    private var kaijuSlot: Int { crews.count - 2 }
    fileprivate var kaijuPosition: CGPoint { crews[kaijuSlot].position(1) }
    fileprivate func kaijuPath(from a: CGPoint, to b: CGPoint, exhausted: (([CGFloat], Int) -> Void)? = nil) -> [CityPathGraph.Edge] {
        CityPathGraph.walkerRoute(from: a, to: b, role: .kaiju, field: field, integrity: { integrity($0) },
                                  kaijuSweep: { motion.kaijuWalkable(from: $0, to: $1, field: field) }, exhausted: exhausted) }
    fileprivate func kaijuStagePath(to p: CGPoint) -> [CityPathGraph.Edge] {
        let bank = kaijuHome.sampleTangent(distance: kaijuHome.projection(of: p)).0
        if bank == p { return [.init(bank, p, reversing: false)] }
        return kaijuPath(from: bank, to: p) }
    mutating func stageKaiju(_ pose: KaijuPose, lure: CityWorldDirector.KaijuLure?, approach: [CityPathGraph.Edge]? = nil) {
        let p = CGPoint(x: pose.x, y: pose.y), k = kaijuSlot
        var c = crews[k]
        if !c.deployed || c.position(1).cityDistance(p) > 0.001 {
            let path = approach ?? kaijuStagePath(to: p)
            if path.last?.end == p { c.approach(path, nearby: true); c.s = c.lane.length; c.prevS = c.s }
            else if pose.strike == nil { c.route.removeAll(); c.edge = 0; c.relane(p, p) }
            else { return }
            kaijuBeamTick = 0 }
        (c.plot, c.phase, kaijuStrike, kaijuLure) = (pose.strike?.plotID ?? "", .working, pose, lure?.plotID == pose.strike?.plotID ? lure : nil)
        c.syncBody(); crews[k] = c }
    // Filter a competing signal before requesting a path. A new hottest
    // device has to lead for two strides; a cold or missing target can retire.
    fileprivate mutating func thermalOrder(_ proposed: CityWorldDirector.KaijuLure?) -> CityWorldDirector.KaijuLure? {
        // A static strike route can become impassable when a live responder
        // takes cover. Do not replay that same order until its signal changes.
        if let blocked = patrol.obstructed, blocked == proposed { return nil }
        patrol.obstructed = nil
        guard let proposed, let current = kaijuLure, current.plotID != proposed.plotID,
              plots[current.plotID] != nil else { patrol.challenger = nil; return proposed }
        if patrol.challenger != proposed.plotID {
            patrol.challenger = proposed.plotID
            patrol.challengedAt = clock.simTime
        }
        let stride = Self.kaijuCycle / CGFloat(crews[kaijuSlot].body.kind.trait.vmax)
        return clock.simTime - patrol.challengedAt < 2 * stride ? current : proposed
    }
    private mutating func stroll(_ c: inout Crew) {
        let now = clock.simTime, p = c.position(1), key = seed ^ UInt64(c.body.id)
        guard kaijuHome.length > 0 else { return }
        if c.travel.destination == nil {
            let heading = patrol.yaw.map { CGVector(dx: cos($0), dy: sin($0)) }
            guard let q = c.travel.excursion(from: p, along: heading, at: now, in: field, motion: motion, seed: key) else { return }
            // Home is the reserved patrol corridor, not permanently the
            // spawn bank. Commit it before walking so dispatch, return and
            // the depot audit all use the same independently checked leg.
            kaijuHome = .init([p.cityPair, q.cityPair])
            c.relane(p, q)
        }
        // Turn the hips in place before putting weight on the forward foot.
        if let yaw = patrol.yaw, cos(yaw) * c.lane.heading.dx + sin(yaw) * c.lane.heading.dy < 0.95 { return }
        Locomotion.step(&c, at: now, motion: motion, field: field, structureDrag: structureDrag)
        if c.s == c.lane.length || patrol.stalled(from: p, to: c.position(1)) {
            let pause = c.travel.rest(seed: key)
            c.travel.finish(at: now, dwell: pause)
            patrol.blocked = 0
        }
    }
    mutating func stepKaiju(toward staged: KaijuPose? = nil, approach: [CityPathGraph.Edge]? = nil,
        lure: CityWorldDirector.KaijuLure? = nil, showcase: Bool = false,
        applySignals: Bool = true, salute: CityWorldDirector.KaijuSalute? = nil, date: Date, still: Bool = false, flash: Double = 0) -> KaijuPose {
        (prevKaijuWalked, kaijuFootfall) = (kaijuWalked, nil)
        let k = kaijuSlot, now = clock.simTime
        _ = patrol.startle(!still && flash > 0.04, at: now)
        patrol.previousYaw = patrol.yaw
        if showcase, let staged { stageKaiju(staged, lure: lure, approach: approach) }
        else {
            var c = crews[k]; c.prevS = c.s; c.body.prev = c.body.p
            let keep = !applySignals || (staged == nil && (plots[c.plot]?.thermal ?? 0) >= 0.62)
            let wanted = staged ?? (keep ? kaijuStrike : nil), changing = wanted?.strike != kaijuStrike?.strike
            let finishing = c.deployed && (1..<28).contains(kaijuBeamTick % 40) && plots[c.plot] != nil
            if changing && !finishing {
                if let wanted {
                    let p = c.position(1), end = CGPoint(x: wanted.x, y: wanted.y)
                    // Retain the traveled prefix so any mid-route retarget can still walk home.
                    var route = Array(c.route.prefix(max(0, min(c.route.count, c.edge))))
                    if c.phase != .idle, c.route.indices.contains(c.edge), c.route[c.edge].start != p {
                        route.append(.init(c.route[c.edge].start, p, reversing: false)) }
                    let first = route.count
                    route += approach ?? kaijuPath(from: p, to: end)
                    if route.indices.contains(first) {
                        c.travel.request(end, .emergency)
                        c.approach(route, nearby: false, from: first)
                        c.plot = wanted.strike?.plotID ?? ""
                        kaijuStrike = wanted; kaijuBeamTick = 0
                    }
                } else {
                    if c.phase != .idle && c.phase != .returning { c.depart(now) }
                    kaijuStrike = nil; kaijuBeamTick = 0
                }
            }
            if applySignals && (!changing || !finishing) {
                if wanted == nil { kaijuLure = lure }
                else if lure?.plotID == c.plot { kaijuLure = lure } }
            switch c.phase {
            case .rolling, .returning:
                let before = c.position(1)
                Locomotion.step(&c, at: now, motion: motion, field: field, structureDrag: structureDrag)
                if (c.phase == .rolling || c.phase == .returning) && patrol.stalled(from: before, to: c.position(1)) {
                    // Yield in place rather than crush a bystander or teleport
                    // back to the bank. The next excursion starts at this foot.
                    patrol.obstructed = kaijuLure
                    kaijuLure = nil; kaijuStrike = nil; kaijuBeamTick = 0
                    c.phase = .idle; c.relane(before, before); c.edge = 0
                    // The reserved corridor has to pass through the foot it now rests on.
                    let bank = kaijuHome.sampleTangent(distance: kaijuHome.projection(of: before)).0
                    if bank != before { kaijuHome = .init([before.cityPair, bank.cityPair]) }
                }
                if c.phase == .idle { c.travel.cancel(); c.route.removeAll(); c.plot = "" }
            case .onScene, .working: c.phase = .working; kaijuBeamTick += 1
            case .idle:
                if !still, CityWorldSimulation.eventProgress(since: salute?.start, duration: CityWorldDirector.KaijuSalute.duration, at: date) == nil {
                    stroll(&c)
                }
            }
            if c.lane.length > 0 {
                let goal = atan2(c.lane.heading.dy, c.lane.heading.dx), yaw = patrol.yaw ?? goal
                let turn = atan2(sin(goal - yaw), cos(goal - yaw))
                let arc = WorldClock.dt * CGFloat(c.body.kind.trait.vmax) / Self.kaijuCycle
                patrol.yaw = yaw + turn.clamped(to: -arc...arc)
            }
            crews[k] = c
            kaijuWalked += c.position(0).cityDistance(c.position(1)) }
        let half = Self.kaijuCycle / 2, landing = floor(kaijuWalked / half)
        if landing > floor(prevKaijuWalked / half) {
            let alpha = (landing * half - prevKaijuWalked) / (kaijuWalked - prevKaijuWalked), near = Int(landing).isMultiple(of: 2)
            var pose = kaijuPose(salute: salute, date: date, still: still, alpha: alpha)
            pose.step = near ? 0 : 0.5
            kaijuFootfall = KaijuRig(pose, still: still).footContact(near: near) }
        return kaijuPose(salute: salute, date: date, still: still, alpha: 1) }
    func kaijuPose(salute: CityWorldDirector.KaijuSalute? = nil, date: Date, still: Bool = false, alpha: Double) -> KaijuPose {
        let c = crews[kaijuSlot], p = c.position(alpha), staged = c.deployed ? kaijuStrike : nil
        let walked = prevKaijuWalked + (kaijuWalked - prevKaijuWalked) * alpha
        let step = Motion.cycle(walked / Self.kaijuCycle, period: 1)
        let progress = CityWorldSimulation.eventProgress(since: salute?.start, duration: CityWorldDirector.KaijuSalute.duration, at: date)
        let age = clock.simTime - patrol.startledAt + alpha * WorldClock.dt
        let reaction = Self.kaijuCycle / CGFloat(c.body.kind.trait.vmax) + WorldClock.dt
        let flinch = !still && age < reaction, recoil = flinch ? Curve.ss(reaction, 0, age) : 0
        let walking = c.phase == .rolling || c.phase == .returning || c.s != c.prevS, h = c.lane.heading
        var pose = KaijuPose.travelling(at: p, heading: staged?.heading ?? -1, step: step, cycle: Self.kaijuCycle, walking: walking,
                                         height: c.height(alpha), recoil: recoil, still: still, time: clock.simTime + alpha * WorldClock.dt, breath: KaijuPatrol.breath)
        pose.target = staged?.target; pose.strike = staged?.strike; pose.targetZ = staged?.targetZ ?? 0
        pose.travelYaw = walking || (c.phase == .idle && c.lane.length > 0) ? patrol.yaw.map { yaw in
            yaw + ((patrol.previousYaw ?? yaw) - yaw) * (1 - alpha)
        } ?? atan2(h.dy, h.dx) : nil
        let exposure = staged.flatMap(\.strike).flatMap { plots[$0.plotID]?.thermal } ?? 0
        pose.dorsalCharge = CitySkyOmens.phi(log1p(Double(exposure) * 2 + clash * 16))
        if flinch { (pose.state, pose.reasonText) = (.stormFlinch, "Startled by lightning") }
        else if let progress, let salute {
            (pose.state, pose.reasonText, pose.roarProgress, pose.roar) = (.roarSalute, salute.reasonText, progress, still ? 0.85 : min(1, progress * 8, (1 - progress) * 5))
        } else if staged != nil || kaijuLure != nil {
            (pose.state, pose.reasonText) = (.heatPatrol, kaijuLure?.reasonText ?? "Thermal beast · plasma torrent") }
        return pose } }

/// What a god can do in a God Box. Each one starts something the city already has; nothing here is measured.
enum CityPower: String, CaseIterable, Sendable {
    case hand = "Hand"
    case heal = "Heal", soldiers = "Soldiers", rebuild = "Rebuild", golem = "Moss Golem", dragon = "Dragon", rain = "Rain", snow = "Snow", sun = "Sunshine", peace = "Peace"
    case zombies = "Zombies", godzilla = "Godzilla", meteor = "Meteor", fire = "Fire", crash = "Car crash", saucer = "Saucer", cthulhu = "Cthulhu", king = "Yellow King", storm = "Storm"
    static let kind: [Self] = [.heal, .soldiers, .rebuild, .golem, .dragon, .rain, .snow, .sun, .peace]
    static let cruel: [Self] = [.zombies, .godzilla, .meteor, .fire, .crash, .saucer, .cthulhu, .king, .storm]
    /// It needs a place. The others happen to the whole city as soon as they are chosen.
    var isAimed: Bool { switch self { case .golem, .dragon, .rain, .snow, .sun, .peace, .cthulhu, .storm: false; default: true } }
    var hint: String { switch self {
        case .hand: "Zoom in, then drag somebody to pick them up."
        case .heal: "Click where people lie hurt or dead."
        case .soldiers: "Click a street to send a squad."
        case .rebuild: "Click a building to have it cleared and put up new."
        case .golem: "He wakes and stands guard over his valley."
        case .zombies: "Click a street. They come out of the ground."
        case .godzilla: "Click anywhere. He goes for the nearest building at work that he can reach."
        case .meteor: "Click a building."
        case .fire: "Click something that burns."
        case .crash: "Click a road."
        case .saucer: "Click a building."
        case .king: "Click a building with an open court."
        default: "" } }
    /// What the people of the city are told, if this is theirs to live through.
    func cue(at p: SIMD3<Float>) -> Cue? { switch self {
        case .zombies: .outbreak(at: p, count: 40)
        case .soldiers: .soldiers(at: p, facing: [0, 1], count: 24)
        case .heal: .heal(at: p, reach: 10)
        case .peace: .calm
        default: nil } }
}
/// What the god of a God Box has ordered and still wants. It goes in where measurements do, so everything answers it as it answers them.
struct CityDecree: Sendable {
    var wind = SIMD2<Float>.zero
    var speed: Double { Double(simd_length(wind)) }
    enum Weather: Sendable { case rain, snow, sun, storm
        var storm: Double { switch self { case .sun: 0; case .rain, .snow: CityAtmosphere.storm(tier: .surge); case .storm: CityAtmosphere.storm(tier: .storm) } }
        var tempC: Double { switch self { case .snow: -8; case .sun: 22; case .rain, .storm: 14 } } }
    struct Order: Sendable { let plotID, host: String, until: Date }
    var godzilla: Order?, saucer: Order?, king: Order?, cthulhu = false, golem = false,
        /// Buildings Godzilla found no way to.
        shut = Set<String>(), dragon: Date?, weather: Weather?
    func saucer(at date: Date) -> String? { saucer.flatMap { date < $0.until ? $0.plotID : nil } }
    func order(_ s: inout CityMythicSignals, at date: Date) {
        if let godzilla, date < godzilla.until { s.thermal = .init(plotID: godzilla.plotID, reasonText: "Godzilla · your orders") }
        // The King holds court at the longest outage. This one outlasts any in the copy.
        if let king { s.faults.append(.init(plotID: king.plotID, host: king.host, downFor: 2 * max(CityMythicSignals.Fault.silence, s.faults.map(\.downFor).max() ?? 0))) } }
}
extension CityWorldSimulation {
    /// Where the power took hold, and what to tell the god. No place: nothing happened.
    func wield(_ power: CityPower, at p: CGPoint, scape: CityScape, paths: CitySceneStaticPaths, date: Date) -> (place: SIMD3<Float>?, words: String) {
        guard decree != nil, worldState != nil else { return (nil, "") }
        func near(within reach: CGFloat = 8, _ fits: (CityPlot) -> Bool) -> CityPlot? { func far(_ r: CGRect) -> CGFloat { hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }
            return scape.plots.filter { far($0.footprint) < reach && fits($0) }.min { (far($0.footprint), $0.id) < (far($1.footprint), $1.id) } }
        func there(_ q: CGPoint) -> SIMD3<Float> { let z = worldState.field.index(q).map { worldState.field.plotZ[Int(worldState.field.plot[$0])] } ?? 0
            return .init(Float(q.x), Float(q.y), Float(z)) }
        func isWell(_ q: CityPlot) -> Bool { worldState.plots[q.id].map { !$0.locked } ?? false }
        func court(_ q: CityPlot) -> CGPoint { q.footprint.cityCenter }
        switch power {
        case .hand: return (nil, "")
        case .heal, .soldiers, .zombies:
            guard let q = worldState.footing(near: p) else { return (nil, "There is nowhere to stand there.") }
            return (there(q), power == .heal ? "Whoever lay there gets up again." : power == .soldiers ? "A squad is on its way." : "Zombies come out of the ground.")
        case .rebuild: guard let q = near(isWell), worldState.rebuild(q.id) else { return (nil, "Nothing there to rebuild now.") }
            return (there(court(q)), "\(q.node.name) is cleared and goes up again.")
        case .golem: decree!.golem.toggle(); return (.zero, decree!.golem ? "The Moss Golem wakes and stands guard." : "The Moss Golem rests.")
        case .meteor: guard let q = near(isWell) else { return (nil, "No building there to hit.") }
            worldState.schedule(q.id, .init(job: "", grand: true, handoff: false)); return (there(court(q)), "Incoming at \(q.node.name).")
        case .fire: guard let q = worldState.kindle(near: p) else { return (nil, "Nothing there will burn.") }
            return (there(q), "It burns.")
        case .crash: guard let cell = worldState.road(near: p) else { return (nil, "There is no road there.") }
            wrecksOrdered += 1; order(crash: .init(cell: cell, id: "god-box-\(wrecksOrdered)", ignites: true)); return (there(worldState.field.center(cell)), "Crash.")
        case .godzilla: guard let q = near(within: .infinity, { !$0.isCivic && isWell($0) && canBurn($0.id) }) else { return (nil, "Godzilla only comes for a building at work, and none is.") }
            decree!.shut = []; decree!.godzilla = .init(plotID: q.id, host: q.node.name, until: date + 180); return (there(court(q)), "Godzilla is on his way.")
        case .saucer: guard let q = near({ !$0.isCivic }) else { return (nil, "No building there to visit.") }
            decree!.saucer = .init(plotID: q.id, host: q.node.name, until: date + 60); return (there(q.leaseCourt), "A saucer heads for \(q.node.name).")
        case .king:
            if decree!.king != nil { decree!.king = nil; return (.zero, "The Yellow King leaves.") }
            let courts = fantasyLayout(scape: scape, staticPaths: paths).carcosaCourts
            guard let q = near({ courts[$0.id] != nil }) else { return (nil, "He needs a building with an open court.") }
            decree!.king = .init(plotID: q.id, host: q.node.name, until: .distantFuture); return (there(court(q)), "The Yellow King holds court at \(q.node.name).")
        case .cthulhu: decree!.cthulhu.toggle(); guard decree!.cthulhu else { return (.zero, "Cthulhu sinks back.") }
            return (fantasyLayout(scape: scape, staticPaths: paths).abyss.map(there) ?? .zero, "Cthulhu climbs over the edge of the world.")
        case .dragon: decree!.dragon = date; return (.zero, "A dragon flies over.")
        case .rain: decree!.weather = .rain; return (.zero, "It rains.")
        case .snow: decree!.weather = .snow; return (.zero, "It snows.")
        case .sun: decree!.weather = .sun; return (.zero, "The sky clears.")
        case .storm: decree!.weather = .storm; return (.zero, "A storm breaks.")
        case .peace: decree = CityDecree(weather: decree!.weather == .storm ? .sun : decree!.weather); worldState.pacify(); return (.zero, "All is forgiven.") }
    }
    private func canBurn(_ id: String) -> Bool { !planBlocked.contains(id) && buildingPlans.contains { $0.key.plotID == id && $0.value.operational && $0.value.pavilion != nil } }
    /// Some buildings stand too close for him, and some streets are blocked. He turns to the next one, and tries them all again after the last.
    private func redirectGodzilla(_ scape: CityScape, _ state: WorldState) {
        guard let order = decree?.godzilla, let from = scape.plots.first(where: { $0.id == order.plotID })?.footprint.cityCenter else { return }
        if decree!.shut.count + 1 >= scape.plots.count(where: { !$0.isCivic && canBurn($0.id) }) { decree!.shut = [] }
        decree!.shut.insert(order.plotID)
        let next = scape.plots.filter { !$0.isCivic && !decree!.shut.contains($0.id) && state.plots[$0.id]?.locked == false && canBurn($0.id) }
            .min { ($0.footprint.cityCenter.cityDistance(from), $0.id) < ($1.footprint.cityCenter.cityDistance(from), $1.id) }
        decree!.godzilla = next.map { .init(plotID: $0.id, host: $0.node.name, until: order.until) } }
    private func order(crash: Crash) { pendingCrashes.append(crash) }
}
extension WorldState {
    private func nearest(_ p: CGPoint, within r: CGFloat, _ fits: (Int) -> Bool) -> Int? {
        field.cells(in: p.citySquare(r)).filter { field.center($0).cityDistance(p) <= r * 1.5 && fits($0) }.min { (field.center($0).cityDistance(p), $0) < (field.center($1).cityDistance(p), $1) } }
    /// Open ground somebody can stand on.
    fileprivate func footing(near p: CGPoint) -> CGPoint? {
        nearest(p, within: 9) { let flags = field.flags[$0]; return flags & WorldField.walkable != 0 && flags & (WorldField.building | WorldField.riverWater) == 0 && field.water[$0] < 77 }.map(field.center) }
    fileprivate mutating func urgeKaiju(_ on: Bool) { if motion.isUnyielding != on { motion.isUnyielding = on } }
    /// Something stood in his way there, and he gave it up.
    fileprivate func isKaijuShut(from id: String) -> Bool { patrol.obstructed?.plotID == id }
    fileprivate func road(near p: CGPoint) -> Int? { nearest(p, within: 6) { field.flags[$0] & WorldField.road != 0 && !field.blocksDriving($0) && wrecks[$0] == nil } }
    /// Sets fire to whatever is there, unless it is water.
    fileprivate mutating func kindle(near p: CGPoint) -> CGPoint? {
        guard let i = nearest(p, within: 3, { max(field.water[$0], field.waterLevel[$0]) < 77 && field.flags[$0] & WorldField.riverWater == 0 }) else { return nil }
        field.fuel[i] = max(field.fuel[i], 180); ignite(i); return field.center(i) }
    /// The block is swept, and the golem or a crew puts it up again as after a meteor.
    fileprivate mutating func rebuild(_ id: String) -> Bool {
        guard plots[id].map({ !$0.locked && ![.swept, .surveyed, .foundations].contains($0.life) }) == true else { return false }
        if containments[id] != nil { quiet(id) }
        plots[id]!.enter(.swept, clock.simTime); changing.insert(id); revise(id); updateUtility(id); return true }
    private mutating func quiet(_ id: String) { if containments[id]!.strength > 0 { seedZone(id, strength: 0) }; containments[id]!.recovered = true }
    /// Every fire is out, every outbreak over, and what still falls never lands.
    fileprivate mutating func pacify() {
        for i in field.active { field.setFire(Int(i), 0); field.heat[Int(i)] = 0 }
        for id in containments.keys.sorted() where plots[id]?.fortified != true { quiet(id) }
        for (id, land) in pendingImpacts where land > clock.step { pendingImpacts[id] = nil; impacts[id] = nil } }
}
