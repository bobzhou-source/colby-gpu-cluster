import Foundation
import SwiftUI
import simd
private typealias Scale = CityScale
// MARK: - People & companions
typealias ActorModel = CityVoxelActorModel
typealias KaijuPose = CityWorldDirector.KaijuPose
final class CityVoxelActorModel: Sendable { let stack: Voxels, angle: Int, scale: CGFloat
  private let world: CityWorldBox
  let silhouette: CGRect
  init(_ stack: Voxels, angle: Int = 0, scale: CGFloat = 1) { (self.stack, self.angle, self.scale) = (stack, angle, scale)
    (world, silhouette) = (stack.worldBox(at: .zero, angle: angle, scale: scale), stack.silhouette(angle: angle, scale: scale)) }
  func worldBox(at center: CGPoint, z: CGFloat = 0) -> CityWorldBox { world.offsetBy(dx: center.x, dy: center.y, dz: z) }
  fileprivate static func socket(_ p: XYZ, yaw: Int, at pivot: XYZ, density: CGFloat) -> XYZ { pivot + Voxels.rotated(p, angle: yaw) / Float(density) }
  fileprivate static func socket(_ p: XYZ, yaw: Int, at pivot: CityWorldAnchor, scale: CGFloat) -> CityWorldAnchor {
    let local = Voxels.rotated(p, angle: yaw), pitch = scale / CityScale.groundTexelsPerWorldUnit
    return .init(x: pivot.x + CGFloat(local.x) * pitch, y: pivot.y + CGFloat(local.y) * pitch, z: pivot.z + CGFloat(local.z) * pitch) }
  final class Library: @unchecked Sendable {
    private let cache: Retained<NSString, ActorModel>
    init(capacity: Int) { cache = .init(limit: capacity) }
    func model(_ key: String, _ build: () -> ActorModel) -> ActorModel { cache.cached(key as NSString, build) }
    func posed(_ key: String, angle: Int, scale: CGFloat = 1, _ build: () -> Voxels) -> ActorModel { let yaw = angle & 15
      func base() -> ActorModel { model(key) { .init(build(), scale: scale) } }
      return yaw == 0 ? base() : model("\(key):\(yaw)") { .init(base().stack, angle: yaw, scale: scale) } } } }
/// Works sky-skiff. Four outboard ducts leave the cargo rails clear of the sling.
struct CityVoxelSkiff {
  static let scale = Scale.rotorcraftScale
  let duct: Int, crates: Int, beacon: Bool
  init(beat: Double, still: Bool, crates: Int) {
    duct = still ? 0 : Int(beat * 28) & 3; self.crates = min(crates, 4); beacon = still || Motion.cycle(beat, period: 1.0) < 0.2 }
  var key: String { "crew.skiff.\(duct).\(crates).\(beacon)" }
  private static let nacelle = Voxels.sculpt { s in
    Voxels.roundRows(5, step: 1) { y, r in
      s.paint(-r, y, 7, 2 * r, 1, 4, .metal(0x3E4857))
      s.paint(-r, y, 11, 2 * r, 1, 1, .metal(y < 0 ? 0xEADDBA : 0xBAA887)) }
    Voxels.roundRows(4, step: 1) { y, r in
      s.box(-r, y, 11, 2 * r, 1, 1, 0x1D2938, material: .metal, ao: 32) }
    s.cross(z: 6, span: 8, thickness: 6, height: 1, color: 0x8496A0, material: .metal)
    s.cross(z: 5, span: 6, thickness: 4, height: 1, color: 0x354052, material: .metal) }
  private static let chassis = Voxels.sculpt { s in
    s.layers(-13, -6, 26, 12, (3, 2, .metal(0x474657)), (5, 2, .metal(0xB75435)), (7, 6, .metal(0xD9CBA6)))
    s.paint(-14, -5, 6, 29, 10, 6, .metal(0xC0A684))
    s.paint(-12, -5, 13, 17, 10, 2, .metal(0xFFF0CC))
    for side in [-1, 1] {
      let rail = side < 0 ? -7 : 5
      s.paint(-12, rail, 0, 24, 2, 2, .metal(0x354052))
      for x in [-10, 7] {
        s.paint(x, rail, 2, 3, 2, 4, .metal(0x7A8490))
        s.paint(x - 2, side < 0 ? -10 : 5, 8, 7, 5, 2, .metal(0x566678)) }
      s.paint(-10, rail, 6, 13, 2, 7, .metal(0x453C42))
      for x in stride(from: -9, through: 0, by: 4) {
        s.paint(x, rail, 7, 3, 2, 5, .metal(0xBC7941))
        s.paint(x, rail, 11, 3, 2, 1, .metal(0xFFBA65))
        s.paint(x, side < 0 ? -5 : 1, 15, 1, 4, 1, .metal(0x9A846C)) }
      s.paint(4, rail, 8, 8, 2, 2, .metal(0xED773C))
      s.paint(5, rail, 11, 7, 2, 4, .glass(0x305066))
      s.paint(6, rail, 14, 4, 2, 1, .glass(0x93E1E5)) }
    s.paint(5, -5, 12, 9, 10, 4, .glass(0x467F95))
    s.paint(12, -4, 11, 4, 8, 3, .glass(0x24465A))
    s.paint(12, -4, 15, 2, 8, 1, .glass(0x99DFE3))
    s.paint(5, -4, 16, 7, 8, 1, .metal(0xF6E7C3))
    s.paint(14, -1, 11, 2, 2, 4, .metal(0x667584))
    s.paint(-2, -2, 15, 4, 4, 1, .metal(0x415569))
    s.paint(-6, -3, 2, 12, 6, 2, .metal(0x2D3342))
    Voxels.corners(x: (-13, 13), y: (-10, 10)) { x, y in
      s.add(nacelle, at: .init(Float(x), Float(y), 0), reversed: false)
      s.paint(x - 1, y < 0 ? y - 5 : y + 4, 9, 2, 1, 2, .glass(y < 0 ? 0xFF5942 : 0x50F4BB, 225)) } }
  func sculpt() -> Voxels { .sculpt(Self.chassis) { s in
    Voxels.corners(x: (-13, 13), y: (-10, 10)) { x, y in
      // A two-bladed fan repeats after half a turn; opposite corners counter-rotate.
      let v = Voxels.directions[(x * y < 0 ? -2 * duct : 2 * duct) & 15]
      for i in -3...3 {
        let dx = Int((v.x * Float(i)).rounded()), dy = Int((v.y * Float(i)).rounded())
        s.paint(x + dx - 1, y + dy - 1, 12, 2, 2, 1, .metal(0x9AA9AE)) }
      s.paint(x - 1, y - 1, 13, 2, 2, 1, .metal(0xEC8C43)) }
    s.paint(-1, -1, 16, 2, 2, 2, .glass(0x36E0C8, beacon ? 230 : 60))
    for i in 0..<crates {
      let x = -5 + (i % 2) * 5, y = -5 + (i / 2) * 5
      s.paint(x, y, -2, 5, 5, 5, .timber(0xB87942))
      s.paint(x, y, -2, 5, 5, 1, .timber(0x835338))
      s.paint(x + 2, y, -2, 1, 5, 5, .metal(0xF2C479))
      s.paint(x, y + 2, -2, 5, 1, 5, .metal(0xF2C479)) } } }
}
// Helicopter datum is the lowest skid; +X is the nose, and roll is sculpted into the texel rows.
struct CityVoxelHelicopter {
  static let scale = Scale.rotorcraftScale
  let fire, strobe: Bool, rotor, bank: Int
  init(fire: Bool, beat: Double, still: Bool, hover: Bool) {
    self.fire = fire
    rotor = Int(beat * 28) & 7
    bank = still || hover ? 0 : Int((1.35 * Motion.wave(beat, hz: 0.64)).rounded())
    let blink = Motion.cycle(beat, period: 1.65)
    strobe = still || blink < 0.095 || (0.19..<0.27).contains(blink) }
  var key: String { "crew.air.\(fire).\(bank).\(rotor).\(strobe)" }
  private func roll(_ y: Int) -> Int { (y * bank + (y * bank < 0 ? -5 : 5)) / 10 + abs(bank) }
  func socket(_ x: Int, _ y: Int, _ z: Int, at a: CityWorldAnchor, angle: Int) -> CityWorldAnchor {
    ActorModel.socket(.init(Float(x), Float(y), Float(z + roll(y))), yaw: angle, at: a, scale: Self.scale) }
  func sculpt() -> Voxels { .sculpt { s in
    let hull: UInt32 = fire ? 0xC63238 : 0x687650, edge: UInt32 = fire ? 0xF55C42 : 0x95A372
    let belly: UInt32 = fire ? 0x8C2832 : 0x38463C, stripe: UInt32 = fire ? 0xFFF1D1 : 0xD7BC6D
    let ink: UInt32 = 0x222C39, steel: UInt32 = 0x697786, glass: UInt32 = 0x315872
    func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ c: UInt32, _ m: CityVoxelMaterial = .metal, _ glow: UInt8 = 0) {
      let step = bank == 0 ? d : 3
      for row in stride(from: y, to: y + d, by: step) {
        let n = min(step, y + d - row)
        s.box(x, row, z + roll(row + n / 2), w, n, h, c, material: m, emission: glow) } }
    // Stagger the cheek and chin cuts; the windscreen rakes back into a shorter roof.
    func course(_ back: Int, _ nose: Int, _ radius: Int, _ z: Int, _ height: Int, _ color: UInt32) {
      box(back, 3 - radius, z, nose - back, 2 * radius - 6, height, color)
      box(back + 2, 1 - radius, z, nose - back - 5, 2 * radius - 2, height, color)
      box(back + 5, -radius, z, nose - back - 11, 2 * radius, height, color) }
    course(-16, 18, 7, 5, 2, belly)
    course(-19, 23, 9, 7, 3, hull)
    course(-20, 25, 10, 10, 2, stripe)
    course(-20, 25, 10, 12, 3, hull)
    course(-19, 21, 10, 15, 5, hull)
    course(-17, 18, 9, 20, 2, edge)
    course(-14, 15, 8, 22, 2, edge)
    for j in 0..<4 {
      let nose = 25 - j * 2, r = 9 - j / 2, z = 14 + 2 * j
      let tone: UInt32 = j == 0 ? 0x20384D : j == 3 ? 0x7AB9C9 : glass
      box(9, -r, z, nose - 13, 2 * r, 2, tone, .glass)
      box(nose - 5, 2 - r, z, 4, 2 * r - 4, 2, tone, .glass)
      box(nose - 2, 4 - r, z, 2, 2 * r - 8, 2, tone, .glass)
      box(nose - 2, -1, z, 2, 2, 2, ink) }
    box(24, -2, 11, 2, 4, 2, ink)
    box(-13, -6, 24, 19, 12, 3, hull)
    box(-10, -5, 27, 14, 10, 2, edge)
    for side in [-1, 1] {
      func flank(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32, _ material: CityVoxelMaterial = .metal, _ glow: UInt8 = 0) {
        box(x, side < 0 ? -y - d : y, z, w, d, h, color, material, glow) }
      flank(-18, 11, 0, 35, 2, 2, ink)
      flank(-16, 11, 1, 33, 2, 1, steel)
      flank(15, 11, 1, 4, 2, 2, steel)
      flank(18, 11, 3, 3, 2, 2, ink)
      for x in [-11, 9] {
        flank(x, 10, 2, 2, 2, 3, ink)
        flank(x, 7, 4, 2, 5, 2, steel)
        flank(x, 6, 6, 2, 3, 2, belly) }
      flank(-14, 9, 12, 15, 2, 9, belly)
      flank(-13, 10, 13, 13, 1, 7, hull)
      flank(-12, 10, 15, 11, 1, 5, ink)
      flank(-11, 10, 16, 9, 1, 4, glass, .glass)
      flank(-10, 10, 19, 5, 1, 1, 0x8EC3CA, .glass)
      flank(-4, 11, 13, 3, 1, 1, stripe)
      flank(3, 9, 14, 12, 1, 7, ink)
      flank(4, 9, 15, 10, 1, 6, glass, .glass)
      flank(5, 9, 19, 8, 1, 2, 0x669EB4, .glass)
      flank(11, 9, 19, 2, 1, 2, 0xD1F6EA, .glass)
      flank(20, 4, 18, 1, 2, 2, 0xB1EAE6, .glass)
      flank(-15, 3, 24, 5, 4, 3, steel)
      flank(-16, 4, 25, 2, 2, 2, ink)
      for x in [-9, -6, -3] { flank(x, 5, 25, 2, 2, 3, ink) }
      if fire {
        flank(-16, 8, 7, 16, 3, 3, stripe)
        flank(-9, 11, 7, 2, 1, 5, hull)
      } else {
        flank(-8, 10, 14, 5, 3, 5, belly)
        flank(-5, 12, 14, 3, 4, 2, ink) }
      let lamp: UInt32 = side < 0 ? 0xFF5141 : 0x5BF3AD
      flank(-13, 10, 12, 2, 2, 2, lamp, .glass, strobe ? 255 : 88) }
    box(-10, -5, 4, 17, 10, 2, fire ? stripe : belly)
    box(-1, -4, 3, 7, 8, 2, fire ? belly : ink)
    if !fire {
      box(10, -3, 4, 6, 6, 3, ink)
      box(11, -2, 3, 5, 4, 2, 0xFFFFC6, .glass, 235) }
    // Taper the boom toward a swept fin and a separate, offset anti-torque rotor.
    for i in 0..<8 {
      let x = -21 - i * 4, z = 13 + i, r = 5 - i / 2
      box(x, -r, z, 5, 2 * r, r + 1, hull)
      box(x, -r, z + 1, 5, 2 * r, 1, stripe)
      box(x, 1 - r, z + r + 1, 5, 2 * r - 2, 1, edge) }
    box(-43, -10, 19, 5, 20, 2, hull)
    box(-42, -10, 20, 2, 20, 1, stripe)
    for j in 0..<5 { box(-48 - j, -1, 21 + 2 * j, 7 - j / 2, 2, 3, j == 3 ? stripe : edge) }
    box(-52, -1, 32, 3, 2, 1, 0xFF534B, .glass, strobe ? 255 : 85)
    box(-49, -2, 24, 3, 6, 3, ink)
    let v = Voxels.directions[(rotor * 3) & 7]
    for i in -7...7 {
      let x = -49 + Int((v.x * Float(i)).rounded()), z = 25 + Int((v.y * Float(i)).rounded())
      box(x, 4, z, 2, 1, 2, abs(i) > 5 ? 0xFFD271 : ink) }
    box(-49, 5, 25, 2, 1, 2, steel)
    box(-12, -2, 28, 3, 4, 2, 0xFFF4CC, .glass, strobe ? 255 : 42)
    box(-7, -3, 29, 6, 6, 2, steel)
    box(-5, -1, 31, 2, 2, 4, ink)
    for arm in 0..<4 {
      let direction = Voxels.directions[(rotor + arm * 4) & 15]
      for i in stride(from: 3, through: 37, by: 2) {
        let x = -4 + Int((direction.x * Float(i)).rounded()), y = Int((direction.y * Float(i)).rounded())
        let blade: UInt32 = i < 8 ? steel : arm.isMultiple(of: 2) ? ink : 0x424E60
        box(x - 1, y - 1, 35, 3, 3, 1, i >= 35 ? 0xFFCD62 : blade) } }
    box(-7, -3, 34, 6, 6, 2, steel)
    box(-6, -2, 36, 4, 4, 1, stripe)
  } } }

/// Heel strike and toe-off in authored texels. During stance a shoe moves back
/// exactly one texel for every texel the actor advances. Only the airborne foot
/// takes the curved return path. Phase is spatial, not a second animation clock.
struct CityFootfall {
  enum Pace: Int, CaseIterable {
    case walk, jog, run
    var step: Int { 11 + 4 * rawValue }
  }
  // The panel normally publishes at 12 Hz. Leave at least eight distinct
  // samples for a full left/right cycle, even on the fastest escape route.
  static let maxCyclesPerSecond: Double = 12.0 / 8
  static func cycleLength(_ pace: Pace, seed: Int) -> CGFloat {
    Scale.world(2 * (pace.step + variation(seed)))
  }
  struct Leg { let x, lift, knee: Int }
  let pace: Pace, step, phase, weight: Int
  let near, far: Leg
  let lean, bob, swing, bend: Int
  var key: Int { ((step * 40 + phase) * 5 + weight) }
  static func variation(_ seed: Int) -> Int { Int(SplitMix64.mix(UInt64(truncatingIfNeeded: seed)) % 3) - 1 }
  static func speedFactor(_ seed: Int) -> CGFloat { 1 + CGFloat(variation(seed)) * 0.035 }
  init(_ pace: Pace, seed: Int, distance: CGFloat, strength: CGFloat) {
    let hash = SplitMix64.mix(UInt64(truncatingIfNeeded: seed))
    let step = pace.step + Int(hash % 3) - 1, cycle = 2 * step
    let weight = min(4, max(0, Int((4 * strength).rounded())))
    let phase = weight == 0 ? 0 : (Int((distance * Scale.groundTexelsPerWorldUnit).rounded()) + Int((hash >> 8) % UInt64(cycle))) % cycle
    let gear = pace.rawValue, stance = min(step, 10 + gear), reach = stance / 2
    func blend(_ n: Int) -> Int { (n * weight + (n < 0 ? -2 : 2)) / 4 }
    func leg(_ t: Int) -> Leg {
      if t <= stance { let x = reach - t
        return Leg(x: blend(x), lift: 0, knee: blend(x / 2 + 1)) }
      let u = Double(t - stance) / Double(cycle - stance), arc = 4 * u * (1 - u)
      let heel = Double(reach - stance) + Double(stance) * u * u * (3 - 2 * u)
      let x = Int((heel - Double(gear + 1) * arc * (1 - u)).rounded())
      let lift = max(1, Int((arc * Double(2 + 2 * gear) * (1.25 - 0.55 * u)).rounded()))
      return Leg(x: blend(x), lift: blend(lift), knee: blend(x / 2 + Int((arc * Double(3 + gear)).rounded())))
    }
    let t = phase % step, u = Double(t) / Double(step), crest = 4 * u * (1 - u)
    self.pace = pace; self.step = step; self.phase = phase; self.weight = weight
    near = leg(phase); far = leg((phase + step) % cycle)
    lean = blend(gear == 0 ? 0 : gear + 1)
    bob = blend(Int((crest * Double(gear + 1)).rounded()) - (gear == 0 ? 0 : 1))
    swing = blend(Int(((2 * u - 1) * Double(3 + gear)).rounded()) * (phase < step ? 1 : -1))
    bend = blend(gear * 2)
  }
  func leg(_ side: Int) -> Leg { side > 0 ? near : far }
}

// Local +X is forward, +Y across the shoulders. The stack turns in 16 steps only when drawn.
struct CityVoxelActors { let role: AgentArchetype, state: AgentState, angle, variant, beat: Int, lantern: Bool
  /// W44 uniform and pose; `nil` keeps the archetype figure driven by `state`.
  let dress: CityActorDress?
  let gait: CityFootfall?
  private let seatTop, oarGripX: Int?, strain: CityMutationStrain?, duty: CityResponse?, aiming, scaffold, hazmat, elevatedAim: Bool
  private let remains: CityAgentFrame.Remains?
  /// Stretched out in pieces for a pose of its own, on its front or on its back. Nil: the one fixed way to lie.
  private(set) var onFront: Bool?
  private let laborTeam, laborCarry: UInt8, seniority: Int
  private static let laborColors: [UInt32] = [0xE85D5D, 0xF2994A, 0xF2C94C, 0xA3D65C, 0x4CBF73, 0x3CC8C8,
    0x4FA3F7, 0x6C7CF5, 0xA368F0, 0xE06BD0, 0xD9D9D9, 0xC08A5B]
  init(agent: CityAgentFrame, field: CityVoxelFrame, reduceMotion: Bool, oarGripX: Int? = nil, dress: CityActorDress? = nil) {
    let mutation: (Double?, CityMutationStrain?) = if case let .mutation(progress, strain)? = agent.effect { (progress, strain) } else { (nil, agent.strain) }
    self.init(role: agent.archetype, state: agent.state, angle: agent.pose.angle, seed: agent.appearanceSeed, phase: agent.animationPhase, field: field,
          reduceMotion: reduceMotion, speed: agent.workPace, nightWalk: agent.carriesLantern && field.sample.night >= 0.28, chair: agent.activity != .picnic, oarGripX: oarGripX,
          mutationProgress: mutation.0, strain: mutation.1, duty: agent.duty, aiming: agent.aim != nil, scaffold: agent.activity == .scaffold,
          travelled: agent.travelled, gaitPhase: agent.gaitPhase, moving: agent.speed > 0, gaitStrength: agent.gaitStrength, hazmat: agent.hazmat, elevatedAim: agent.elevatedAim, remains: agent.remains,
          laborTeam: agent.laborTeam, laborCarry: agent.laborCarry, lifeAge: agent.lifeAge, dress: dress ?? agent.care ?? CityActorPlacement.streetDress(agent)) }
  init(role: AgentArchetype, state: AgentState, angle: Int, seed: Int, phase: Double, field: CityVoxelFrame, reduceMotion: Bool, speed: Double = 1, nightWalk: Bool = false,
     chair: Bool = false, oarGripX: Int? = nil, mutationProgress: Double? = nil, strain: CityMutationStrain? = nil,
     duty: CityResponse? = nil, aiming: Bool = false, scaffold: Bool = false, travelled: CGFloat? = nil, gaitPhase: Double? = nil, moving: Bool = true, gaitStrength: CGFloat? = nil,
     hazmat: Bool = false, elevatedAim: Bool = false, remains: CityAgentFrame.Remains? = nil,
     laborTeam: UInt8 = 0, laborCarry: UInt8 = 0, lifeAge: Double = -1, dress: CityActorDress? = nil) { let dog = role == .corgi, seated = !dog && state == .sit
    self.remains = remains
    self.dress = dog ? nil : dress ?? (laborCarry == 15 ? .init(role: .wanderer, pose: .pushCart) : nil)
    self.laborTeam = laborTeam
    self.laborCarry = laborCarry
    seniority = lifeAge < 0 ? -1 : Int((LaborLedger.seniority(lifeAge) * 6).rounded())
    self.hazmat = duty == .military && hazmat
    self.elevatedAim = duty == .military && !hazmat && elevatedAim
    (self.role, self.angle, variant) = (role, angle, seed & (dog ? 1 : 15))
    (self.duty, self.aiming, self.scaffold) = (duty, duty == .fire && aiming, scaffold)
    self.strain = state == .shamblePallid || state == .carcosaTrance ? .pallid : strain
    (self.oarGripX, seatTop) = seated ? (oarGripX, oarGripX != nil ? CityVoxelWatercraft.rowerSeatHeightTexels : chair ? Scale.benchSeatHeightTexels : nil) : (nil, nil)
    let walking = state == .walk || state == .hurry || state == .umbrellaWalk || state == .huddleWalk
    let chance = Double((seed &* 5917 &+ 41) & 1023) / 1024
    let rain = state == .walk && chance < Curve.ss(0.02, 0.65, field.atmosphere.liquid) && role != .worker && role != .courier
    if dog { self.state = walking || state == .sprintPanic ? .walk : state == .barkCorgi || state == .cheer ? state : .sit }
    else if self.dress != nil { self.state = state }
    else { self.state = duty == nil && walking && chance < field.atmosphere.huddle ? .huddleWalk : rain ? .umbrellaWalk : state == .repair ? .workRepair : state }
    lantern = self.dress == nil && nightWalk && walking && (role == .own || (role == .courier && seed & 1 == 0))
    let onFoot = self.dress?.pose.gait ?? (walking || state == .sprintPanic)
    if !dog, onFoot, remains == nil {
      let pace: CityFootfall.Pace = state == .sprintPanic || self.dress?.pose == .rush ? .run : state == .hurry ? .jog : .walk
      let cycle = CityFootfall.cycleLength(pace, seed: seed)
      let d: CGFloat
      if let gaitPhase { d = gaitPhase * cycle }
      else if let travelled { d = travelled }
      else {
        let rate = min(CityFootfall.maxCyclesPerSecond, speed * (1 + 0.35 * Double(pace.rawValue)))
        d = max(0, field.time + phase) * rate * cycle
      }
      let pose = CityFootfall(pace, seed: seed, distance: d, strength: reduceMotion ? 0 : gaitStrength ?? (moving ? 1 : 0))
      gait = pose; beat = pose.phase; return
    }
    gait = nil
    if let dress = self.dress, remains == nil {
      if reduceMotion { beat = 0
      } else if dress.pose == .stretcherLie || dress.pose == .cotLie {
        beat = Motion.wave(field.time + phase, hz: 0.25) > 0 ? 1 : 0
      } else { beat = 0 }
    } else if remains != nil { beat = 0 } else if reduceMotion { beat = travelled != nil && Self.isGait(self.state) ? 4 : self.state == .barkCorgi ? 1 : self.state == .mutateBurst ? 2 : 0 }
    else if Self.isGait(self.state), let travelled { beat = moving ? Self.gaitBeat(travelled: travelled, state: state) : 4 }
    else if self.state == .mutateBurst, let mutationProgress { beat = min(3, max(0, Int(4 * mutationProgress))) } else {
      let (fps, mask): (Double, Int) = switch self.state {
      case .walk, .huddleWalk: (dog ? 8 : 5.5, 3)
      case .hurry, .cheer: (9, 3)
      case .sprintPanic: (12, 3)
      case .umbrellaWalk, .barkCorgi: (6.5, 3)
      case .mutateBurst: (8, 3)
      case .work, .repair, .workRepair, .shamblePallid: self.aiming ? (3.5, 1) : (5, 3)
      case .shambleZombie, .climb, .cower: (3.5, 3)
      case .chat, .studyInspect: (2.5, 3)
      case .carcosaTrance: (1.8, 3)
      case .sit, .wait, .idle: dog ? (4, 3) : (0.85, 1) }
      let pace = walking && !dog ? field.policy.pedestrianHurryFactor : 1, clock = duty == nil ? field.time + phase : phase
      beat = Int(floor(clock * fps * speed * pace)) & mask } }
  /// Clock-free W44 figure for harness stills and tests: gait poses walk on `beat`, rest poses breathe on its parity.
  init(dress: CityActorDress, role: AgentArchetype = .visitor, angle: Int, seed: Int, beat: Int = 0) {
    (self.role, self.angle, variant, self.beat, lantern, self.dress) = (role == .corgi ? .visitor : role, angle, seed & 15, beat == 4 ? 4 : beat & 3, false, dress)
    gait = dress.pose.gait ? CityFootfall(dress.pose == .rush ? .run : .walk, seed: seed, distance: Scale.world(3 * beat), strength: beat == 4 ? 0 : 1) : nil
    state = dress.pose.gait ? .walk : .idle
    (seatTop, oarGripX, strain, duty, remains) = (nil, nil, nil, nil, nil)
    (aiming, scaffold, hazmat, elevatedAim) = (false, false, false, false)
    (laborTeam, laborCarry, seniority) = (0, 0, -1) }
  /// One figure of the simulated crowd, `frame` of `frames` through its cycle: no weather, no clock.
  init(crowd role: AgentArchetype, _ state: AgentState, seed: Int, frame: Int = 0, of frames: Int = 1, duty: CityResponse? = nil, hazmat: Bool = false, aiming: Bool = false, remains: CityAgentFrame.Remains? = nil, onFront: Bool? = nil) {
    (self.role, self.state, angle, variant, lantern, dress) = (role, state, 0, seed & (role == .corgi ? 1 : 15), false, nil)
    (self.duty, self.hazmat, self.aiming, self.remains, strain) = (duty, hazmat, aiming, remains, state == .shambleZombie ? .outbreak : nil)
    (seatTop, oarGripX, scaffold, elevatedAim) = (nil, nil, false, false)
    (laborTeam, laborCarry, seniority) = (0, 0, -1)
    let pace: CityFootfall.Pace? = role == .corgi || remains != nil ? nil : state == .walk ? .walk : state == .sprintPanic ? .run : nil
    self.onFront = onFront
    gait = pace.map { CityFootfall($0, seed: seed, distance: CityFootfall.cycleLength($0, seed: seed) * CGFloat(frame) / CGFloat(frames), strength: 1) }
    beat = gait?.phase ?? frame & 3 }
  /// The colours that are cloth, for whoever dyes it.
  var cloth: (coat: Set<UInt32>, trousers: Set<UInt32>) { ([coat, Self.shade(coat), Self.tint(coat)], [0x343951, 0x47506C]) }
  var key: String { if let remains { return "\(onFront.map { $0 ? "laid.front" : "laid.back" } ?? "fallen"):\(remains.rawValue):\(variant):\(strain != nil ? "infected" : hazmat ? "suit" : duty?.rawValue ?? "civilian")" }
    let frame = gait.map { 8 + $0.key } ?? beat
    let pose = "actor:\(role.rawValue):\(variant):\(state.rawValue):\(frame):\(lantern ? 1 : 0)"
    if let dress { return "care:\(role.rawValue):\(variant):\(frame):\(dress.key)" }
    if let oarGripX { return "\(pose):row:\(oarGripX)" }
    if infected { return "\(pose):\(strain ?? .outbreak)" }
    if duty == .military { return "\(pose):military:\(hazmat ? "spray" : elevatedAim ? "sky" : "level")" }
    if let duty { return "\(pose):\(duty.rawValue):\(aiming ? 1 : 0)" }
    if scaffold && repairing { return "\(pose):scaffold" }
    let dressed = seatTop != nil ? "\(pose):chair" : pose
    return seniority < 0 ? dressed : "\(dressed):labor:\(seniority):\(laborTeam):\(laborCarry)" }
  private var stride: Int { gait.map { -$0.swing.signum() } ?? (beat == 0 ? 1 : beat == 2 ? -1 : 0) }
  private static func isGait(_ state: AgentState) -> Bool { switch state {
    case .walk, .hurry, .umbrellaWalk, .huddleWalk, .sprintPanic, .shambleZombie, .shamblePallid, .climb, .barkCorgi: true; default: false } }
  static func gaitBeat(travelled: CGFloat, state: AgentState) -> Int {
    Int(2 * travelled / (state == .sprintPanic ? 0.54 : state == .hurry ? 0.48 : 0.42)) & 3 }
  private var walking: Bool { Self.isGait(state) }
  private var repairing: Bool { state == .workRepair || state == .work }
  private var siteWork: Bool { repairing && scaffold }
  private var welding: Bool { siteWork && variant & 1 == 0 }
  private var infected: Bool { state == .climb || state == .shambleZombie || state == .shamblePallid || state == .carcosaTrance || state == .mutateBurst && beat >= 2 }
  private var pallid: Bool { infected && strain == .pallid }
  private var abyssal: Bool { infected && strain == .abyssal }
  private var outbreak: Bool { infected && !pallid && !abyssal }
  private var jump: Int { state == .cheer ? [0, 3, 5, 3][beat] : 0 }
  private var running: Bool { state == .sprintPanic || state == .hurry }
  private var bob: Int { gait?.bob ?? (walking ? (beat & 1) * (role == .corgi ? 1 : 2) : 0) }
  // Lean moves the torso; reach and neck locate the head relative to the waist.
  private var joints: (lean: Int, reach: Int, neck: Int) { switch state {
    case .sprintPanic: (3, 0, 8); case .cower: (4, 2, 4)
    case .mutateBurst: (2 + stride, 0, 6 + (beat & 1)); case .shambleZombie: (5 + stride, 2, 5 + (beat & 1))
    case .climb: (3, 1, 6); case .shamblePallid: (3 - stride, 3, 9 - 2 * (beat & 1))
    case .studyInspect: (2 + stride, 2, 7); case .carcosaTrance: ([3, 5, 6, 4][beat], 2, [7, 5, 4, 6][beat])
    case .hurry: (2, 0, 8)
    case .work where aiming: (2, 0, 7)
    case .workRepair where duty == .utility: (4 - 2 * stride, 1, 6 + stride)
    case .work, .workRepair: (1 - stride, 0, 8)
    case .sit where seatTop != nil: (0, 0, 7)
    default: (0, 0, 8 + (state == .idle ? beat : 0)) } }
  private var lean: Int { (gait?.lean ?? joints.lean) + (state == .huddleWalk ? 2 : 0) }
  private var sway: Int { infected ? stride : 0 }
  private var waist: Int { if state == .cower { return 5 + (beat & 1) }
    if state == .sit { return seatTop.map { $0 + 1 } ?? Scale.humanSittingHeightTexels - 15 }
    return Scale.humanHeightTexels - 15 + bob + jump - (infected ? 1 : 0) }
  private var headZ: Int { waist + joints.neck - (state == .huddleWalk ? 2 : 0) }
  /// Belt, neck and lean of the chest, where a body can come apart. Somebody lying has no belt height.
  var cuts: SIMD3<Float>? { role == .corgi ? nil : remains != nil ? [onFront == nil ? -1 : -2, 7, 0] : [Float(waist), Float(headZ), Float(lean)] }
  /// The dark patch under the fallen. The crowd bleeds for itself.
  static let stains: Set<UInt32> = [0x202E20, 0x61232B, shade(0x202E20), shade(0x61232B)]
  private var lamp: Texel { .init(3 + lean, -4, waist - 2) }
  private static let library = ActorModel.Library(capacity: 512)
  // Biological mutation changes a body; a uniform, prop or camera band never does.
  var bodyScale: CGFloat { outbreak || (remains != nil && strain != nil) ? 1.12 : 1 }
  var model: ActorModel { model(for: key) }
  func model(for poseKey: String) -> ActorModel { Self.library.posed(poseKey, angle: angle, scale: bodyScale, sculpt) }
  var height: CGFloat { Scale.world(Int(model.stack.heightRange.upperBound)) * bodyScale }
  func worldBox(at center: CGPoint, surfaceZ: CGFloat = 0) -> CityWorldBox { model.worldBox(at: center, z: surfaceZ) }
  private var nozzle: Texel {
    if hazmat { return .init(lean + 17, 0, waist + 6) }
    if duty == .military { return .init(lean + 16, 3, waist + (elevatedAim ? 15 : 7)) }
    return .init(lean + 12, 0, waist + 6 + (beat & 1)) }
  private var beacon: Texel { .init(lean + 2, 4, waist + 2) }
  private var beaconLit: Bool { beat & 1 == 0 }
  private func socket(_ p: Texel, at anchor: CityWorldAnchor) -> XYZ {
    ActorModel.socket(XYZ(p), yaw: angle, at: .init(Float(anchor.x), Float(anchor.y), Float(anchor.z)), density: CityScale.density(bodyScale)) }
  func muzzle(at foot: CityWorldAnchor) -> CityWorldAnchor { ActorModel.socket(XYZ(nozzle), yaw: angle, at: foot, scale: bodyScale) }
  static func forEachLight(for agent: CityAgentFrame, field: CityVoxelFrame, reduceMotion: Bool, _ emit: (XYZ, UInt32, Float, Float) -> Void) {
    let lantern = field.sample.night >= 0.28 && agent.carriesLantern
    let hose = agent.duty == .fire && !field.directives.shroud ? agent.aim : nil
    guard agent.remains == nil, !agent.shelteredIndoors, agent.opacity > 0, lantern || agent.duty == .utility || hose != nil else { return }
    let pose = Self(agent: agent, field: field, reduceMotion: reduceMotion), at = CityWorldAnchor(x: agent.x, y: agent.y, z: agent.z), strength = Float(agent.opacity)
    if pose.lantern { emit(pose.socket(pose.lamp, at: at), 0xFFB94E, 2.1, 1.2 * strength) }
    if pose.duty == .utility, pose.beaconLit { emit(pose.socket(pose.beacon, at: at), 0xFFB02C, 1.6, strength) }
    if let aim = hose {
      emit(pose.socket(pose.nozzle, at: at), 0xA1F4FF, 1.1, 0.42 * strength)
      emit(.init(Float(aim.x), Float(aim.y), Float(aim.z)), 0xBEF7FF, 1.85, 0.56 * strength) } }
  func build() -> Voxels { model.stack }
  private func sculpt() -> Voxels { .sculpt(.init(), remains != nil ? fallen : role == .corgi ? dog : dress != nil ? care : human) }
  private static let ink: UInt32 = 0x211E30, cream: UInt32 = 0xFFF0D1, leather: UInt32 = 0x79432E, gold: UInt32 = 0xFFBA35, hiVis: UInt32 = 0xFF8F2B, reflective: UInt32 = 0xE9EEF0
  private static let hairColors: [UInt32] = [0x332939, 0x773F30, 0x42303B, 0xBA683F, 0x283149, 0x603831, 0xAFA5AB, 0x392333]
  private static let skinColors: [UInt32] = [0xFFCE9B, 0xCB825A, 0xF6B682, 0x96553D], coats: [UInt32] = [0xC45738, 0x418F93, 0x637EB5, 0x99456A, 0x66965D, 0xE08D43, 0x8B66A1, 0x4EA0B9]
  private var skin: UInt32 { pallid ? 0xB0A09B : abyssal ? 0x57BC91 : outbreak ? 0xB7D778 : Self.skinColors[(variant >> 1) & 3] }
  private var hair: UInt32 {
    let pigment = outbreak ? 0x244F30 : role == .own ? 0x55302A : Self.hairColors[(variant * 5 + variant / 8) & 7]
    return seniority < 2 || infected ? pigment : Self.dye(pigment, 0xD8D8D0, seniority - 2, 4)
  }
  private static func dye(_ from: UInt32, _ to: UInt32, _ n: Int, _ d: Int) -> UInt32 {
    var result: UInt32 = 0
    for shift in [0, 8, 16] {
      let start = Int((from >> shift) & 255), end = Int((to >> shift) & 255)
      result |= UInt32(start + (end - start) * n / d) << shift
    }
    return result
  }
  private var coat: UInt32 {
    if let duty { return switch duty {
    case .fire: 0x373345; case .utility, .golem, .kaiju, .ufo, .shuttle: 0x127485; case .tow: 0xE16B35; case .military: hazmat ? 0xFFD328 : 0x637745
    case .ambulance: CareInk.medic } }
    if pallid { return variant & 1 == 0 ? 0xAC782F : 0x9F672C }
    if abyssal { return 0x254C4B }
    if outbreak { return variant & 1 == 0 ? 0x485543 : 0x474255 }
    return civilianCoat }
  private var civilianCoat: UInt32 { switch role {
    case .own: 0x3F6092; case .worker: variant & 1 == 0 ? 0x426F9F : 0x3F818F
    case .courier: variant & 1 == 0 ? 0x367860 : 0x376877
    case .scholar: variant & 1 == 0 ? 0x34406A : 0x63355A
    default: Self.coats[variant & 7] } }
  private static func shade(_ c: UInt32) -> UInt32 { ((c >> 1) & 0x7F7F7F) + ((c >> 2) & 0x3F3F3F) }
  private static func tint(_ c: UInt32) -> UInt32 { c + ((~c >> 2) & 0x3F3F3F) }
  private static let hardHat: VoxelKit = [.init(-3, -4, 5, 7, 8, 1, 0xE5A01E), .init(-2, -3, 6, 5, 6, 1, 0xFFC93A)]
  private static let tape: UInt32 = 0xFFF45C
  private static let fireHelmet: VoxelKit = [.init(-5, -5, 4, 9, 10, 1, 0xD38B23), .init(-3, -4, 5, 6, 8, 2, 0xFFCF38),
    .init(-2, -3, 7, 4, 6, 1, 0xFFEA62), .init(-1, -1, 8, 3, 2, 1, 0xFFF5A4), .init(3, -2, 5, 1, 4, 2, 0xB84C2C),
    .init(2, -3, 0, 2, 6, 3, 0x353F52), .init(4, -2, 1, 1, 4, 1, 0x79B9BD, .glass)]
  private static let fieldHelmet: VoxelKit = [.init(-5, -5, 4, 11, 10, 2, 0x2B392C), .init(-4, -4, 6, 7, 8, 2, 0x647744),
    .init(-3, -3, 8, 5, 6, 1, 0x92A760), .init(2, -4, 1, 2, 8, 3, 0x142433, .glass), .init(4, -3, 3, 1, 4, 1, 0x83B5B5, .glass)]
  private static let hazmatHood: VoxelKit = [.init(-4, -5, 0, 8, 10, 7, 0xFFCF16), .init(-3, -4, 7, 6, 8, 2, 0xFFF274),
    .init(3, -4, 0, 2, 8, 6, 0x132334), .init(5, -3, 2, 1, 6, 3, 0x25455C, .glass), .init(6, -3, 4, 1, 4, 1, 0xA0FAF4, .glass),
    .init(5, -2, 0, 2, 4, 2, 0x515B44, .metal)]
  private static let cap: VoxelKit = [.init(-3, -3, 5, 6, 6, 2, 0xD9483B), .init(3, -3, 5, 2, 6, 1, shade(0xD9483B))]
  private static let folio: VoxelKit = [.init(5, -4, 5, 2, 8, 1, 0x5B4234, .wood), .init(5, -3, 6, 2, 6, 1, cream)]
  private static let wrench: VoxelKit = [.init(5, 3, 5, 2, 2, 1, 0xCAD6DC, .metal), .init(5, 4, 3, 1, 1, 2, 0x8D9EB3, .metal)]
  private static let sparks: VoxelKit = [.init(7, 2, 5, 1, 1, 1, 0xFFD452, glow: 255), .init(8, 5, 3, 1, 1, 1, 0xFFD452, glow: 255)]
  private static let satchel: VoxelKit = [.init(-3, 3, -2, 3, 2, 3, 0xC9772F), .init(-3, 3, 0, 3, 2, 1, shade(0xC9772F))]
  private static let stole: VoxelKit = [.init(-2, -3, 7, 4, 6, 1, gold), .init(-3, -2, 4, 1, 4, 4, gold)]
  // Local spine follows +X. Ground marks, gear and limbs share the same depth raster.
  /// Stretched out in pieces, a gap at every joint, for `CorpsePose` to lay down: the same body as `fallen`, on its back or on its front.
  /// Where each piece must be is written there. What lies loose beside the body keeps to |y| > 4.4.
  private func stretched(_ s: inout Voxels, front: Bool) {
    let sick = strain != nil, soldier = duty == .military && !hazmat, jacket: UInt32 = sick ? 0x555942 : coat, flesh: UInt32 = sick ? 0x91A461 : skin
    let pants: UInt32 = soldier || hazmat ? Self.shade(jacket) : sick ? 0x343B35 : 0x384F71, top: UInt32 = soldier ? 0x333C2D : Self.tint(jacket), locks: UInt32 = sick ? 0x363B2D : hair
    s.joint(.init(-5, -3, 1, 3, 6, 3, pants), .init(-1, -3, 1, 8, 7, 5, jacket), .init(1, -2, 5, 5, 5, 2, top))
    for k in [-1, 1] { let y = k * 2 - 1, reach = k > 0 ? 5 : -7
      s.joint(.init(-10, y, 1, 4, 3, 3, pants), .init(-15, y, 1, 4, 3, 3, pants), .init(-17, y, 1, 2, 3, 4, Self.ink))
      s.joint(.init(5, reach, 8, 4, 2, 3, jacket), .init(0, reach, 8, 4, 2, 2, sick && k == 1 ? flesh : jacket), .init(-2, reach, 8, 2, 2, 2, flesh)) }
    if hazmat { s.box(8, -3, 1, 6, 6, 5, jacket); if !front { s.joint(.init(10, -2, 3, 4, 4, 4, 0x14283C), .init(11, -2, 6, 2, 2, 1, 0x8ADDDC)) }
      s.joint(.init(-5, 5, 0, 6, 4, 1, 0x569F90), .init(-1, 6, 1, 1, 2, 2, Self.ink), .init(2, 7, 0, 2, 2, 1, 0x73C9B5)); s.box(-6, 6, 1, 5, 2, 2, 0xAFBCC6, material: .metal); return }
    if front { s.joint(.init(8, -3, 1, 6, 6, 3, flesh), .init(8, -3, 4, 6, 6, 3, locks)) } else { s.joint(.init(8, -3, 1, 6, 6, 5, flesh), .init(11, -3, 5, 3, 6, 2, locks)) }
    if soldier { s.joint(.init(-6, 9, 0, 15, 2, 1, Self.ink), .init(-7, 8, 0, 6, 3, 2, 0x344350), .init(1, 7, 0, 2, 2, 2, Self.ink))
      s.joint(.init(12, -12, 0, 7, 7, 1, 0x2B392C), .init(13, -11, 1, 5, 5, 3, 0x657B46)); if !front { s.box(2, -2, 6, 2, 4, 1, 0x86905C) }
    } else if !sick { s.joint(.init(-7, 6, 0, 5, 4, 3, Self.leather), .init(-6, 7, 3, 3, 2, 1, 0xCD9763)) } }
  private func fallen(_ s: inout Voxels) {
    if let onFront { stretched(&s, front: onFront); return }
    let sick = strain != nil, soldier = duty == .military && !hazmat, side = variant & 1 == 0 ? 1 : -1, bend = 1 + (variant >> 1 & 3)
    let stain: UInt32 = sick ? 0x202E20 : 0x61232B, bone: UInt32 = 0xC9BE9F, cloth: UInt32 = sick ? 0x555942 : coat
    if remains == .carried {
      s.joint(.init(-10, -4, -5, 19, 7, 5, 0x303942), .init(-13, -3, -5, 25, 5, 4, 0x465058), .init(-7, -3, 0, 13, 5, 1, 0x596367))
      for x in [-6, 4] { s.box(x, -4, -5, 2, 7, 6, 0xAC9566) }; s.box(8, -2, -1, 3, 3, 1, cloth); return }
    let ash = remains == .ash, old = remains == .withered
    for j in -4...4 { let reach = 10 - j * j / 3, dx = (variant + j * j) % 3
      s.box(3 - reach + dx, j * 2 - 1, 0, reach * 2 - dx, 2, 1, ash ? 0x443E39 : old || abs(j) < 3 ? Self.shade(stain) : stain) }
    if ash {
      s.joint(.init(-8, -1, 1, 16, 2, 1, 0x978A76), .init(7, -2, 1, 5, 4, 3, bone), .init(9, -1, 4, 2, 1, 1, Self.ink))
      for i in 0..<4 { s.box(i * 2 - 1, i / 2 - 3, 1, 1, 6, 2, bone); s.box(-10 + i * 4, side * (4 + i % 2), 0, 3, 2, 2, 0x64594F) }; return }
    let jacket = old ? Self.shade(cloth) : cloth, flesh: UInt32 = old ? 0x716B5D : sick ? 0x91A461 : skin
    let pants: UInt32 = soldier || hazmat ? Self.shade(jacket) : sick ? 0x343B35 : 0x384F71, h = old ? 3 : 5
    s.joint(.init(-5, -3, 1, 6, 6, 3, pants), .init(-2, -3, 1, 9, 7, h, jacket), .init(1, -3 + side, h, 5, 5, 2, soldier ? 0x333C2D : Self.tint(jacket)))
    for k in [-1, 1] { let bent = k == side, y = k * 2 - 1, knee = y + (bent ? side * bend : 0), elbow = k * (bent ? 5 : 7)
      s.joint(.init(-8, min(y, knee), 1, 5, 3 + abs(knee - y), bent ? 4 : 2, pants), .init(-12, knee, 0, 5, 3, 3, pants), .init(-14, knee - 1, 0, 3, 4, 2, Self.ink))
      s.joint(.init(3, min(y, elbow), 1, 3, abs(y - elbow) + 2, 3, jacket), .init(bent ? 5 : -1, elbow, 1, 5, 2, 2, sick ? flesh : jacket), .init(bent ? 10 : -3, elbow, 0, 2, 2, 2, flesh)) }
    s.box(7, side - 3, 1, 6, 6, h, hazmat ? jacket : flesh)
    if hazmat {
      s.joint(.init(9, side, h - 2, 4, 3, 4, 0x14283C), .init(10, side, h + 2, 2, 2, 1, old ? 0x536365 : 0x8ADDDC), .init(-5, 5, 0, 6, 4, 1, 0x569F90))
      s.joint(.init(-6, 6, 1, 5, 2, 2, 0xAFBCC6, .metal), .init(-1, 6, 1, 1, 2, 2, Self.ink), .init(2, 7, 0, 2, 2, 1, 0x73C9B5))
    } else { s.box(10, side - 3, h, 3, 6, 2, sick ? 0x363B2D : hair)
      if soldier { s.joint(.init(-6, 9, 0, 15, 2, 1, Self.ink), .init(-7, 8, 0, 6, 3, 2, 0x344350), .init(1, 7, 0, 2, 2, 2, Self.ink))
        s.joint(.init(12, -8, 0, 7, 7, 1, 0x2B392C), .init(13, -7, 1, 5, 5, 3, 0x657B46), .init(2, -2, h + 2, 2, 4, 1, 0x86905C))
      } else if sick { for i in 0..<3 { s.box(-i * 2, side * 3, 1, 1, 3, 2, 0x757553) } }
      else { s.joint(.init(-7, 6, 0, 5, 4, 3, Self.leather), .init(-6, 7, 3, 3, 2, 1, 0xCD9763)) } } }
  private func human(_ s: inout Voxels) { let z = waist, x = lean, sy = sway, trance = state == .carcosaTrance, robe = trance || (role == .scholar && !walking && state != .cower && state != .mutateBurst)
    let pants: UInt32 = duty == .fire ? 0x434051 : duty == .military ? Self.shade(coat) : robe ? 0x2B2A3C : outbreak ? 0x393F36 : variant & 2 == 0 ? 0x343951 : 0x47506C
    let shoe: UInt32 = duty == .fire || duty == .military ? Self.ink : role == .worker ? Self.leather : 0x2E2939, step = state == .sprintPanic ? 6 : running ? 5 : infected ? 3 : 4
    let braced = aiming || duty == .military && !walking
    for side in [-1, 1] { let y = side * (braced ? 3 : 2) - 1
      if state == .cower { s.joint(.init(-3, y, 0, 5, 2, 1, shoe), .init(-1, y, 1, 3, 2, z - 1, pants), .init(1, y, z - 2, 3, 2, 3, pants))
        continue }
      let seated = state == .sit, leg = gait?.leg(side)
      let lift = leg?.lift ?? (walking && beat == (side == 1 ? 3 : 1) ? 2 : 0)
      let sole = jump + lift, knee = seated ? (seatTop ?? (z - 3)) : (z + sole + 1) / 2
      let swing = leg?.x ?? (walking ? stride * side * step - (infected && side < 0 ? 1 : 0) : braced ? side * 2 : 0), shin = seated ? (seatTop == nil ? 3 : 2) : swing - 1
      let hipX = -1, kneeX = (leg?.knee ?? (swing / 2 + lift / 2)) - 1
      s.joint(.init(seated ? -2 : min(hipX, kneeX), y, knee, seated ? shin + 4 : 2 + abs(hipX - kneeX), 2, z - knee + (seated ? 1 : 0), pants),
        .init(seated ? shin : min(shin, kneeX), y, sole + 1, seated ? 2 : 2 + abs(kneeX - shin), 2, knee - sole - 1, pants), .init(shin, y, sole, 3, 2, 1, shoe))
      if duty == .fire { s.box(shin, y, sole + 2, 2, 2, 1, Self.tape, emission: 48) } }
    let original = role == .worker && !trance && !infected && duty == nil ? Self.hiVis : coat
    let teamInk = laborTeam > 0 ? Self.laborColors[Int(laborTeam) - 1] : original
    let body = seniority < 0 || infected || duty != nil ? original : Self.dye(teamInk, 0x4B3E3D, seniority, 6)
    let torsoTop = min(waist + 8, headZ)
    s.box(-2, -3, z - (seatTop != nil ? 0 : 1), 4, 6, 2, pants)
    if robe && state != .sit { s.joint(.init(-2, -3, jump + 3, 4, 6, z - jump - 3, coat, glow: trance ? 60 : 0), .init(-2, -3, jump + 3, 4, 6, 1, Self.shade(coat))) }
    s.joint(.init(-2 + x / 2, -3, z, 4, 6, 3, body), .init(-2 + x, -3 + sy, z + 3, 4, 6, torsoTop - z - 3, body), .init(-2 + x, -3 + sy, torsoTop - 1, 4, 6, 1, Self.tint(body)))
    if !robe { s.box(-2 + x / 2, -3, z, 4, 6, 1, Self.shade(body)) }
    if laborTeam > 0 { s.box(x + 2, -2 + sy, torsoTop - 3, 1, 2, 1, teamInk) }
    if seniority >= 4 && !infected {
      s.box(-2, -3, z - 3, 4, 6, 3, body)
      s.box(4, 4, 0, 1, 1, z + 1, 0x886C48)
      s.box(3, 4, z, 3, 1, 1, 0xB29A68)
    } else if seniority >= 0 && seniority < 2 && laborCarry == 0 {
      s.box(-4, -2, z, 2, 4, 4, 0xAE684C)
      s.box(-5, -2, z + 3, 1, 4, 1, 0xD9C59A)
    }
    switch laborCarry {
    case 1: s.box(1, 4, z - 4, 3, 1, 3, 0x4D3F36)
    case 2, 4:
      s.box(x + 2, -2, z, 3, 4, 3, laborCarry == 2 ? 0xB98B55 : 0x8A6A3B)
      s.box(x + 2, -1, z + 3, 3, 1, 1, 0xD9C59A)
    case 3, 6: s.box(x - 4, -2, z, 2, 4, 5, laborCarry == 6 ? 0x32494F : 0x6A4343)
    case 5: s.box(x + 1, 4, z, 2, 1, 3, 0xF4EFE6)
    case 7: s.box(x + 2, 3, z + 1, 1, 1, 2, 0xF4EFE6)
    case 8, 9, 10: s.box(x + 1, 4, z - 3, 3, 1, 3, laborCarry == 8 ? 0xC9A66B : laborCarry == 9 ? 0x5E8F4A : 0x2B2B2B)
    case 11, 12: s.box(x - 2, -3, headZ + 5, 5, 6, 2, laborCarry == 11 ? 0x2E3A5C : 0xF28C28)
    case 13:
      let blue = beat & 1 == 0
      s.box(x + 2, 3, z + 1, 3, 2, 2, Self.ink, material: .metal)
      s.box(x + 2, 3, z + 3, 3, 2, 1, blue ? 0x3A7BFF : 0xFF3B30, material: .glass, emission: 185)
    case 14:
      s.box(x - 5, -2, z + 2, 3, 4, 5, 0x4C365B)
      s.box(x - 5, -1, z + 5, 1, 2, 2, 0xB478E5, material: .glass, emission: 90)
    default: break
    }
    if duty == .fire { s.joint(.init(x / 2 - 2, -4, z - 2, 5, 8, 3, body),
        .init(x / 2 - 2, -4, z + 1, 5, 8, 2, Self.tape, glow: 62), .init(x + 2, -1, z + 3, 1, 2, 4, 0xB28657))
      s.joint(.init(x - 5, -2, z + 1, 3, 4, 7, 0x864132, .metal), .init(x - 6, -2, z + 4, 1, 4, 2, Self.tape, glow: 50))
    } else if duty == .utility { s.box(x / 2 - 2, -3, z + 2, 4, 6, 1, Self.hiVis, emission: 40)
    } else if hazmat { for y in [-3, 1] {
        s.joint(.init(x - 6, y, z, 4, 3, 8, 0xBDCED7, .metal), .init(x - 7, y, z + 3, 5, 3, 2, 0x315467), .init(x - 5, y, z + 8, 2, 2, 1, Self.ink)) }
    } else if duty == .military { s.joint(.init(x - 5, -4, z + 1, 4, 8, 6, 0x435034), .init(x + 1, -4, z + 1, 3, 8, 6, 0x28362C))
      for y in [-4, -1, 2] { s.box(x + 4, y, z + 1, 2, 2, 4, 0x958957) }; s.box(x - 6, -3, z + 4, 2, 6, 2, 0x828D57)
    } else if trance { s.joint(.init(2, -3 + sy, z + 1, 1, 2, torsoTop - z - 1, 0xE1AE47, glow: 135), .init(-2, -3, 3, 4, 6, 1, 0xDE9E35, glow: 120)) } else if state != .cower && !infected { switch role {
      case .worker: s.box(-2 + x / 2, -3, z + 2, 4, 6, 1, Self.reflective)
      case .own: let flutter = walking ? 1 : 0
        s.joint(.init(-3 + x, -4, z + 6, 6, 8, 2, Self.gold), .init(-3 + x - flutter, 1, z + 3 + flutter, 1 + flutter, 2, 3, Self.gold))
      case .courier: s.stamp(Self.satchel, z: z)
        for i in 0..<6 { s.box(1 + (i < 4 ? x : x / 2), -3 + i, z + 7 - i, 1, 1, 1, Self.leather) }
      case .scholar: s.stamp(Self.stole, x: x, z: z)
      case .researcher where variant & 1 != 0: let pack: UInt32 = variant & 2 == 0 ? 0x6A4343 : 0x33506B
        s.joint(.init(-4 + x, -2, z + 2, 2, 4, 5, pack), .init(-4 + x, -2, z + 6, 2, 4, 1, Self.shade(pack)))
      default: break } }
    if pallid || outbreak { for i in 0..<5 {
        let hem = (pallid ? 3 : z - 5) + (i * 3 + variant) % (pallid ? 6 : 4)
        s.box(x - 3 - (i & 1), i + sy - 3, hem, 3, 1, z + 3 - hem, i == 1 ? (pallid ? 0xD6A550 : 0x778355) : coat) } }
    else if abyssal { for i in 0..<4 { s.box(x - 4 + i / 2, sy - i / 2, z + 2 * i, 3, 2, 2, 0x366E5C, emission: 82) } }
    arms(&s)
    head(&s)
    if state == .huddleWalk {
      let scarf: UInt32 = variant & 1 == 0 ? 0xAC5147 : 0x327C87
      s.box(lean - 4, sway - 3, headZ - 1, 7, 6, 3, scarf)
      s.box(lean - 5, sway + 1, headZ - 5, 2, 2, 5, scarf) }
    if state == .umbrellaWalk { umbrella(&s) } }
  private func head(_ s: inout Voxels) { let x = lean + joints.reach, z = headZ, y = sway
    if hazmat { s.stamp(Self.hazmatHood, x: x, z: z); return }
    if pallid {
      s.joint(.init(x - 4, y - 3, z - 1, 5, 6, 8, 0x513F46), .init(x - 4, y - 2, z + 6, 4, 4, 2, 0x6F5448),
        .init(x + 1, y - 3, z, 3, 6, 6, 0xE7DAB4, glow: 218))
      s.box(x - 4, y - 3, z + 5, 7, 6, 1, 0xF6CB6B, emission: 150)
      s.box(x + 2, y - 1, z - 2, 2, 2, 4, 0xD4C398, emission: 115)
      for side in [-2, 1] { s.box(x + 4, y + side, z + 3, 1, 1, 2, Self.ink) }
      s.box(x + 4, y, z, 1, 1, 2, 0x553D40)
      return }
    s.box(x - 2, y - 3, z, 5, 6, 6, skin, emission: abyssal ? 110 : outbreak ? 64 : 0)
    if abyssal { for side in [-1, 1] { let gill = side == -1 ? y - 4 : y + 2
        s.box(x - 1, gill, z + 1, 4, 2, 2, 0x438F7B)
        s.box(x + 1, gill, z - 1 + (beat & 1), 3, 1, 2, 0x67C3A0, emission: 95) } }
    let helmet = !infected && (role == .worker || repairing), cap = !infected && role == .courier, beanie = !infected && role == .visitor && variant & 3 == 0, back = variant & 4 == 0 ? 2 : 0
    if outbreak { s.joint(.init(x - 3, y - 3, z + 3, 2, 6, 4, hair), .init(x - 1, y - 3, z + 6, 3, 6, 1, 0xCADF90), .init(x - 1, y + 3, z, 3, 1, 2, 0x952D39)) }
    else { s.joint(.init(x - 3, y - 3, z + 5, 6, 6, 2, hair), .init(x - 3, y - 3, z + back, 2, 6, 6 - back, hair)) }
    if !helmet && !cap && !beanie { s.box(x + 2, y + (variant & 1 == 0 ? -3 : 0), z + 4, 1, 3, outbreak ? 2 : 1, hair) }
    for eye in [-2, 1] { s.box(x + 2, y + eye, z + 2, 1, 1, outbreak ? 2 : 1, abyssal ? 0xB5FFD5 : outbreak ? 0xFF5C38 : Self.ink, emission: abyssal ? 218 : outbreak ? 210 : 0) }
    if infected { s.box(x + 2, y - 1, z, 1, 3, outbreak ? 2 : 1, outbreak ? Self.ink : 0x50644A) }
    if duty == .military { s.stamp(Self.fieldHelmet, x: x, z: z)
    } else if duty == .fire { s.stamp(Self.fireHelmet, x: x, z: z)
    } else if helmet || cap { s.stamp(helmet ? Self.hardHat : Self.cap, x: x, z: z) } else if beanie { s.box(x - 3, -3, z + 5, 6, 6, 2, Self.coats[(variant + 3) & 7]) } }
  private typealias ArmPiece = (x: Int, y: Int, z: Int, width: Int, height: Int)
  private static let handLamp: VoxelKit = [.init(-1, -1, 1, 2, 2, 1, ink, .metal), .init(-1, -1, -1, 2, 2, 2, 0xFFCA53, .glass, glow: 255)]
  private typealias ArmPose = (shoulder: ArmPiece, sleeve: ArmPiece, hand: ArmPiece, book: Bool)
  private func posedArm(_ x: Int, _ y: Int, _ z: Int, _ side: Int) -> ArmPose { if let g = oarGripX { return ((-1, y, z + 4, 2, 3), (min(g, 0), y, 9, abs(g) + 1, 2), (g - 1, y, 9, 2, 2), false) }
    let shoulder = (x - 1, y, z + 4, 2, 4)
    switch state {
    case _ where duty == .military: let reach = side < 0 ? 8 : 5, lift = elevatedAim ? (side < 0 ? 4 : 2) : 0
      return ((x - 1, y, z + 3, 3, 5), (x + 2, y - side, z + 3, reach, 2 + lift), (x + reach, y - side, z + 4 + lift, 2, 2), false)
    case _ where aiming: let brace = nozzle.z - 2
      return ((x - 1, y, z + 4, 3, 4), (x + 2, y - side, brace, side < 0 ? 5 : 7, 2), (x + (side < 0 ? 6 : 8), side < 0 ? -2 : 0, brace + 1, 2, 2), false)
    case .workRepair where duty == .utility:
      let hand = shovelGrip - (side < 0 ? 0 : 2), reach = side < 0 ? 6 : 4
      return (shoulder, (x + 1, y - side, hand, reach, 2), (x + reach, -1, hand, 2, 2), false)
    case .mutateBurst: let elbow = x - 1 - side * stride, reach = side * (beat < 2 ? 1 : -1) < 0 ? 14 : 16
      return ((x - 1, y, z + 6, 3, 4), (elbow, y + side, z + 9, 2, reach - 9), (elbow, y + side, z + reach, 2, 1), false)
    case .cower: return ((x, y, z + 2, 4, 3), (x + 3, y, z + 4, 2, 4), (x + 3, y, z + 8, 2, 2), false)
    case .climb: let lift = side * stride > 0 ? 13 : 10
      return (shoulder, (x + 1, y, z + 6, 2, lift - 6), (x + 2, y, z + lift, 2, 2), false)
    case .shamblePallid: let high = side == (stride < 0 ? 1 : -1), lane = y + side + sway, wrist = z + (high ? 8 : 1)
      return ((x, y, z + 4, 3, 4), (x + 2, lane, min(wrist, z + 5), high ? 5 : 7, 4), (x + (high ? 7 : 9), lane, wrist, 3, 2), false)
    case .shambleZombie: let strike = -side * stride, lane = y + sway, high = side == (variant & 1 == 0 ? 1 : -1)
      let reach = (high ? 8 : 5) + 2 * strike, elbow = z + (high ? 6 : 3) + strike
      return ((x - 1, lane, z + 3, 4, 5), (x + 2, lane + side, elbow, reach - 1, 2), (x + reach, lane + side, elbow - (high ? 0 : 2), 3, 4), false)
    case .carcosaTrance: let lane = y + sway, hand = (side < 0 ? -2 : 0) + sway
      return ((x - 1, lane, z + 3, 3, 3), (x + 1, lane, z + 1, 3, 2), (x + 3, hand, z + 2, 2, 1), false)
    case .studyInspect: return ((x, y, z + 4, 2, 3), (x + 1, y, z + 4, 4, 2), (x + 5, y, z + 5, 1, 2), false)
    case .cheer: let reach = y + 2 * side
      return ((x - 1, y + side, z + 7, 2, 3), (x - 1, reach, z + 10, 2, 2), (x - 1, reach, z + 12 + ((side + beat) & 1), 2, 1), false)
    case _ where side < 0 && lantern: return (shoulder, (x, y, z + 1, 2, 3), (lamp.x - 1, y, lamp.z + 2, 2, 1), false)
    case .huddleWalk: return (shoulder, (x + 1, y, z + 3, 3, 3), (x + 3, y - side, z + 5, 2, 2), false)
    case .umbrellaWalk where side > 0: return (shoulder, (x + 1, y, z + 4, 2, 2), (x + 1, y, z + 6, 2, 1), false)
    case _ where side > 0 && repairing: let stroke = toolStroke
      return (shoulder, (x + 1, y, z + 5 + stroke, 3, 2), (x + 4, y, z + 5 + stroke, 1, 2), false)
    case .chat where side > 0: return (shoulder, (x + 1, y, z + 4, 2, 2), (x + 3, y, z + 5 + stride, 1, 1), false)
    case .sit, .wait: return (shoulder, (x, y, z + 3, 3, 2), (x + 3, side < 0 ? -3 : 1, z + 3, 1, 2), false)
    default:
      let swing = side * (gait?.swing ?? 0), bend = gait?.bend ?? 0
      let elbow = x - 1 + swing / 2 - bend / 2, hand = x - 1 + swing + bend / 2
      let wrist = z + 1 + bend / 2 + max(0, swing) * bend / 5
      return ((min(x - 1, elbow), y, z + 3, 2 + abs(x - 1 - elbow), 4),
              (min(elbow, hand), y, min(z + 3, wrist), 2 + abs(hand - elbow), 2 + abs(z + 3 - wrist)),
              (hand, y, wrist, 2, 2), side < 0 && role == .scholar) } }
  private var toolStroke: Int { siteWork && !welding ? [2, 1, -1, 0][beat] : stride }
  private var shovelGrip: Int { waist + 1 + 4 * stride }
  private func arms(_ s: inout Voxels) { let z = waist, x = lean, coat = self.coat, skin = duty == .fire || duty == .military ? Self.ink : self.skin, half = Scale.humanShoulderTexels / 2
    func piece(_ p: ArmPiece, _ color: UInt32, _ glow: UInt8 = 0) -> Voxels.Block { .init(p.x, p.y, p.z, p.width, 2, p.height, color, glow: glow) }
    for side in [-1, 1] { let pose = posedArm(x, side < 0 ? -half : half - 2, z, side)
      s.joint(piece(pose.shoulder, infected ? Self.shade(coat) : coat), piece(pose.sleeve, coat), piece(pose.hand, skin, abyssal ? 115 : outbreak ? 64 : 0))
      if duty == .fire { let p = pose.sleeve
        s.box(p.x + p.width - 1, p.y, p.z, 1, 2, p.height, Self.tape, emission: 55) }
      if pallid { let hand = pose.hand
        for claw in 0..<2 { s.box(hand.x + hand.width - 1, hand.y + claw, hand.z - claw, 2 + claw, 1, 1, 0xEAD5AE, emission: 105) } }
      if pose.book { s.box(pose.hand.x + 2, pose.hand.y, z, 1, 2, 3, 0xB03A3E) } }
    if aiming { let n = nozzle
      s.joint(.init(n.x - 7, -2, n.z - 1, 6, 3, 2, 0x2D3849, .metal), .init(n.x - 3, -2, n.z - 2, 3, 4, 4, 0x9C7446, .metal),
        .init(n.x - 1, -1, n.z - 1, 1, 2, 2, 0xCBE2E5, .metal))
      s.joint(.init(x + 4, -2, z - 2, 2, 2, n.z - z + 2, 0x593A30),
        .init(x + 2, -2, z - 4, 4, 2, 2, 0x593A30))
    } else if duty == .military { let n = nozzle, rise = elevatedAim ? 2 : 0
      s.joint(.init(x + 8, -3, z + 4 + 2 * rise, 2, n.y + 4, 2, coat), .init(x + 5, n.y - 1, z + 4 + rise, 2, 4 - n.y, 2, Self.ink))
      if hazmat { s.joint(.init(x + 4, -1, n.z - 1, 11, 2, 2, 0x315467, .metal), .init(n.x - 2, -2, n.z - 2, 2, 4, 4, 0x72F8EE, glow: 125))
      } else {
        s.box(x, n.y - 1, z + 5, 5, 3, 4, Self.ink, material: .metal)
        for i in 1...3 { s.box(n.x - 2 - 3 * i, n.y - 1, n.z - rise * i - 1, 3, 2, 3, 0x202A38, material: .metal) }
        s.joint(.init(x + 5, n.y - 1, z + 3 + rise, 2, 2, 6, 0x344256, .metal), .init(n.x - 2, n.y - 1, n.z - 1, 2, 2, 2, Self.ink, .metal), .init(x + 6, n.y - 1, z + 9 + rise, 4, 2, 1, 0x768996, .metal)) }
    } else if duty == .utility { let b = beacon
      if state == .workRepair { let h = shovelGrip
        for i in 0..<6 { s.box(x + 5 + i, -1, h - i, 2, 2, 2, Self.leather, material: .wood) }
        s.box(x + 10, -2, h - 6, 3, 4, 2, 0xB8C6D2, material: .metal) }
      s.joint(.init(b.x - 3, 2, b.z - 7, 6, 5, 5, 0x344859, .metal), .init(b.x - 3, 2, b.z - 3, 6, 5, 1, Self.hiVis),
        .init(b.x - 1, b.y - 1, b.z - 2, 2, 2, 2, beaconLit ? 0xFFE277 : 0xA46821, .glass, glow: beaconLit ? 255 : 0))
    } else if siteWork { let h = z + 5 + toolStroke
      if welding { s.joint(.init(x + 4, 3, h, 5, 2, 1, 0x424D62, .metal), .init(x + 8, 3, h, 2, 2, 1, 0xCAFAFF, glow: 235))
        for i in 0..<(beat == 1 ? 5 : 3) { s.box(x + 10 + (i * 3 + beat) % 6, 2 + (i * 5 + beat) % 7, h - (i * 3 + beat) % 8, 2, 1, 2, i & 1 == 0 ? 0xFFF6BA : 0xFFA648, emission: 255) }
      } else { s.joint(.init(x + 4, 3, h - 1, 2, 2, 5, Self.leather, .wood), .init(x + 2, 3, h + 3, 6, 3, 2, 0xB8C6D2, .metal)) }
    } else if lantern { s.stamp(Self.handLamp, x: lamp.x, y: lamp.y, z: lamp.z) } else if state == .studyInspect { s.stamp(Self.folio, x: x, z: z)
      s.box(x + 5, -3, z + 7, 1, beat < 2 ? 2 : 5, 1, 0x9CA6AA) } else if repairing {
      s.stamp(Self.wrench, x: x, z: z + stride)
      if stride < 0 { s.stamp(Self.sparks, x: x, z: z) } } else if oarGripX == nil && (state == .sit || state == .wait) { let phone = state == .wait && variant & 1 == 0
      s.box(x + 3, -1, z + 3 + beat, phone ? 1 : 2, 2, phone ? 3 : 2, phone ? 0x2F3446 : Self.cream) } }
  private static let canopy: [(x: Int, y: Int, z: Int, width: Int, light: Bool)] = { var runs: [(Int, Int, Int, Int, Bool)] = []
    for (z, radius) in [8, 7, 5, 3].enumerated() { Voxels.roundRows(radius, step: 1) { y, half in
        equalRuns(in: -half..<half, value: { x in
          let angle = atan2(Double(y) + 0.5, Double(x) + 0.5)
          return Int(floor((angle / .pi + 1) * 4)) & 1 == 1
        }) { x, width, pale in runs.append((1 + x, 2 + y, z, width, pale)) } } }
    return runs }()
  private func umbrella(_ s: inout Voxels) { let z = Scale.umbrellaHeightTexels - 5 + bob, panel = Self.coats[variant & 7]
    s.box(1, 4, waist + 7, 1, 1, z - waist - 7, Self.ink, material: .metal)
    for r in Self.canopy { s.box(r.x, r.y, z + r.z, r.width, 1, 1, r.light ? Self.cream : panel) }
    s.box(0, 1, z + 4, 2, 2, 1, Self.ink) }
  private static let fur: UInt32 = 0xED973F, white: UInt32 = 0xFFF2CE, dogCollar: VoxelKit = [.init(1, -3, 0, 1, 6, 1, 0xBA4141), .init(2, -3, 0, 5, 6, 3, fur), .init(6, -1, 1, 1, 2, 2, white)]
  private static let dogMouth: VoxelKit = [.init(7, -2, -1, 2, 4, 1, white), .init(7, -2, 0, 2, 4, 1, ink), .init(8, -1, 0, 2, 2, 1, 0xD37774)]
  private static let dogEars: VoxelKit = [.init(6, -2, 2, 1, 1, 1, ink), .init(6, 1, 2, 1, 1, 1, ink),
    .init(2, -3, 2, 2, 2, 2, fur), .init(3, -2, 3, 1, 1, 1, 0xEC8973), .init(2, 1, 2, 2, 2, 2, fur), .init(3, 1, 3, 1, 1, 1, 0xEC8973)]
  private func dog(_ s: inout Voxels) { let fur = Self.fur, white = Self.white, saddle: UInt32 = variant == 0 ? 0xD27E34 : 0x39313A, sitting = state == .sit, base = jump, body = base + 2 + bob
    if sitting { s.joint(.init(-5, -3, 0, 6, 6, 3, fur), .init(-5, -3, 2, 5, 6, 1, saddle), .init(-1, -3, 2, 5, 6, 3, fur))
    } else { for (x, y, diagonal) in [(-5, -3, 1), (-5, 1, -1), (1, -3, -1), (1, 1, 1)] {
        let swing = walking ? 2 * diagonal * stride : state == .cheer ? (x > 0 ? 1 : -1) : 0, lift = walking && beat == (diagonal == 1 ? 3 : 1) ? 1 : 0
        s.joint(.init(x + swing, y, base + lift, 2, 2, body - base - lift, fur), .init(x + swing, y, base + lift, 2, 2, 1, white)) }
      s.joint(.init(-6, -3, body, 10, 6, 3, fur), .init(-6, -3, body + 2, 8, 6, 1, saddle)) }
    s.joint(.init(3, -2, sitting ? 1 : body, 1, 4, sitting ? 4 : 2, white),
            .init(sitting ? -6 : 10 - Scale.corgiLengthTexels, -1 + stride, sitting ? 0 : body + 1, 1, 2, 2, fur))
    if sitting { for y in [-3, 1] { s.box(2, y, 0, 3, 2, 1, white) } }
    let z = base + bob + (sitting ? Scale.corgiSittingHeightTexels : Scale.corgiHeightTexels) - 4, bark = state == .barkCorgi && (beat == 4 || beat & 1 == 1)
    s.stamp(Self.dogCollar, z: z)
    s.joint(.init(7, -2, z + (bark ? 1 : 0), 2, 4, 2, white), .init(9, -1, z + 1, 1, 2, 1, Self.ink))
    if bark { s.stamp(Self.dogMouth, z: z) }
    s.stamp(Self.dogEars, z: z) } }

enum CityActorRole: String, Sendable { case medic, doctor, patient, exhausted, wanderer }
enum CityActorPose: String, CaseIterable, Sendable {
  case stand, stretcherCarry, kneelTend, rush, tendCot, clipboard, stretcherLie, cotLie, sitWrapped, slump, stumble, sitDown, lieRest, pushCart
  var gait: Bool { self == .stretcherCarry || self == .rush || self == .stumble || self == .pushCart }
  var collapse: Bool { self == .sitDown || self == .lieRest }
}

struct CityActorDress: Equatable, Sendable {
  var role: CityActorRole, pose: CityActorPose
  /// Both stretcher bearers travel in the same direction: the leading medic reaches back.
  var leading = false, onBench = false
  fileprivate var key: String { "\(role.rawValue):\(pose.rawValue):\(leading):\(onBench)" }
}

enum CityStretcherCarry {
  static let deckHeight = Float(Scale.world(Scale.Medical.carry))
  static let patientSeat = 2
  fileprivate static let handReachTexels = 6
  static let bearerSpan = Float(Scale.world(2 * (Scale.Medical.grip + handReachTexels)))
  /// Patient and stretcher share this midpoint in world space. +X on the model is the head end.
  static func patientAnchor(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    (a + b) * 0.5 + SIMD3(0, 0, deckHeight)
  }
}


enum CityActorPlacement {
  static let parapetClearance: CGFloat = 1.5
  static func streetDress(_ agent: CityAgentFrame) -> CityActorDress? {
    guard agent.z >= -0.01, agent.z <= Scale.plotSlabHeight + 0.01, !agent.afloat,
          !agent.shelteredIndoors, agent.scaffoldLift == nil, agent.remains == nil, agent.duty == nil else { return nil }
    if agent.standby { return .init(role: .medic, pose: agent.speed > 0 ? .rush : .stand) }
    let fatigue = Double(agent.fatigue)
    guard fatigue > 0, agent.archetype != .corgi else { return nil }
    let patience = Double(cityStableByteHash(agent.id) & 0xffff) / 65_536
    let pose: CityActorPose
    if agent.speed > 0 {
      guard patience < Curve.ss(1.8, 3.8, fatigue) else { return nil }
      pose = .stumble
    } else if agent.state == .sit {
      if patience < 0.30 * Curve.ss(2.8, 4.5, fatigue) { pose = .lieRest }
      else if patience < Curve.ss(2, 3.5, fatigue) { pose = .sitDown }
      else { return nil }
    } else if patience < Curve.ss(1.25, 3.5, fatigue) { pose = .slump }
    else { return nil }
    guard permits(pose, storey: 0, outdoors: true, z: agent.z, floor: agent.z) else { return nil }
    return .init(role: .exhausted, pose: pose)
  }
  /// Centre of the cart basket in front of a `.pushCart` figure. The cart already belongs to the figure's stack.
  static let cartOffset: CGFloat = 0.5

  /// `storey` is relative to the building/terrain, not absolute world Z.
  /// An elevated outdoor placement needs a known enclosing barrier ring and a centre facing inward.
  static func permits(_ pose: CityActorPose?, storey: Int, outdoors: Bool, z: CGFloat, floor: CGFloat,
                      parapetDistance: CGFloat? = nil, facingInward: Bool = false) -> Bool {
    let onFloor = abs(z - floor) <= Scale.world(1) / 2
    if pose == .lieRest, storey != 0 || !onFloor { return false }
    if pose == .sitDown, !onFloor || outdoors && storey > 0 { return false }
    guard outdoors, storey > 0 else { return true }
    guard let parapetDistance, parapetDistance >= parapetClearance, facingInward else { return false }
    // Roofs host standing or seated people only; no stretching out, kneeling, or animated gait.
    return pose == nil || pose == .stand || pose == .slump || pose == .sitWrapped
  }

  /// Returns an inward-facing safe centre for a roof **with** a closed barrier ring. A narrow roof cannot host people.
  static func rooftop(_ foot: CGPoint, within barrier: CGRect) -> (foot: CGPoint, angle: Int)? {
    guard barrier.width >= 2 * parapetClearance, barrier.height >= 2 * parapetClearance else { return nil }
    let interior = barrier.insetBy(dx: parapetClearance, dy: parapetClearance)
    let p = CGPoint(x: min(max(foot.x, interior.minX), interior.maxX), y: min(max(foot.y, interior.minY), interior.maxY))
    let inward = CGVector(dx: barrier.midX - p.x, dy: barrier.midY - p.y)
    return (p, CityVehicleHeading(direction: inward).angle)
  }
}

private extension CityVoxelActors {
  enum CareInk {
    static let medic: UInt32 = 0x2E8B57, medicBand: UInt32 = 0xD7F25C, medicPants: UInt32 = 0x5A6068
    static let coat: UInt32 = 0xF2F2EE, scrubs: UInt32 = 0x2A9D8F
    static let blanket: UInt32 = 0x6C8EBF, pillow: UInt32 = 0xF7F5EF
    static let bedroll: UInt32 = 0x5E6B4E, cart: UInt32 = 0xA9B0B7
  }
  struct CarePalette {
    let top, pants, shoe: UInt32
  }
  func carePalette(_ dress: CityActorDress) -> CarePalette {
    let pants: UInt32 = variant & 2 == 0 ? 0x343951 : 0x47506C
    let top = civilianCoat
    switch dress.role {
    case .medic: return .init(top: CareInk.medic, pants: CareInk.medicPants, shoe: Self.ink)
    case .doctor: return .init(top: CareInk.coat, pants: CareInk.scrubs, shoe: Self.ink)
    case .wanderer: return .init(top: Self.dye(top, 0x7A6248, 1, 2), pants: pants, shoe: Self.leather)
    case .patient, .exhausted: return .init(top: top, pants: pants, shoe: role == .worker ? Self.leather : Self.ink)
    }
  }

  func care(_ s: inout Voxels) {
    guard let dress else { return }
    let palette = carePalette(dress)
    switch dress.pose {
    case .stretcherLie, .cotLie, .lieRest: careLying(&s, dress, palette)
    case .sitDown, .sitWrapped: careSitting(&s, dress, palette)
    default: careUpright(&s, dress, palette)
    }
  }

  var careSkin: UInt32 { Self.skinColors[(variant >> 1) & 3] }
  var careHair: UInt32 { Self.hairColors[(variant * 5 + variant / 8) & 7] }

  func careHead(_ s: inout Voxels, _ role: CityActorRole, x: Int, y: Int, z: Int) {
    s.joint(.init(x - 2, y - 3, z, 5, 6, 6, careSkin),
            .init(x - 3, y - 3, z + 5, 6, 6, 2, role == .doctor ? CareInk.scrubs : careHair),
            .init(x - 3, y - 3, z + 1, 2, 6, 5, careHair))
    for eye in [-2, 1] { s.box(x + 2, y + eye, z + 2, 1, 1, 1, Self.ink) }
  }

  func careTorso(_ s: inout Voxels, _ role: CityActorRole, _ palette: CarePalette, x: Int, y: Int, z: Int, tall: Int) {
    s.joint(.init(-2 + x / 2, -3, z, 4, 6, 3, palette.top),
            .init(x - 2, y - 3, z + 2, 4, 6, tall - 2, palette.top),
            .init(x - 2, y - 3, z + tall - 1, 4, 6, 1, Self.tint(palette.top)))
    switch role {
    case .medic:
      s.box(x - 2, y - 3, z + 4, 4, 6, 1, CareInk.medicBand)
    case .doctor:
      s.box(x + 1, y - 1, z + 2, 1, 2, tall - 2, CareInk.scrubs)
      s.box(-2 + x / 2, -3, z - 3, 4, 6, 3, CareInk.coat)
    case .wanderer:
      s.joint(.init(x - 5, y - 4, z + 4, 3, 8, 3, CareInk.bedroll),
              .init(x - 5, y - 3, z + 6, 3, 1, 1, Self.leather),
              .init(x - 5, y + 2, z + 6, 3, 1, 1, Self.leather))
    case .patient:
      s.box(x - 3, y - 4, z + 1, 3, 8, tall - 1, CareInk.blanket)
    case .exhausted: break
    }
  }

  func careUpright(_ s: inout Voxels, _ dress: CityActorDress, _ p: CarePalette) {
    let pose = dress.pose, kneel = pose == .kneelTend, rush = pose == .rush, stumble = pose == .stumble
    let z = kneel ? 5 : Scale.humanHeightTexels - 15 + (gait?.bob ?? 0)
    let x = kneel ? 4 : pose == .tendCot ? 3 : stumble || pose == .slump ? 2 : gait?.lean ?? 0
    let sway = stumble ? stride : 0
    for side in [-1, 1] {
      let y = side * 2 - 1
      if kneel {
        let front = side == 1
        s.joint(.init(front ? 4 : -7, y, 0, front ? 4 : 6, 2, 1, p.shoe),
                .init(front ? 3 : -4, y, 1, front ? 3 : 5, 2, front ? 4 : 2, p.pants),
                .init(front ? -1 : -3, y, front ? 4 : 2, front ? 6 : 4, 2, front ? 2 : 4, p.pants))
      } else {
        let leg = gait?.leg(side), swing = leg?.x ?? 0, lift = leg?.lift ?? 0
        let knee = (z + lift) / 2, mid = leg?.knee ?? 0
        s.joint(.init(-1 + min(0, mid), y, knee, 2 + abs(mid), 2, z - knee + 1, p.pants),
                .init(-1 + min(mid, swing), y, lift + 1, 2 + abs(swing - mid), 2, knee - lift, p.pants),
                .init(swing - 1, y, lift, 3, 2, 1, p.shoe))
      }
    }
    let tall = kneel || pose == .slump ? 7 : 8
    careTorso(&s, dress.role, p, x: x, y: sway, z: z, tall: tall)
    careHead(&s, dress.role, x: x + (kneel ? 2 : 0), y: sway, z: z + tall)
    for side in [-1, 1] {
      let y = side * 4 - 1 + sway, reach = CityStretcherCarry.handReachTexels
      let hand: (x: Int, z: Int) = switch pose {
        case .stretcherCarry: (dress.leading ? -reach - 1 : reach - 1, Scale.texels(CGFloat(CityStretcherCarry.deckHeight)))
        case .kneelTend: (x + 6, z + 1)
        case .tendCot: (x + 6, z + 4)
        case .pushCart: (8, 13)
        case .clipboard: (x + 4, z + 4)
        default: (x - 1 + side * (gait?.swing ?? 0), z + (rush ? 3 : 0))
      }
      let handY = pose == .stretcherCarry ? side * Scale.Medical.rail - 1 : y
      let shoulderX = x - 1, shoulderZ = z + tall - 3
      let elbowX = (shoulderX + hand.x) / 2, elbowZ = (shoulderZ + hand.z) / 2, elbowY = (y + handY) / 2
      s.joint(.init(min(shoulderX, elbowX), min(y, elbowY), min(shoulderZ, elbowZ),
                    2 + abs(shoulderX - elbowX), 2 + abs(y - elbowY), 2 + abs(shoulderZ - elbowZ), p.top),
              .init(min(elbowX, hand.x), min(elbowY, handY), min(elbowZ, hand.z),
                    2 + abs(hand.x - elbowX), 2 + abs(handY - elbowY), 1 + abs(hand.z - elbowZ), p.top),
              .init(hand.x, handY, hand.z, 2, 2, 2, careSkin))
    }
    if pose == .clipboard {
      s.joint(.init(x + 4, -3, z + 5, 3, 6, 1, Self.leather, .wood), .init(x + 5, -2, z + 6, 2, 4, 1, CareInk.pillow))
    } else if pose == .pushCart { careCart(&s) }
  }

  func careSitting(_ s: inout Voxels, _ dress: CityActorDress, _ p: CarePalette) {
    let bench = dress.onBench && dress.pose == .sitWrapped
    let z = bench ? Scale.benchSeatHeightTexels + 1 : 3
    let wrapped = dress.role == .patient
    for y in [-3, 1] {
      s.joint(.init(-2, y, z - 2, 8, 2, 3, p.pants),
              .init(4, y, 1, 2, 2, max(1, z - 1), p.pants),
              .init(4, y, 0, 4, 2, 1, p.shoe))
    }
    careTorso(&s, dress.role, p, x: -1, y: 0, z: z, tall: 7)
    if wrapped {
      s.box(-3, -5, z + 1, 6, 10, 5, CareInk.blanket)
      s.box(1, -4, z - 1, 5, 8, 3, CareInk.blanket)
      s.box(2, -5, z + 5, 1, 10, 1, Self.tint(CareInk.blanket))
      s.box(-5, -3, z + 4, 2, 6, 3, CareInk.pillow)
    } else {
      for y in [-5, 3] {
        s.joint(.init(-3, y, z + 1, 2, 2, 5, p.top), .init(-1, y, z + 1, 4, 2, 2, p.top),
                .init(3, y, z + 1, 2, 2, 2, careSkin))
      }
    }
    careHead(&s, dress.role, x: wrapped ? -1 : 0, y: 0, z: z + 7)
  }

  func careLying(_ s: inout Voxels, _ dress: CityActorDress, _ p: CarePalette) {
    let wrapped = dress.pose != .lieRest || dress.role == .patient
    let bob = wrapped ? beat & 1 : 0
    // Changing posture does not stretch a resident to fill the available bed.
    s.box(-4, -3, 0, 10, 6, 4, p.top)
    for y in [-3, 1] {
      s.joint(.init(-10, y, 0, 8, 2, 3, p.pants), .init(-12, y, 0, 2, 2, 3, p.shoe))
      let arm = y == -3 ? -5 : 3
      s.joint(.init(-2, arm, 0, 7, 2, 2, p.top), .init(-4, arm, 0, 2, 2, 2, careSkin))
    }
    if wrapped {
      s.joint(.init(-12, -5, 1, 18, 10, 3, CareInk.blanket),
              .init(-4, -4, 4, 10, 8, 1 + bob, CareInk.blanket),
              .init(5, -5, 4, 1, 10, 1 + bob, Self.tint(CareInk.blanket)))
      s.box(6, -4, 0, 6, 8, 2, CareInk.pillow)
    }
    let z = wrapped ? 2 : 0
    s.joint(.init(6, -3, z, 6, 6, 4, careSkin), .init(10, -3, z + 1, 2, 6, 4, careHair))
    for y in [-2, 1] { s.box(8, y, z + 4, 1, 1, 1, Self.ink) }
  }

  func careCart(_ s: inout Voxels) {
    let x = Scale.texels(CityActorPlacement.cartOffset), r = 7
    s.box(8, -6, 13, 2, 12, 2, CareInk.cart, material: .metal)
    s.box(x - r, -6, 7, 2 * r, 12, 2, CareInk.cart, material: .metal)
    for y in [-6, 5] {
      s.box(9, y, 8, 2, 1, 6, CareInk.cart, material: .metal)
      s.box(x - r, y, 15, 2 * r, 1, 1, CareInk.cart, material: .metal)
      for dx in Swift.stride(from: -r, to: r, by: 3) {
        s.box(x + dx, y, 8, 1, 1, 7, CareInk.cart, material: .metal)
      }
      for wheel in [x - 5, x + 4] {
        s.box(wheel, y, 2, 1, 1, 6, CareInk.cart, material: .metal)
        s.box(wheel - 1, y - 1, 0, 3, 2, 3, Self.ink)
      }
    }
    for end in [x - r, x + r - 1] {
      s.box(end, -5, 15, 1, 10, 1, CareInk.cart, material: .metal)
      s.box(end, -1, 9, 1, 2, 6, CareInk.cart, material: .metal)
    }
    s.joint(.init(x - 4, -4, 9, 6, 8, 4, CareInk.bedroll), .init(x + 2, -3, 9, 4, 6, 5, 0xA8835A, .wood))
  }
}
extension CityRenderer {
  func drawVoxelActor(_ actor: CityVoxelActors, key: String? = nil, context: inout CityInk, at foot: CGPoint, beat: Double, surfaceZ: CGFloat = 0, lift: CGFloat = 0,
            hitSink: CitySceneHitSink? = nil, hit: CitySceneEntity? = nil) {
    let pose = key ?? actor.key
    func build() -> CityVoxelStack { actor.model(for: pose).stack }
    if shadowLighting != nil { let ground = CGPoint(x: foot.x, y: foot.y + lift * IsoProjection.fz), elevation = Scale.texels(lift)
      return drawVoxelShadow(context: &context, key: pose, at: ground, angle: actor.angle, scale: actor.bodyScale, elevation: elevation, build: build) }
    drawVoxel(context: &context, key: pose, at: foot, angle: actor.angle, surfaceZ: surfaceZ + lift, scale: actor.bodyScale, hitSink: hitSink, hit: hit, build: build)
  } }
// MARK: - Kaiju
enum CityVoxelKaiju { static func worldBox(_ pose: KaijuPose, still: Bool = false) -> CityWorldBox { KaijuRig(pose, still: still).geometry.world }
  static func bounds(_ pose: KaijuPose, still: Bool) -> CGRect { KaijuRig(pose, still: still).geometry.projected } }
// Turn every socket with the body; mirror the near limbs and tail across its local axis.
struct KaijuRig {
  private static let library = ActorModel.Library(capacity: 128)

  let pose: KaijuPose, heave, rear, wag, curl, beam: CGFloat, power: Float
  private let gait: CGFloat
  let recoil: CGFloat
  var open: Bool { rear > 0.38 || beam > 0 || pose.target != nil && pose.dorsalCharge > 0.71 }
  let angle: Int
  var headAngle: Int { pose.target == nil ? (angle + pose.glance) & 15 : angle }
  var side: Int { pose.heading < 0 ? -1 : 1 }
  init(_ pose: KaijuPose, still: Bool, night: Double = 0) { let charge = CGFloat(pose.dorsalCharge), breath = still ? 0 : sin(pose.tailPhase * 1.45) * (0.9 + charge), rear = max(pose.roar, pose.skyBeam * 0.9)
    let heading = pose.target.map { atan2($0.y - pose.y, $0.x - pose.x) } ?? pose.travelYaw
    angle = heading.map { Voxels.angleStep(heading: $0) } ?? (pose.heading < 0 ? 4 : 0)
    (self.pose, gait, self.rear, beam) = (pose, sin(pose.step * 2 * .pi), rear, pose.target == nil ? 0 : pose.skyBeam)
    recoil = still ? 0 : beam * (1.28 + 0.72 * sin(pose.tailPhase * 19))
    (heave, power) = (pose.bob * 3 + breath + abs(gait) * pose.liveliness * 1.5 - recoil * 0.52, (0.18 + 0.86 * Float(charge) + 0.46 * Float(rear)) * (1 + 0.42 * Float(night)))
    (wag, curl) = still ? (0, 0) : (sin(pose.tailPhase) * (2 + 3 * charge), sin(pose.tailPhase - 0.65) * (3 + 5 * charge)) }
  func world(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> XYZ {
    ActorModel.socket(.init(Float(x), Float(y) * Float(side), Float(z)), yaw: angle, at: .init(Float(pose.x), Float(pose.y), 0), density: CityScale.density(Scale.kaijuScale)) }
  func step(_ near: Bool) -> (x: CGFloat, lift: CGFloat, lane: CGFloat, swing: CGFloat) {
    let phase = CGFloat(Motion.cycle(Double(pose.step) + (near ? 0.5 : 0), period: 1)), travel = phase < 0.5 ? -cos(phase * 2 * .pi) : 3 - 4 * phase
    let lift = max(0, sin(phase * 2 * .pi)) * pose.liveliness, swing = gait * pose.liveliness * (near ? 1 : -1)
    return (travel * pose.stride * CityScale.density(Scale.kaijuScale), lift * 6, near ? 15 : -15, swing) }
  func footContact(near: Bool) -> CGPoint { let (x, _, lane, _) = step(near), p = world(x + 5, lane, 0)
    return CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
  private var torso: XYZ { world(-recoil, 0, heave) }
  private var skull: XYZ { world(8 - rear * 3 - recoil + gait * pose.liveliness, 0, heave * 1.32 + rear * 6) }
  private var tail: XYZ { world(0, wag, 0) }
  private var tipWag: CGFloat { wag + curl * 0.5 }
  private var tailTip: XYZ { world(0, tipWag, 0) }
  var groundContact: Path { var path = Path()
    let grid = CityPixelGrid.detail
    func outline(_ points: [(CGFloat, CGFloat)]) { grid.addPolygon(&path, points.map { IsoProjection.project(world($0.0, $0.1, 0)) }) }
    outline([(-74, 19 + tipWag), (-64, 12 + tipWag), (-51, 6 + wag), (-28, -4 + wag), (-8, -11),
             (11, -10), (17, 0), (11, 10), (-8, 11), (-28, 11 + wag), (-51, 16 + wag), (-65, 21 + tipWag)])
    for near in [false, true] { let (x, lift, y, _) = step(near), spread = 11 - lift * 0.42
      outline([(x - 11, y - 5), (x - 6, y - spread), (x + 14, y - spread), (x + 24, y - 5),
               (x + 24, y + 5), (x + 13, y + spread), (x - 5, y + spread), (x - 11, y + 5)]) }
    return path }
  func forEachPart(sweep: Bool = false, _ visit: (String, ActorModel, XYZ) -> Void) {
    func part(_ name: String, _ origin: XYZ, yaw: Int? = nil, swing: CGFloat = 0, _ sculpt: () -> Voxels) { let key = "kaiju.\(name)"
      let model = Self.library.posed(key, angle: yaw ?? angle, scale: Scale.kaijuScale, sculpt)
      if sweep, swing > 0 { visit(key, model, world(0, -swing, 0)); visit(key, model, world(0, swing, 0)) } else { visit(key, model, origin) } }
    // Cache the advancing wave per body section, not a whole new rig per frame.
    let charged = min(7, Int(pose.dorsalCharge * 8)), tip = min(2, charged), tailOn = charged >= 3, back = min(3, max(0, charged - 3))
    part("tip.\(side).\(tip)", tailTip, swing: 9) { KaijuSculpt.tail(tip: true, side: side, lit: tip) }
    part("tail.\(side).\(tailOn)", tail, swing: 5) { KaijuSculpt.tail(tip: false, side: side, lit: tailOn ? 1 : 0) }
    for near in [false, true] { if near { part("trunk.\(back)", torso) { KaijuSculpt.trunk(lit: back) } }
      let (x, lift, lane, swing) = step(near), flank = near ? side : -side
      part("leg", world(x, lane, lift), KaijuSculpt.leg)
      part("arm.\(flank).\(open)", world(2 * swing - recoil, 0, heave + swing * 3)) { KaijuSculpt.arm(side: flank, raised: open) } }
    part("head.\(open).\(charged == 7)", skull, yaw: headAngle) { KaijuSculpt.skull(open: open, lit: charged == 7) } }
  var strikeFootprint: CGRect { var extent = CGRect.null
    forEachPart(sweep: true) { _, model, p in extent = extent.union(model.worldBox(at: .init(x: CGFloat(p.x), y: CGFloat(p.y))).footprint) }
    return extent.cityInset(-0.05) }
  var strikeLegs: (CGRect, CGRect) {
    let model = Self.library.posed("kaiju.leg", angle: angle, scale: Scale.kaijuScale, KaijuSculpt.leg)
    func bounds(_ near: Bool) -> CGRect { let (x, lift, lane, _) = step(near)
      return IsoProjection.bounds(model.silhouette, at: IsoProjection.project(world(x, lane, lift))).cityInset(-2) }
    return (bounds(false), bounds(true)) }
  var geometry: (world: CityWorldBox, projected: CGRect) { var world: CityWorldBox?, projected = CGRect.null
    forEachPart { _, model, p in let part = model.worldBox(at: .init(x: CGFloat(p.x), y: CGFloat(p.y)), z: CGFloat(p.z))
      (world, projected) = (world.map { $0.union(part) } ?? part, projected.union(IsoProjection.bounds(model.silhouette, at: IsoProjection.project(p)))) }
    return (world!, projected) }
  func headSocket(_ p: XYZ) -> XYZ { ActorModel.socket(p, yaw: headAngle, at: skull, density: CityScale.density(Scale.kaijuScale)) }
  func spinePower(_ order: Int) -> Float { min(1, max(0, Float(pose.dorsalCharge) * 8 - Float(order))) }
  func forEachSpine(_ visit: (XYZ, Float, Int) -> Void) { let flip = SIMD3(1, Float(side), 1)
    for (i, spine) in KaijuSculpt.chargingSpines.enumerated() { let (p, mount) = spine
      let (socket, yaw, pivot) = switch mount {
      case .tip: (p * flip, angle, tailTip); case .tail: (p * flip, angle, tail)
      case .back: (p, angle, torso); case .nape: (p, headAngle, skull) }
      visit(ActorModel.socket(socket, yaw: yaw, at: pivot, density: CityScale.density(Scale.kaijuScale)), spinePower(i), i) } }
  var mouth: XYZ { headSocket(KaijuSculpt.mouth) }
  var beamTip: XYZ { pose.target.map { .init(Float($0.x), Float($0.y), Float(pose.targetZ)) } ?? mouth } }
extension Voxels {
  // Slice tangent ellipsoid chords. Clipping the bottom must not move the sample for normals or color.
  fileprivate mutating func sculptOval(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int, step: Int, material: CityVoxelMaterial = .matte, glow: UInt8, clipAtWaterline: Bool = false,
    trim: (Int, Int, Int) -> Int = { _, _, depth in depth }, tone: (Float, Float, Float, Int, Int) -> UInt32) { for k in pitches(-rz, rz, step) {
      let full = min(step, rz - k), base = z + k, row = clipAtWaterline ? max(0, base) : base, height = base + full - row
      guard height > 0 else { continue }
      let v = (Float(k) + Float(full) * 0.5) / Float(rz), ring = 1 - v * v, extent = max(1, Int((Float(rx) * sqrt(ring)).rounded()))
      for i in pitches(-extent, extent, step) { let width = min(step, extent - i), u = (Float(i) + Float(width) * 0.5) / Float(rx), t = sqrt(max(0, ring - u * u)), px = x + i
        let depth = trim(px, row, max(1, Int((Float(ry) * t).rounded()))), inner = depth * 2 / 3, nx = u * Float(ry) / Float(rx), nz = v * Float(ry) / Float(rz)
        if inner > 0 { box(px, y - inner, row, width, inner * 2, height, tone(u, v, 0, px, row), material: material, emission: glow, normal: .init(nx, 0, nz)) }
        for sign in [-1, 1] { let w = Float(sign) * t
          box(px, y + (sign > 0 ? inner : -depth), row, width, depth - inner, height, tone(u, v, w, px, row), material: material, emission: glow, normal: .init(nx, w, nz)) } } } } }
private struct KaijuSculpt {
  private var stack = Voxels()
  private static let hide: UInt32 = 0x37474A, deep: UInt32 = 0x242E36, ridge: UInt32 = 0x54666A
  private static let belly: UInt32 = 0x4A5150, ink: UInt32 = 0x151B24, bone: UInt32 = 0xB3AE99
  static let mouth = XYZ(51, 0, 68)
  private mutating func oval(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int, _ color: UInt32,
                             step: Int = 2, scales: Bool = false, ribs: Bool = false) {
    func chip(_ x: Int, _ row: Int) -> Int { let tile = (x + 120 + (row / 5 & 1) * 3) / 5
      return (tile * 37 + row / 5 * 71 + tile * row / 5) & 31 }
    stack.sculptOval(x, y, z, rx, ry, rz, step: step, glow: 0, trim: { x, row, depth in
      if ribs && row % 7 < 2 { return max(1, depth - 1) }
      return scales && chip(x, row) >= 28 ? depth + 1 : depth
    }) { _, _, _, x, row in
      if ribs { return row % 7 < 2 ? Self.deep : color }
      guard scales else { return color }
      let tone = chip(x, row)
      return tone < 5 ? Self.deep : tone >= 28 ? Self.ridge : color } }
  private struct Plate { let x, y, z, height, rake: Int
    init(_ x: Int, _ y: Int, _ z: Int, _ height: Int, _ rake: Int) { (self.x, self.y, self.z, self.height, self.rake) = (x, y, z, height, rake) }
    func spineX(_ row: Int) -> Int { x - rake * row / height }
    var charge: XYZ { let row = height * 3 / 4
      return .init(Float(spineX(row)), Float(y), Float(z + row)) } }
  private static let tipCrests: [Plate] = [.init(-70, 17, 5, 8, 6), .init(-59, 13, 7, 12, 8)]
  private static let tailCrests: [Plate] = [.init(-43, 7, 11, 16, 11)]
  private static let backCrests: [Plate] = [.init(-26, 0, 30, 23, 15), .init(-22, 0, 47, 33, 17), .init(-12, 0, 62, 34, 19)]
  private static let nape = Plate(-6, 0, 71, 15, 8)
  enum SpineMount { case tip, tail, back, nape }
  static let chargingSpines: [(XYZ, SpineMount)] = tipCrests.map { ($0.charge, .tip) }
    + tailCrests.map { ($0.charge, .tail) } + backCrests.map { ($0.charge, .back) } + [(nape.charge, .nape)]
  private mutating func blade(_ p: Plate, side: Int = 1, lit: Bool = false) { let y = p.y * side
    for j in 0..<p.height { let x = p.spineX(j), z = p.z + j, left = p.height - j, d = max(1, (left + 5) / 8)
      let root = p.height / 3, fork = p.height * 2 / 3 + p.x % 3, split = j > root && j < fork
      let back = max(1, left / 5) + (split ? max(0, (fork - j) / 2) : 0), front = max(1, left / 4), hot = j >= root
      let crystal: UInt32 = lit ? (hot ? 0x4CF6FF : 0x078AC6) : hot ? 0x488095 : 0x293F53
      stack.box(x - back, y - d, z, back + front, 2 * d, 1, crystal, emission: lit ? 232 : 25)
      stack.box(x, y - d, z, min(2, front), 2 * d, 1, lit ? 0xF0FFFF : hot ? 0xABD1D2 : 0x408093, emission: lit ? 255 : hot ? 125 : 38)
      if split { stack.box(p.spineX(root) - back - (j - root) * 2, y - 1, z, max(2, fork - j), 2, 1, lit ? 0xD8FFFF : 0x75A2AF, emission: lit ? 255 : 55) } } }
  private typealias BodySlice = (x: Int, y: Int, z: Int, rx: Int, ry: Int, rz: Int, pigment: UInt32)
  private static func sculpt(_ slices: [BodySlice], side: Int = 1, _ detail: (inout Self) -> Void) -> Voxels { var s = Self()
    for p in slices { s.oval(p.x, p.y * side, p.z, p.rx, p.ry, p.rz, p.pigment, scales: true) }
    detail(&s)
    return s.stack }
  private static let torso: [BodySlice] = [(-10, 0, 29, 21, 20, 21, hide), (-2, 0, 48, 24, 20, 23, hide),
    (12, 0, 58, 21, 15, 16, hide), (18, 0, 64, 14, 12, 10, deep)]
  static func trunk(lit: Int) -> Voxels { sculpt(torso) { s in
    s.oval(10, 0, 33, 14, 15, 19, belly, ribs: true)
    for (i, p) in backCrests.enumerated() {
      s.blade(p, lit: i < lit)
      for y in [-9, 9] { s.blade(.init(p.x + 5, y, p.z - 1, p.height / 2, p.rake * 2 / 3), lit: i < lit) } } } }
  private static let tailBase: [BodySlice] = [(-16, 0, 24, 16, 12, 14, deep), (-29, 3, 15, 15, 11, 11, hide),
    (-43, 8, 8, 13, 8, 8, hide), (-51, 11, 5, 11, 6, 5, hide)]
  private static let tailTip: [BodySlice] = [(-56, 12, 5, 11, 6, 5, hide), (-65, 16, 4, 9, 4, 4, hide),
    (-72, 18, 5, 6, 3, 4, hide), (-76, 19, 8, 4, 2, 3, ridge)]
  static func tail(tip: Bool, side: Int, lit: Int) -> Voxels { sculpt(tip ? tailTip : tailBase, side: side) { s in
    for (i, p) in (tip ? tipCrests : tailCrests).enumerated() { s.blade(p, side: side, lit: i < lit) }
    if !tip { s.blade(.init(-30, 3, 19, 17, 11), side: side, lit: lit > 0) } } }
  private static let haunch: [BodySlice] = [(-6, 0, 26, 16, 13, 18, hide), (4, 0, 17, 12, 10, 11, hide),
    (-3, 0, 10, 10, 8, 9, deep), (5, 0, 5, 15, 10, 5, hide)]
  static func leg() -> Voxels { sculpt(haunch) { s in
    s.stack.box(-6, -8, 0, 22, 16, 3, deep)
    for lane in [-7, 0, 7] { let toe = lane == 0 ? 21 : 18
      s.oval(toe - 4, lane, 4, 7, 4, 4, hide)
      s.stack.joint(.init(toe, lane - 2, 1, 4, 4, 3, bone), .init(toe + 4, lane - 1, 0, 2, 2, 2, bone)) } } }
  static func arm(side: Int, raised: Bool) -> Voxels { let h = raised ? 6 : 0
    return sculpt([(8, 17, 49, 8, 7, 10, hide), (14, 21, 41, 7, 6, 7, deep), (20, 23, 41 + h, 8, 5, 5, hide)], side: side) { s in
      for finger in -1...1 { let y = (22 + finger * 3) * side, x = 24 - abs(finger)
        s.stack.joint(.init(x, y - 1, 39 + h, 5, 2, 3, hide), .init(x + 4, y - 1, 37 + h, 2, 2, 3, bone)) } } }
  static func skull(open: Bool, lit: Bool) -> Voxels { sculpt([(-2, 0, 68, 12, 11, 11, hide), (8, 0, 71, 13, 13, 13, hide)]) { s in
    s.blade(nape, lit: lit)
    // Stepped cross sections, with a lower nose bridge and a blunt, squared muzzle.
    for (x, w, half, z, h) in [(7, 13, 13, 67, 15), (20, 11, 11, 70, 11), (31, 9, 9, 71, 9),
                               (40, 8, 8, 72, 7), (48, 4, 6, 73, 5)] {
      s.stack.box(x, -half, z, w, 2 * half, h, hide)
      s.stack.box(x, -half + 2, z + h, w, 2 * half - 4, 1, ridge) }
    let drop = open ? 7 : 0
    s.stack.joint(.init(5, -11, 61, 14, 22, 10, deep), .init(17, -10, 63 - drop / 2, 13, 20, 7, deep),
                  .init(28, -8, 64 - drop, 21, 16, 6, hide))
    s.stack.box(19, -7, 64, 15, 14, 8, ink)
    if open { s.stack.box(30, -6, 64, 20, 12, 7, lit ? 0x31E8FF : 0x276A7E, emission: lit ? 255 : 162)
      s.stack.box(45, -4, 66, 6, 8, 5, 0xD5FFFF, emission: 255) }
    for side in [-1, 1] {
      // The sloped socket/brow hides all but a thin amber slit.
      for (x, w, lane, z) in [(13, 5, 13, 78), (18, 4, 12, 77), (22, 4, 11, 76)] {
        s.stack.box(x, side < 0 ? -lane - 2 : lane - 2, z - 2, w, 4, 4, ink)
        s.stack.box(x - 1, side < 0 ? -lane - 3 : lane - 2, z + 1, w + 1, 5, 2, ridge)
        s.stack.box(x, side < 0 ? -lane - 4 : lane + 1, z - 1, w, 3, 2, 0xFF952B, emission: 255)
        s.stack.box(x + 1, side < 0 ? -lane - 4 : lane + 3, z, w - 2, 1, 1, 0xFFE386, emission: 255) }
      s.stack.joint(.init(42, side < 0 ? -9 : 7, 75, 5, 2, 3, ink), .init(32, side < 0 ? -9 : 7, 68 - drop, 14, 2, 2, belly), .init(11, side * 12 - 2, 81, 10, 4, 3, ridge))
      for (x, lane) in [(26, 10), (34, 8), (43, 7), (48, 5)] {
        s.stack.box(x, lane * side - 1, open ? 67 : 69, 2, 2, open ? 5 : 3, bone) }
      if open { s.stack.box(39, 7 * side - 1, 62, 2, 2, 3, bone) } } } }
}
extension CityRenderer {
  func gatherKaijuLights(into field: CityVoxelFrame, pose: KaijuPose) { let rig = KaijuRig(pose, still: reduceMotion, night: field.sample.night), cyan: UInt32 = 0x39E6FF
    let overload = Curve.ss(0.48, 0.86, pose.dorsalCharge)
    if pose.dorsalCharge > 0 { rig.forEachSpine { point, strength, i in
      if strength > 0.04 && i.isMultiple(of: 2) {
        let glow = CityVoxelCivic.mix(cyan, 0xEFFDFF, overload)
        field.add(.world(point, glow, 7 + 4 * Float(overload), strength * (rig.power + Float(overload) * 2)))
        if overload > 0.03 { field.add(.world(point - SIMD3(0, 0, 1.5), 0xFF3B2B, 6, strength * Float(overload * 2.7))) }
      } } }
    if rig.open, pose.target != nil { field.add(.world(rig.mouth, cyan, 5, 2.5 * rig.power)) }
    if rig.beam > 0 { VolumetricPlume.illuminate(field, rig.mouth, to: rig.beamTip, color: cyan, power: rig.power * Float(rig.beam)) } }
  func drawVoxelKaiju(context: inout CityInk, pose: KaijuPose, hitSink: CitySceneHitSink? = nil, hit: CitySceneEntity? = nil) { guard let frame = voxelFrame else { return }
    let rig = KaijuRig(pose, still: reduceMotion, night: frame.sample.night)
    if let lighting = shadowLighting {
      let alpha = 1.45 * lighting.contactOpacity
      if alpha > 0.02 {
        context.fill(rig.groundContact, with: .color(CityFantasyFX.color(0x171F1D).opacity(min(1, alpha))), style: FillStyle(antialiased: false)) }
      return }
    let base = IsoProjection.project(rig.world(0, 0, 0))
    rig.forEachPart { key, model, position in drawVoxel(context: &context, key: key, at: IsoProjection.project(position), angle: model.angle,
            surfaceZ: CGFloat(position.z), lightCenter: base, scale: model.scale, hitSink: hitSink, hit: hit) { model.stack } } } }
// MARK: - Golem & meadow
struct CityVoxelTitan {
  enum Gait: UInt8, Sendable { case rest, stride, kneel }
  static let angle = 15, scale = Scale.titanScale, resting = Self(wake: 0, load: 0, winking: false, beat: 0, reduceMotion: true)
  private static let library = ActorModel.Library(capacity: 96)
  typealias Part = (key: String, model: ActorModel)
  private(set) var legs: (far: Part, near: Part)?
  private func part(_ key: String, _ carve: (inout Carving) -> Void) -> Part {
    (key, Self.library.posed(key, angle: yaw, scale: Self.scale) { var c = Carving(); carve(&c); return c.stack }) }
  static func center(in bounds: CGRect, civicPlots: [CityPlot] = []) -> CGPoint { let pivot = CGPoint(x: bounds.maxX - 45, y: bounds.maxY - 32)
    guard !civicPlots.isEmpty else { return pivot }
    // The guardian keeps the near shore, facing the city, as close as he can stand without hiding a machine.
    let sites = civicPlots.map { LandingSite(plot: $0).sweptFootprint }, hull = sites.reduce(CGRect.null) { $0.union($1) }
    let body = resting.worldBox(at: .zero), meadow = body.footprint.union(CityVoxelGolemMeadow.footprint(center: body.footprint.cityCenter)).cityInset(-3)
    let across = sites.map { $0.midX - $0.midY }, axis = (across.min()! + across.max()!) / 2, shade = body.maxZ * IsoProjection.raySlope * 0.55
    var reach = hull.minX + hull.minY
    while reach < hull.maxX + hull.maxY + 160 {
      let p = CGPoint(x: (reach + axis) / 2, y: (reach - axis) / 2), r = meadow.offsetBy(dx: p.x, dy: p.y)
      // Nothing may lie behind him within his height, and no island may float between him and the viewer.
      if sites.allSatisfy({ s in max(r.minX - s.maxX, r.minY - s.maxY, -400) >= min(r.maxX - s.minX, r.maxY - s.minY, shade + CityWorldLayout.nearBank) }) { return p }
      reach += 2 }
    return .init(x: (reach + axis) / 2, y: (reach - axis) / 2) }
  private func bounds<T>(_ get: (ActorModel) -> T, union: (T, T) -> T) -> T { let main = get(body.model)
    return legs.map { union(union(main, get($0.far.model)), get($0.near.model)) } ?? main }
  func worldBox(at center: CGPoint, surfaceZ: CGFloat = 0) -> CityWorldBox { bounds({ $0.worldBox(at: center, z: surfaceZ) }) { $0.union($1) } }
  var silhouette: CGRect { bounds({ $0.silhouette }) { $0.union($1) } }
  let yaw: Int, key: String
  private let rise, wave: Int, stride: Int?, wink, braced: Bool, lidStage: Int, load: Float
  private var awake: Bool { lidStage > 0 }
  private var shoulder: Int { Self.shoulderZ(rise) }
  private var head: Int { shoulder + 30 }
  private var chinY: Int { 22 - rise }
  private var core: Int { shoulder - 16 }
  private var glow: UInt8 { UInt8(82 + rise * 36 + lidStage * 4) }
  private var rune: UInt32 { braced ? 0x9DFF83 : awake ? 0x63E5DD : 0xD08B51 }
  init(wake: Double, load: Double, winking: Bool, beat: Double, reduceMotion: Bool, yaw: Int = CityVoxelTitan.angle, gait: Gait = .rest, step: Int = 0, braced: Bool = false) {
    (rise, wink, self.load, self.yaw, self.braced) = (gait == .rest ? Self.pose(wake, winking) : 4, winking, Float(load), yaw, braced || gait == .kneel)
    lidStage = winking ? 4 : Int(ceil(min(1, max(0, wake * 2)) * 4))
    stride = gait == .stride ? (reduceMotion ? 0 : step) : nil
    let wavePhase = stride == nil && winking && !reduceMotion ? [0, -1, 1, -1, 0, 0, 0, 0][Int(beat * 3) & 7] : 0
    wave = self.braced ? min(0, wavePhase) : wavePhase
    let form = stride == nil ? "planted" : "torso"
    key = "titan.\(form).\(rise).\(wave).\(lidStage).\(wink).\(self.braced)"
    if let stride {
      func limb(_ side: Int) -> Part { part("\(key).limb.\(side).\(stride)") { leg(&$0, side); arm(&$0, side) } }
      let axis = turned(.init(32, 19 * stride, 0)), near = axis.x + axis.y >= 0 ? 1 : -1
      legs = (limb(-near), limb(near)) } }
  private static func pose(_ wake: Double, _ winking: Bool) -> Int { winking ? 4 : min(4, max(0, Int((wake * 4).rounded()))) }
  // Keep interlocking fingers, feet and meadow rocks in one depth raster when planted.
  var body: Part { part(key) { c in
      if legs == nil { for side in [-1, 1] { leg(&c, side) } }
      torso(&c)
      for side in [-1, 1] { shoulder(&c, side); if legs == nil { arm(&c, side) } }
      face(&c) } }
  private static func point(_ position: Texel, at anchor: CGPoint, angle: Int) -> CGPoint { IsoProjection.socket(Voxels.rotated(XYZ(position), angle: angle), scale: scale, at: anchor) }
  private func turned(_ position: Texel) -> XYZ { Voxels.rotated(XYZ(position), angle: yaw) }
  private func eye(_ side: Int) -> Texel { .init(-8 + side * 9, chinY + 4, head) }
  private var heartSocket: Texel { .init(0, 20, core + 2) }
  private static func shoulderZ(_ rise: Int) -> Int { 78 + rise * 6 }
  func headSocket(at anchor: CGPoint) -> CGPoint { Self.point(SIMD3(-8, chinY - 17, head + 29), at: anchor, angle: yaw) }
  static func shoulderCanopy(at anchor: CGPoint, wake: Double, winking: Bool, angle: Int = CityVoxelTitan.angle) -> CGPoint { point(.init(46, 2, shoulderZ(pose(wake, winking)) + 17), at: anchor, angle: angle) }
  static func shoulderPerches(at anchor: CGPoint, wake: Double, winking: Bool, angle: Int = CityVoxelTitan.angle) -> [CGPoint] { let shoulder = shoulderZ(pose(wake, winking))
    return [point(SIMD3(-42, -14, shoulder + 19), at: anchor, angle: angle), point(SIMD3(36, -9, shoulder + 17), at: anchor, angle: angle)] }
  var lights: [CityPixelLight] { func light(_ p: Texel, _ color: UInt32, _ radius: Float, _ power: Float) -> CityPixelLight { CityPixelLight(position: turned(p), color: color, radius: radius, intensity: power) }
    let heart = light(heartSocket &+ SIMD3(0, 6, 0), rune, 20 + 7 * load, 0.18 + 0.80 * load)
    guard awake else { return [heart] }
    let eyePower = wink ? 1 : (0.20 + 0.72 * load) * Float(lidStage) / 4, offset = Texel(0, 3, 2), near = light(eye(1) &+ offset, 0xFFAC42, 15, eyePower)
    if wink { return [heart, near] }
    return [heart, near, light(eye(-1) &+ offset, 0xFFAC42, 14, 0.85 * eyePower)] }
  /// Where a boot stands, in texels from the middle: to the side, ahead, and off the ground.
  func boot(_ side: Int) -> SIMD3<Float> { let step = side * (stride ?? 0); return .init(Float(side * 24), Float(stride == nil ? 24 - 6 * side : 3 + step * 19), step > 0 ? 10 : 0) }
  static let sole: Float = 17
  private func leg(_ c: inout Carving, _ side: Int) { let b = boot(side), x = Int(b.x), y = Int(b.y), h = Int(b.z)
    let knee = 22 + rise * 2 + h
    if stride == nil { for (u, v, r) in [(47, -32, 17), (61, -21, 13), (70, -9, 8), (75, 1, 5), (62, 14, 6)] { c.rock(side * u, v, r - 1, r, r - 1, r, 0x747685) } }
    c.stack.joint(.init(x - 10, y / 2 - 14, h + 9, 20, 21, knee, 0x3A3E49), .init(x - 12, -19 + y / 4, knee, 24, 22, core - knee - 9, 0x515662))
    c.rocks((x, y, h + 9, 16, 19, 10, 0x737C83), (x, y / 2 + 4, knee, 15, 15, 13, 0x959C9D))
    for i in -1...1 { c.stack.box(x + 9 * i - 4, y + 8, h, 8, 16 - abs(i) * 3, 10, 0xA7A69C, material: .stone) } }
  private func torso(_ c: inout Carving) {
    c.rocks((0, -9, core - 24, 33, 18, 13, 0x555962), (0, -8, core, 24, 19, 28, 0x3E4450), (-5, -7, shoulder + 10, 17, 14, 15, 0x2E333D))
    for side in [-1, 1] { for i in 0..<3 { let x = side * (12 + i * 4)
      c.rock(x, -4, core - 11 + i * 11, 13 + i * 3, 22, 10, i == 2 ? 0x979E9D : 0x737C85) } }
    let p = heartSocket; c.glyph(p.x, p.y, p.z, rune, glow, reach: 3) }
  private func shoulder(_ c: inout Carving, _ side: Int) { let x = side * 46, z = shoulder
    c.rock(x, -7, z - 5, 19, 20, 17, 0x5B636D)
    c.stack.box(x - 21, -24, z, 42, 34, 8, 0x989D9C, material: .stone)
    c.rock(x - 3 * side, -7, z + 9, 21, 20, 10, 0xAFAFA5, moss: 22)
    for i in -2...2 { let u = x + i * 7, y = i == -1 || i == 2 ? -26 : 10, h = 14 + abs(i * 17 + side * 4) % 23
      c.stack.box(u, y, z + 11 - h, 3, 4, h, 0x426343, material: .foliage); c.lichen(u, y + 2, z + 13 - h)
      c.flower(u, -4, z + 19 - i * i, i + 4 + side) } }
  private func arm(_ c: inout Carving, _ side: Int) { let x = side * 57, y = -side * 13 * (stride ?? 0), z = shoulder - 31
    let waving = stride == nil && wink && side == -1, hand = x + side * (waving ? 20 + wave * 7 : 3), palm = z + (waving ? 33 : -19), reach = y + (stride == nil && braced ? 26 : 17)
    c.rocks((x - 5 * side, y / 2 - 5, z + 12, 11, 12, 19, 0x707887), (x, y, z, 11, 12, 11, 0x353846))
    c.rock((x + hand) / 2, reach - 10, (palm + z) / 2, 13, 14, waving ? 21 : 15, 0x899391, moss: 9)
    c.stack.box(hand - 12, reach - 11, palm - 9, 24, 22, 20, 0x666E77, material: .stone)
    for i in -1...1 { c.stack.box(hand + 8 * i - 3, reach + 4, palm - 11, 7, 11, waving ? 35 - abs(i) * 6 : 17, 0xAAA99E, material: .stone) }
    c.rock(hand - side * 12, reach + 4, palm + 4, 6, 8, 9, 0x889099); c.glyph(hand, reach + 15, palm, rune, glow) }
  private func face(_ c: inout Carving) { let x = -8, y = chinY, z = head
    c.stack.joint(.init(x - 17, y - 33, z - 15, 34, 34, 33, 0x737984, .stone), .init(x - 14, y - 24, z - 19, 28, 27, 10, 0x9DA4A1, .stone))
    c.rock(x, y - 17, z + 16, 20, 19, 8, 0x9FA6A0, moss: 15)
    // Two plain blocks of light under one brow. Pupils and lids are noise at the size he is seen.
    c.stack.joint(.init(x - 17, y - 2, z - 6, 34, 4, 12, 0x2C303B), .init(x - 18, y - 4, z + 6, 36, 11, 6, 0xBDBBB0, .stone))
    for side in [-1, 1] { let shut = side < 0 && wink
      c.stack.box(eye(side).x - 4, y + 2, z - 4, 8, 2, shut ? 2 : awake ? 9 : 5, awake ? 0xFFB44A : 0xD9913F, material: .glass, emission: awake ? 220 : 130) }
    c.stack.joint(.init(x - 3, y + 1, z - 9, 6, 8, 17, 0xA9ADA6, .stone), .init(x - 8, y + 3, z - 14, 16, 2, 2, 0x363E4E))
    c.glyph(x, y + 1, z + 15, rune, glow) }
  private struct Carving { var stack = Voxels()
    typealias Rock = (Int, Int, Int, Int, Int, Int, UInt32)
    mutating func rocks(_ first: Rock, _ second: Rock, _ third: Rock? = nil) { func carve(_ p: Rock) { rock(p.0, p.1, p.2, p.3, p.4, p.5, p.6) }
      carve(first)
      carve(second)
      if let third { carve(third) } }
    // Skewed vertical chords. Split the exposed rim into lit and occluded facets.
    mutating func rock(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int, _ color: UInt32, moss: Int = 0, patchOffset: (Int, Int)? = nil) {
      let seed = abs(x * 53 + rx * 109 + ry * 43 + rz * 17), skew = Float(seed % 11 - 5) * 0.018, nx = min(13, 3 + rx / 2), ny = min(13, 3 + ry / 2), bloomX = seed % nx
      let (mx, my) = patchOffset ?? (seed % 7 - 3, seed % 5), centerX = x + mx, centerY = y + my
      func chord(_ origin: Int, _ radius: Int, _ i: Int, _ n: Int) -> (Int, Int, Float) { let lo = origin - radius + 2 * radius * i / n, hi = origin - radius + 2 * radius * (i + 1) / n
        return (lo, hi, Float(lo + hi - 2 * origin) / Float(2 * radius)) }
      for i in 0..<nx { let (x0, x1, u) = chord(x, rx, i, nx), w = x1 - x0, dx = (x0 + x1) / 2 - centerX
        for j in 0..<ny { let (y0, y1, sample) = chord(y, ry, j, ny), d = y1 - y0, v = sample + u * skew
          let hash = (seed + i * 137 + j * 71 + i * j * 47) % 997, rough = Float(hash % 13 - 6) * 0.006, radial = u * u + v * v - 0.48 * u * u * v * v + rough
          guard radial < 1 else { continue }
          let height = (1 - radial).squareRoot(), extent = max(1, Int((height * Float(rz)).rounded())), top = z + extent, base = max(0, z - extent), mid = radial > 0.62 && v > -0.2 ? z : base
          let facet = XYZ(u, v, max(0.08, height - 0.28 * radial)), delta = (hash % 5 - 2) * 3, tint = UInt32(Int(color) + delta * 0x010101)
          if mid > base { stack.box(x0, y0, base, w, d, mid - base, tint, material: .stone, normal: .init(u, v, -0.48), ao: 66) }
          stack.box(x0, y0, mid, w, d, top - mid, tint, material: .stone, normal: facet, ao: radial > 0.88 ? 34 : 0)
          let dy = (y0 + y1) / 2 - centerY, reach = moss + hash % 7 - 3
          if moss > 0 && dx * dx + dy * dy < reach * reach { let fringe = hash % 4 + Int(radial * 6), green: UInt32 = hash % 3 == 0 ? 0x8CA45D : hash % 3 == 1 ? 0x769451 : 0x677F48
            stack.box(x0, y0, top - fringe, w, d, fringe + 1, green, material: .foliage, normal: facet)
            if moss >= 12 && (i + bloomX) % 3 == 0 && j == ny / 2 + hash % 3 { flower(x0 + w / 2, y0 + d / 2, top + 1, hash) } else if hash % 13 == 0 { fern(x0, y0, top + 1) }
          } else if rx >= 10 && hash % 11 == 0 { let grain: UInt32 = hash % 2 == 0 ? 0x787B8C : 0xBAB7B8
            stack.box(x0, y0, top, min(2, w), 1, 1, grain, material: .stone, normal: facet) } } } }
    mutating func glyph(_ x: Int, _ y: Int, _ z: Int, _ color: UInt32, _ glow: UInt8, reach: Int = 2) { for i in -reach...reach { let d = reach - abs(i)
        stack.joint(.init(x - d - 1, y - 5, z + i * 2, d * 2 + 3, 6, 2, 0x525469, .slate), .init(x - d, y + 1, z + i * 2, 1, 1, 2, color, glow: glow))
        if d > 0 { stack.box(x + d, y + 1, z + i * 2, 1, 1, 2, color, emission: glow) } } }
    mutating func lichen(_ x: Int, _ y: Int, _ z: Int) { for (dx, dz, w, h) in [(-5, -4, 3, 2), (-3, -2, 5, 3), (0, 1, 4, 3), (3, 4, 2, 3), (-1, 5, 1, 1), (4, -1, 2, 2)] {
        stack.joint(.init(x + dx, y - 3, z + dz, w, 4, h, 0x6C8256, .foliage), .init(x + dx, y + 1, z + dz + h - 1, max(1, w - 1), 1, 1, 0x98A86B, .foliage)) } }
    mutating func flower(_ x: Int, _ y: Int, _ z: Int, _ seed: Int) { let h = 2 + seed % 4, petal: UInt32 = seed % 5 < 2 ? 0xFF91A0 : 0xFFD458, r = 1 + seed % 2
      stack.joint(.init(x, y, z, 1, 1, h, 0x587239, .foliage), .init(x - r, y, z + h, r * 2 + 1, 1, 1, petal, glow: 47))
      stack.joint(.init(x, y - 1, z + h - 1, 1, 2, 3, petal, glow: 47), .init(x, y + 1, z + h, 1, 1, 1, 0xFFF2A6, glow: 95)) }
    mutating func fern(_ x: Int, _ y: Int, _ z: Int) { for i in 0..<3 {
        stack.joint(.init(x - 2 - i, y + i, z + 2 * i, 5 - i, 2, 2, 0x598454, .foliage), .init(x - i, y + i - 1, z + 1 + 2 * i, 1, 4, 1, 0xA4BC5E, .foliage)) } }
  } }
// MARK: - Moss meadow kit
enum CityVoxelGolemMeadow {
  static let floorZ: CGFloat = -0.68, halfWidth: CGFloat = 21, halfDepth: CGFloat = 18.2
  private static func edge(_ a: CGFloat) -> CGFloat { 1 + 0.105 * sin(3 * a + 0.4) + 0.084 * cos(5 * a) + 0.035 * sin(13 * a) }
  static func point(angle: CGFloat, radius: CGFloat) -> CGPoint { let r = radius * edge(angle)
    return .init(x: cos(angle) * r * halfWidth, y: sin(angle) * r * halfDepth) }
  static func elevation(_ offset: CGPoint) -> CGFloat {
    let x = offset.x / halfWidth, y = offset.y / halfDepth, r = hypot(x, y) / edge(atan2(y, x))
    return floorZ * min(1, max(0, (1 - r) / 0.26)) }
  static func footprint(center: CGPoint) -> CGRect {
    CGRect(x: center.x - halfWidth * 1.26, y: center.y - halfDepth * 1.26, width: halfWidth * 2.52, height: halfDepth * 2.52) }
  static let stones = points([(-12, 1.8), (-7.5, 8.7), (-4.7, 9.4), (3.9, 9.2), (9.7, 6.3)])
  static let beds = points([(-13.2, -2.2), (-12.1, 3.4), (-10.4, 4.5), (-8.8, 9.5), (-6.1, 8.2), (-2.8, 10.1), (3.1, 7.3), (4.9, 9.3), (7.1, 7.4), (10.4, 4.6), (11.6, 5.4), (12.3, 1.3)])
  private static func points(_ xy: [(CGFloat, CGFloat)]) -> [CGPoint] { xy.map { CGPoint(x: $0.0 * halfWidth / 15, y: $0.1 * halfDepth / 13) } }
  private static let cuts = [[4, 14, 21, 4, 4], [10, 10, 14, 4, 14], [4, 10, 17, 10, 4], [12, 6, 12, 6, 4], [17, 10, 4, 10, 17]]
  static func runestone(_ index: Int) -> Voxels { .sculpt { s in
    let h = 6 + index % 3 * 3
    s.joint(.init(-18, -13, 0, 37, 29, h - 2, 0x565A51, .stone), .init(-16, -15, 1, 29, 30, h - 2, 0x74796D, .stone),
      .init(-15, -12, 2, 32, 26, h - 2, 0x88897B, .stone))
    for row in 0..<5 { for col in 0..<5 {
      let x = -12 + 5 * col, y = -10 + 4 * row, cut = cuts[index][row] & (1 << col) != 0
      let tone: UInt32 = cut ? 0x4F5A48 : (index + row + col).isMultiple(of: 4) ? 0x9C9B85 : 0x908F80
      s.box(x, y, cut ? h : h - 1, 5, 4, cut ? 1 : 3, tone, material: .stone) } }
    s.joint(.init(-18, -7, h - 3, 6, 11, 6, 0x5E7948, .foliage), .init(5, 9, h - 1, 12, 5, 4, 0x7E9153, .foliage))
    s.box(-15, -10, h, 7, 5, 2, 0x869962, material: .foliage) } }
  static func fern(variant: Int, stage: Int) -> Voxels { .sculpt { s in
    s.box(-6, -5, 0, 13, 11, 2, 0x526144, material: .foliage)
    for fan in -1...1 { let reach = 4 + stage, mid = 4 + stage + (fan == 0 ? 4 : 0) + variant
      for pair in 0..<reach { let x = fan * pair * 3, y = (fan == 0 ? 2 : -1) * pair + fan
        let z = 3 + pair * (fan == 0 ? 4 : 2) + min(mid, pair * 2), span = max(2, 8 - abs(pair - 2) * 2)
        let stem: UInt32 = 0x789951, blade: UInt32 = pair < 2 ? 0x477849 : stage == 2 ? 0x8CBF62 : 0x64964C
        s.box(x - 1, y - 1, z - 3, 3, 3, fan == 0 ? 7 : 5, stem, material: .foliage)
        s.box(x - span, y - 3, z, span * 2 + 1, 4, 2, blade, material: .foliage)
        s.box(x - span - 2, y - 2, z + 2, 3, 2, 2, 0x8CAF63, material: .foliage) } } } }
  static func fragment(_ variant: Int) -> Voxels { .sculpt { s in let n = variant * 2
    s.joint(.init(-10, -4, 0, 19, 9, 4, 0x5B5E50, .stone), .init(-7, -5, 2, 15 - n, 11, 5 + n, 0x7E8072, .stone),
      .init(-5, -3, 6 + n, 8 - n, 7, 3, 0x929181, .stone))
    s.joint(.init(-8, 2, 4, 9, 5, 3, 0x708A55, .foliage),
      .init(9, -7, 0, 5, 4, 3, 0x787566, .stone)) } } }
// MARK: - Aerial landmarks
enum CityVoxelAerial {
  static let scale = Scale.balloonScale, ufoScale = Scale.saucerScale, beamRadius: CGFloat = 1.6, ufoRadius = 108, ufoKeel = -80, ufoCrown = 86, ufoBeaconZ = 9, balloonBurnerZ = 35
  private static let balloonMouthZ = 54, cyan: UInt32 = 0x58E8F2, amber: UInt32 = 0xFFA94C, beaconPulses: [UInt8] = [255, 211, 155, 105, 140, 193]
  static let ufoSockets = (0..<16).map { index in let heading = Double(index) * .pi / 8
    return SIMD2(Int((103 * cos(heading)).rounded()), Int((103 * sin(heading)).rounded())) }
  static func world(_ texels: Int) -> CGFloat { Scale.world(texels) * scale }
  static func ufoWorld(_ texels: Int) -> CGFloat { Scale.world(texels) * ufoScale }
  private static let hullModel = ActorModel(sculptHull(), scale: ufoScale), canopyModel = ActorModel(sculptCanopy(), scale: ufoScale), balloonModels = ActorModel.Library(capacity: 4)
  static func ufoBox(_ event: CityWorldDirector.UFOEvent) -> CityWorldBox { let center = CGPoint(x: event.x, y: event.y)
    return hullModel.worldBox(at: center, z: event.altitude).union(canopyModel.worldBox(at: center, z: event.altitude)) }
  static func ufoProjectedBounds(_ event: CityWorldDirector.UFOEvent) -> CGRect { IsoProjection.bounds(hullModel.silhouette.union(canopyModel.silhouette), at: event.projectedCenter) }
  static func balloonBox(x: CGFloat, y: CGFloat, altitude: CGFloat, frame: Int) -> CityWorldBox { balloonModel(frame).worldBox(at: CGPoint(x: x, y: y), z: altitude) }
  private static func balloonModel(_ frame: Int) -> ActorModel { balloonModels.model("\(frame)") { .init(sculptBalloon(frame: frame), scale: scale) } }
  private static func frame(_ beat: Double, _ still: Bool, hz: Double, count: Int) -> Int { still ? 0 : Int(Motion.cycle(beat * hz, period: Double(count))) }
  static func ufoFrame(at beat: Double, reduceMotion: Bool) -> Int { frame(beat, reduceMotion, hz: 6, count: beaconPulses.count) }
  static func beaconPulse(_ index: Int, frame: Int) -> UInt8 { beaconPulses[(index + frame) % beaconPulses.count] }
  static func beaconColor(_ index: Int) -> UInt32 { index % 2 == 0 ? cyan : amber }
  static func ufoBeaconLight(for event: CityWorldDirector.UFOEvent, frame: Int) -> CityPixelLight {
    let density = Float(Scale.groundTexelsPerWorldUnit), pulse = Float(beaconPulse(0, frame: frame)) / 255
    return .init(position: SIMD3(Float(event.x), Float(event.y), Float(event.altitude)) * density, color: beaconColor(frame), radius: 23 * density, intensity: 1.12 + 0.46 * pulse) }
  static func ufoHull() -> Voxels { hullModel.stack }
  static func ufoCanopy() -> Voxels { canopyModel.stack }
  static func balloon(frame: Int) -> Voxels { balloonModel(frame).stack }
  private static let hullBands: [(Int, Int, Int, UInt32, UInt32, UInt8)] = [(23, ufoKeel, 5, 0x54BDD6, 0x78D7EA, 217), (29, ufoKeel + 5, 9, 0x283145, 0x344054, 0), (46, 29, 6, 0x466778, 0x55778B, 0)]
  private static func sculptHull() -> Voxels { .sculpt(.init(baseZ: ufoKeel - 2)) { s in disc(ufoRadius, 4) { x, y, px, py, radiusSquared in
      let curve = (1 - radiusSquared).squareRoot(), top = 2 + Int((31 * (1 - radiusSquared)).rounded()), underside = -2 - Int((66 * curve).rounded()), brush: UInt32 = y % 12 == 0 ? 0xAEC2CF : 0xA3B7C6
      s.box(x, y, 0, 4, 4, top, brush, material: .metal, normal: .init(px * 0.57, py * 0.57, 1))
      let intake = (0.82...0.91).contains(radiusSquared), belly: UInt32 = intake ? 0x57CCDF : radiusSquared > 0.76 ? 0x434E65 : 0x38455C
      s.box(x, y, underside, 4, 4, -underside, belly, material: .metal, emission: intake ? 168 : 0, normal: .init(px * 0.61, py * 0.61, -curve)) }
    for (r, z, h, base, brush, glow) in Self.hullBands { metalRing(&s, r, z, h, base, brush, emission: glow) }
    s.stamp(cockpit) } }
  private static let cockpit: VoxelKit = [.init(8, 10, 35, 20, 4, 9, 0x344958, .metal),
    .init(9, 11, 44, 15, 2, 2, 0x94E5D9, .glass, glow: 155), .init(-17, -9, 35, 10, 9, 7, 0x405663), .init(-17, -9, 42, 10, 3, 10, 0x4B7578), .init(1, -9, 35, 10, 9, 7, 0x405663), .init(1, -9, 42, 10, 3, 10, 0x4B7578)]
  static func ufoBeacons(frame: Int) -> Voxels { .sculpt { s in for (i, socket) in ufoSockets.enumerated() {
      s.joint(.init(socket.x - 4, socket.y - 4, 2, 8, 8, 5, 0x344158, .metal), .init(socket.x - 3, socket.y - 3, 5, 6, 6, 4, beaconColor(i), .glass, glow: beaconPulse(i, frame: frame))) } } }
  private static func sculptCanopy() -> Voxels { .sculpt { s in let sole = 35
    disc(43, 3) { x, y, px, py, radiusSquared in let curve = (1 - radiusSquared).squareRoot(), top = 3 + Int((Float(ufoCrown - sole - 3) * curve).rounded()), highlight = px < -0.32 && py > 0.06 && py < 0.24
      let glass: UInt32 = highlight ? 0xBDF4F4 : px + py > 0.38 ? 0x3FB3CA : 0x73DCE5
      s.box(x, y, sole, 3, 3, top, glass, material: .glass, emission: highlight ? 231 : 174, normal: .init(px * 1.14, py * 1.14, curve)) } } }
  private static func disc(_ radius: Int, _ pitch: Int, _ visit: (Int, Int, Float, Float, Float) -> Void) { for y in pitches(-radius, radius, pitch) { let py = (Float(y) + Float(pitch) * 0.5) / Float(radius)
      for x in pitches(-radius, radius, pitch) { let px = (Float(x) + Float(pitch) * 0.5) / Float(radius), squared = px * px + py * py
        if squared <= 1 { visit(x, y, px, py, squared) } } } }
  static func balloonFrame(at beat: Double, burner: Double, reduceMotion: Bool) -> Int { (burner > 0.3 ? 2 : 0) + frame(beat, reduceMotion, hz: 7, count: 2) }
  private static func sculptBalloon(frame: Int) -> Voxels { .sculpt { s in
    let profile = [(balloonMouthZ, 13), (66, 25), (84, 39), (110, 53), (138, 61), (162, 63), (181, 60), (197, 54), (213, 43), (225, 29), (232, 15), (234, 4)]
    for index in 1..<profile.count { let (base, lowRadius) = profile[index - 1], (top, highRadius) = profile[index], slope = Float(lowRadius - highRadius) / Float(top - base)
      for z in pitches(base, top, 4) { let height = min(4, top - z), radius = lowRadius - Int((Float(z - base) * slope).rounded())
        facetRing(&s, radius, z, height, slope) } }
    metalRing(&s, 13, balloonMouthZ - 3, 3, 0x674554, 0x805550)
    Voxels.corners(x: (-1, 1), y: (-1, 1)) { y, x in for (radius, z, height, rope) in Self.basketRopes { s.box(x * radius - 2, y * radius - 2, z, 4, 4, height, rope) } }
    s.joint(.init(-11, -2, balloonBurnerZ - 5, 22, 4, 3, 0x555569, .metal), .init(-5, -5, balloonBurnerZ - 4, 10, 10, 4, 0x945148, .metal))
    let flicker = frame & 1, burst = frame >= 2
    s.joint(.init(-4, -4, balloonBurnerZ, 8, 8, 4 + flicker, 0xF39B47, glow: 205), .init(-2 + flicker, -2, balloonBurnerZ + 3, 4, 4, burst ? 13 : 3, 0xFFE19C, glow: 255))
    s.box(-14, -14, 0, 28, 28, 4, 0x735039, material: .wood)
    for z in pitches(4, 16, 3) { let offset = (z / 3 & 1) * 4
      basketRail(&s, z, 3, offset == 0 ? 0xA76D42 : 0xB88150)
      for i in stride(from: -12 + offset, through: 10, by: 8) { for side in [-14, 12] { s.joint(.init(i, side, z, 3, 2, 2, 0xD7A66C, .wood), .init(side, i, z, 2, 3, 2, 0xD7A66C, .wood)) } } }
    basketRail(&s, 16, 3, 0xD0A06D) } }
  private static let basketRopes: [(Int, Int, Int, UInt32)] = [(12, 15, 15, 0x54413F), (11, 30, 12, 0x74584A), (10, 42, 12, 0xA18765)]
  private static func basketRail(_ s: inout Voxels, _ z: Int, _ h: Int, _ color: UInt32) { for side in [-14, 12] { s.joint(.init(-14, side, z, 28, 2, h, color, .wood), .init(side, -12, z, 2, 24, h, color, .wood)) } }
  private static func metalRing(_ s: inout Voxels, _ radius: Int, _ z: Int, _ height: Int, _ base: UInt32, _ brush: UInt32, emission: UInt8 = 0) {
    Voxels.bevelRows(radius, cut: (radius * 3 + 1) / 2, step: 4) { y, depth, x, _ in
      s.box(-x, y, z, 2 * x, depth, height, (y + radius).isMultiple(of: 12) ? brush : base, material: .metal, emission: emission) } }
  private static let gores: [(Float, Float, UInt32)] = [(0.924, 0.383, 0xE36A54), (0.383, 0.924, 0xF0BB54), (-0.383, 0.924, 0x499A9A), (-0.924, 0.383, 0xF1C567),
    (-0.924, -0.383, 0xDE6960), (-0.383, -0.924, 0xF0BD5F), (0.383, -0.924, 0x6B85AA), (0.924, -0.383, 0xEBA35B)]
  private static func facetRing(_ s: inout Voxels, _ radius: Int, _ z: Int, _ height: Int, _ slope: Float) {
    Voxels.bevelRows(radius, cut: (radius * 3 + 1) / 2, step: 3) { y, depth, edge, _ in let diagonal = min(edge, abs(y + depth / 2))
      var x = -edge
      for i in 0..<4 { let (u, v, color) = gores[y < 0 ? 4 + i : 3 - i], width = i == 0 || i == 3 ? edge - diagonal : diagonal
        s.box(x, y, z, width, depth, height, color, normal: .init(u, v, slope))
        x += width } } } }
// MARK: - Eldritch visitors
enum CityVoxelEldritch {
  static let cthulhuScale = Scale.abyssScale, rimTentacleScale = Scale.tentacleScale
  // The planted hook bottoms out at local Z=20 on all three variants.
  // The body rises independently from ten submerged texels at the waterline.
  static let abyssBaseZ = -20 * Scale.pitch(rimTentacleScale)
  static let cthulhuBaseZ = -10 * Scale.pitch(cthulhuScale)
  static let cthulhuAngle = 15, rimTentacleAngle = 12, rimTentacleLanes: [CGFloat] = [-16, -10, -4, 3, 9, 16]
  static func rimTentacleRoot(on edge: CGPoint, lane: CGFloat) -> CGPoint { .init(x: edge.x + lane, y: edge.y + 18 * Scale.pitch(rimTentacleScale)) }
  private static func rimWave(_ beat: Int) -> Float { [0, 1, 0, -1][beat & 3] }
  private static func gripJoint(_ variant: Float, _ wave: Float) -> XYZ { .init(46 + variant * 4, 10 * (variant - 1) + wave * 3, 23) }
  static func rimTentacleGrip(at root: CGPoint, variant: Int, beat: Int) -> CGPoint {
    ActorModel.socket(gripJoint(Float(variant), rimWave(beat)), yaw: rimTentacleAngle, at: .init(x: root.x, y: root.y, z: 0), scale: rimTentacleScale).cityFoot }
  private static let inlandYaw: Float = -.pi * 3 / 8
  private static let sea: UInt32 = 0x3C7561, teal: UInt32 = 0x28544F, high: UInt32 = 0x74A791, ridge: UInt32 = 0x112F2D
  fileprivate static let deep: UInt32 = 0x173E3D, jade: UInt32 = 0x79A994, sucker: UInt32 = 0xBFD9AF, seafoam: UInt32 = 0xB6F8DE, tipGlow: UInt32 = 0x7FE8C4, pupil: UInt32 = 0x183A32
  private static let skinGlow: UInt8 = 27, waterlineRadius = 17
  static var cthulhuHeight: CGFloat { cthulhuModel(2).worldBox(at: .zero).maxZ }
  static func cthulhuKey(_ beat: Int, stirring: Bool) -> String { "fantasy.cthulhu.\(stirring ? "stirring" : "body").\(beat & (stirring ? 1 : 3))" }
  static func cthulhuTentacleKey(variant: Int, beat: Int) -> String { "fantasy.cthulhu.tentacle.\(variant).\(beat & 3)" }
  private static func breath(_ beat: Int) -> Int { [0, 1, 2, 1][beat & 3] }
  private static let library = ActorModel.Library(capacity: 48)
  static func cthulhuModel(_ beat: Int, stirring: Bool = false) -> ActorModel {
    library.posed(cthulhuKey(beat, stirring: stirring), angle: cthulhuAngle, scale: cthulhuScale) {
      stirring ? cthulhuStirring(beat: beat) : sculptCthulhu(beat: beat) } }
  static func riverTendril(variant: Int, beat: Int) -> Voxels {
    let wave = rimWave(beat), side: Float = variant == 1 ? -1 : 1
    return EldritchSculpt.build { s in
      s.curl(from: .zero, length: 34 + Float(variant * 6), lean: -0.28 + wave * 0.12,
             curl: 2.05 + 0.26 * Float(variant) + 0.22 * wave, yaw: side > 0 ? -0.55 : 2.15,
             sway: wave * 3, root: 5.8, tip: 1.05, glowTip: true, jadeFrom: 0.28, tint: 1) } }
  static func rimTentacleModel(variant: Int, beat: Int) -> ActorModel {
    library.posed(cthulhuTentacleKey(variant: variant, beat: beat), angle: rimTentacleAngle, scale: rimTentacleScale) { rimTentacle(variant: variant, beat: beat) } }
  private static func lobe(_ s: inout EldritchSculpt, _ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int, _ step: Int, _ gx: Int = 0, _ gz: Int = 0, low: Bool = false) {
    s.oval(x, y, z, rx, ry, rz, step: step, material: .slate, glow: skinGlow) { _, v, w, x, z in hide(x + gx, z + gz, v, w, low: low) } }
  private static let flanks = [(-4, 12, 24, 11, 7, 11, 2, 2, 0, false), (3, 12, 13, 8, 6, 12, 3, -3, 0, true), (7, 6, 17, 8, 6, 9, 2, 0, 2, false)]
  private static func sculptCthulhu(beat: Int) -> Voxels { EldritchSculpt.build { s in
    let h = breath(beat)
    for side in [-1, 1] { s.batWing(side: side, flex: h) }
    lobe(&s, -4, 0, 4, 13, waterlineRadius, 23, 3, low: true)
    lobe(&s, -4, 0, 29, 11, 11, 13, 3)
    for side in [-1, 1] { let y = 12 * side
      for (x, lane, z, rx, ry, rz, step, dx, dz, low) in flanks { lobe(&s, x, lane * side, z, rx, ry, rz, step, dx * side, dz * side, low: low) }
      s.scutes(center: .init(-4, y, 24), radii: .init(11, 7, 11), ink: sea, edge: high)
      s.scutes(center: .init(7, y / 2, 17), radii: .init(8, 6, 9), ink: teal, edge: sea) }
    s.oval(-5, 0, 54 + h, 17, 15, 19, material: .slate, glow: skinGlow) { _, v, w, x, z in mantle(x, z, v + 0.16 * abs(w)) }
    for lane in -2...2 { let outer = abs(lane)
      for z in stride(from: 51 + outer, through: 70 - outer * 3, by: 2) {
        let v = Float(z - 54) / 19, y = Float(lane) * (5.3 - 1.7 * max(0, v)), w = y / 15, u = max(0, 1 - v * v - w * w).squareRoot(), x = Int((-5 + 17 * u).rounded()), normal = SIMD3(u, w, v)
        s.stack.facets((x - 2, Int(y.rounded()) - 1, z + h, 4, 3, 2, .init(outer == 0 ? sea : high, .slate, skinGlow), normal), (x + 1, Int(y.rounded()) - 1, z + h, 1, 1, 2, .init(sea, .slate, skinGlow), normal)) } }
    lobe(&s, 4, 0, 39 + h, 11, 13, 12, 2)
    for side in [-1, 1] { for (j, length) in [Float(25), 29, 24].enumerated() { let y = Float(5 + 3 * j) * Float(side)
      s.curl(from: SIMD3(Float(9 - j), y, Float(39 + h - j)), length: length + (side > 0 ? 20 : 0), lean: 1.72, curl: -2.22,
           yaw: inlandYaw + Float(side) * (0.22 + 0.11 * Float(j)), sway: rimWave(beat + j + (side > 0 ? 1 : 0)) * 1.8, root: 3.8 - Float(j) * 0.4, tip: 0.95, glowTip: false, jadeFrom: 0.55, tint: 1) } }
    let beard: [(y: Float, length: Float, yaw: Float)] = [(-10.5, 25, -0.62), (-7.3, 30, -0.43), (-3.9, 34, -0.24), (0, 35, 0.04), (3.6, 39, 0.28), (7, 44, 0.44), (10.4, 47, 0.62)]
    for (i, strand) in beard.enumerated() { let f = rimWave(beat + i)
      s.curl(from: SIMD3(14.5 - abs(strand.y) * 0.29, strand.y, 36.5 + Float(h)), length: strand.length, lean: 1.67, curl: -2.08 - Float(i % 3) * 0.12 + f * 0.11,
           yaw: inlandYaw + strand.yaw, sway: f * 1.8, root: 3.1, tip: 0.85, glowTip: false, jadeFrom: 0.26, tint: i & 1) }
    s.stack.facets((14, -2, 45 + h, 3, 4, 5, .init(sea, .slate, skinGlow), .init(1, 0, 0.4)), (15, -1, 47 + h, 2, 2, 4, .init(high, .slate, skinGlow), .init(0.8, 0, 0.6)))
    s.stack.box(14, -3, 40 + h, 3, 6, 2, ridge, material: .slate)
    s.eyes([(16, 4, 47, 5, 3), (14, 8, 53, 4, 3), (13, 11, 43, 4, 3)], lift: h) } }
  struct RimSegment { let point, inner: XYZ, progress: Float, index, variant: Int
    fileprivate func sculpt(into s: inout EldritchSculpt) {
      s.segment(point, 6.4 - 5.3 * progress, inner, progress, index: index, glowTip: true, jadeFrom: 0.22, tint: variant & 1) }
    func worldBox(at root: CGPoint) -> CityWorldBox {
      EldritchSculpt.build(sculpt(into:)).worldBox(at: root, z: CityVoxelEldritch.abyssBaseZ,
        angle: CityVoxelEldritch.rimTentacleAngle, scale: CityVoxelEldritch.rimTentacleScale) } }
  // Local +X is inland. Crest the cliff before extending; the next bend plants against the grass.
  static func forEachRimSegment(variant: Int, beat: Int, _ visit: (RimSegment) -> Void) {
    let v = Float(variant), wave = rimWave(beat), lateral = 5 * (v - 1)
    let joints: [XYZ] = [.init(-2, 0, 1), .init(5, lateral * 0.2, 13), .init(12, lateral * 0.42, 33 + v),
      .init(21, lateral * 0.72, 41 + v * 2), .init(33 + v, lateral * 1.3 + wave, 37 + v),
      .init(39 + v * 3, lateral * 1.7 + wave * 2, 28), gripJoint(v, wave),
      .init(52 + v * 4, lateral * 2.6 + wave * 4, 28), .init(49 + v * 4, lateral * 3 + wave * 5, 36 + wave * 2)]
    let last = joints.count - 1
    var index = 0
    for i in 0..<last { let a = joints[max(0, i - 1)], b = joints[i], c = joints[i + 1], d = joints[min(last, i + 2)]
      let steps = max(1, Int(simd_length(c - b) / 1.6)), pull = (c - a) / 2, drag = (d - b) / 2
      for step in 0..<(steps + (i == last - 1 ? 1 : 0)) { let u = Float(step) / Float(steps), t = (Float(i) + u) / Float(last), u2 = u * u, u3 = u2 * u
        let p = b * (2 * u3 - 3 * u2 + 1) + pull * (u3 - 2 * u2 + u) + c * (3 * u2 - 2 * u3) + drag * (u3 - u2)
        let inner = simd_normalize(XYZ(0, 0.78, t < 0.54 ? 0.62 : -0.62))
        visit(.init(point: p, inner: inner, progress: t, index: index, variant: variant))
        index += 1 } } }
  private static func rimTentacle(variant: Int, beat: Int) -> Voxels { EldritchSculpt.build { s in
    forEachRimSegment(variant: variant, beat: beat) { $0.sculpt(into: &s) } } }
  private static func cthulhuStirring(beat: Int) -> Voxels { EldritchSculpt.build { s in
    let blink = beat & 1 == 1
    s.oval(-7, 0, -2, 10, 10, 11, glow: skinGlow) { _, v, _, x, z in mantle(x, z, v) }
    s.oval(0, 0, -3, 16, 13, 13, glow: skinGlow) { _, v, _, x, z in mantle(x, z, v) }
    for side in [-1, 1] { for j in 0..<4 { let y = side > 0 ? 1 + j * 2 : -3 - j * 2
      s.stack.box(10 - j / 2, y, 8 - (j == 3 ? 1 : 0), 4, 2, 2, j % 2 == 0 ? high : sea, material: .slate, emission: skinGlow, normal: .init(0.4, Float(side) * 0.2, 1))
      s.stack.box(11 - j / 2, y, 7 - (j == 3 ? 1 : 0), 3, 2, 1, ridge, material: .slate) } }
    s.eyes([(14, 4, 4, 4, 3), (11, 8, 6, 3, 2), (10, 11, 2, 3, 2)], blink: blink)
    let tips: [(x: Float, y: Float, length: Float, fan: Float)] = [(9, -5, 25, 0.5), (-4, -18, 15, -0.65), (15, -12, 12, 0.17)]
    for (i, tip) in tips.enumerated() { let twitch: Float = blink ? (i == 1 ? -0.25 : 0.25) : 0
      s.curl(from: SIMD3(tip.x, tip.y, 0), length: tip.length, lean: 1.18, curl: -1.5 + twitch, yaw: inlandYaw + tip.fan, sway: 0, root: 2.4, tip: 0.8, glowTip: true, jadeFrom: 0.1, tint: 0) } } }
  private static func hide(_ x: Int, _ z: Int, _ v: Float, _ w: Float, low: Bool) -> UInt32 { let row = z / 3, tile = (x + 120 + (row & 1) * 2 + Int(w * 3)) / 4, mark = (tile * 37 + row * 71 + tile * row) & 31
    if low && z < 5 { return mark < 10 ? ridge : deep }
    if mark < 4 || v < -0.75 { return deep }
    return mark < 9 ? teal : mark >= 28 || (v > 0.5 && mark > 18) ? high : sea }
  private static func mantle(_ x: Int, _ z: Int, _ v: Float) -> UInt32 { let cell = (x + 64) / 2 * 29 + z / 2 * 53, blot = (cell ^ (cell >> 3)) & 31
    if v > 0.9 { return high }
    if blot < 3 { return teal }
    if blot == 31 && v < 0.4 { return ridge }
    return v > 0.5 && blot > 26 ? high : sea }
  static let yellowKingScale = Scale.kingScale, theaterScale = Scale.theaterScale
  static let theaterAngle = 1, kingOffset = -9, brazierX = 21, brazierY = 25
  static let yellowKingHeight = yellowKingModel(0).worldBox(at: .zero).maxZ, theaterDeckHeight = theaterRise(at: 27)
  static func theaterRise(at x: Int) -> CGFloat { Scale.world(x < 29 ? 3 : x < 32 ? 2 : x < 34 ? 1 : 0) * theaterScale }
  static let theaterFootprint = Voxels.sculpt(.init(), theaterStonework).worldBox(at: .zero, angle: theaterAngle, scale: theaterScale).footprint
  static func theaterPoint(_ center: CGPoint, _ x: Int, _ y: Int) -> CGPoint {
    ActorModel.socket(.init(Float(x), Float(y), 0), yaw: theaterAngle, at: .init(x: center.x, y: center.y, z: 0), scale: theaterScale).cityFoot }
  private static let saffron: UInt32 = 0xFBB82B, shade: UInt32 = 0x67301C, ochre: UInt32 = 0xBE6B17
  private static let umber: UInt32 = 0x3B2220, void: UInt32 = 0x100C15, paleGold: UInt32 = 0xFFE5A1, ribbonGold: UInt32 = 0xFFE47A, robeGlow: UInt8 = 39
  static func yellowKingKey(beat: Int) -> String { "fantasy.yellowking.\(beat & 3)" }
  static func theaterKey(_ beat: Int) -> String { "fantasy.carcosa.theater.\(beat & 3)" }
  static func theaterModel(_ beat: Int) -> ActorModel { library.posed(theaterKey(beat), angle: theaterAngle, scale: theaterScale) { theater(beat & 3) } }
  static func yellowKingModel(_ beat: Int) -> ActorModel {
    library.posed(yellowKingKey(beat: beat), angle: theaterAngle, scale: yellowKingScale) { sculptKing(beat: beat & 3) } }
  private static func sculptKing(beat: Int) -> Voxels { .sculpt { s in
    let phase = Float(beat) * .pi / 2, tears = [4, 0, 8, 3, 6, 1, 5, 2]
    for z in 0...46 { let t = Float(46 - z) / 46, tail = sin(phase + Float(z) * 0.37) * t * t
      clothRow(&s, z: z, rx: 3 + 2.6 * t * t, ry: 3.6 + 4 * t * t + 2 * max(0, 1 - Float(46 - z) / 10),
        shift: -Int((2.5 * t + 1.5 * tail).rounded())) { lane, front in
        guard z >= tears[(lane + 16) & 7] + (z < 8 ? (beat + lane) & 1 : 0) else { return nil }
        let fold = (lane + 16) & 3, slit = abs(lane * 2 + 1)
        if !front { return fold == 0 ? ochre : shade }
        if slit == 1 { return umber }
        return fold == 2 ? saffron : fold == 1 ? ochre : shade } }
    // Two shoulder capes hang at different lengths, with torn cords behind the silhouette.
    for side in [-1, 1] { for i in 0..<7 {
      let y = side > 0 ? i : -i - 1, tip = 22 + (i * 7 + side * 3 + 10) % 22, top = 49 - max(0, i - 3)
      for z in tip...top {
        let t = Float(top - z) / Float(top - tip + 1), wave = sin(phase + t * 7 + Float(i) * 0.8) * t
        let x = 4 - i / 2 - Int(t * 4 - wave), lane = y + side * Int(t * 2 + wave * 1.3)
        let pigment = i == 2 || z == tip ? ribbonGold : i & 1 == 0 ? saffron : ochre
        s.box(x, lane, z, 2, 1, 1, pigment, emission: robeGlow, normal: .init(0.76, Float(side) * 0.44, 0.42))
        if i == 6 && z > tip + 3 { s.box(x - 4, lane, z, 5, 1, 1, shade, emission: robeGlow) } } }
      for i in 0..<32 { let t = Float(i) / 31, sweep = sin(8 * t - phase + Float(side)) * t
        let x = -3 - Int(9 * t + sweep * 3), y = side * Int(4 + 9 * t + 3 * sweep)
        s.box(x, y, 45 - i + Int(4 * sweep), 2, i > 25 ? 1 : 2, 3, i % 8 == 0 ? ribbonGold : saffron, emission: 62) }
      let y = side * 5
      s.box(2, y - 1, 34, 3, 2, 10, shade, emission: robeGlow)
      s.box(4, y - 1, 30 + side, 2, 2, 5, void, emission: 20)
      s.box(6, y - 1, 30 + side, 1, 2, 3, 0xACA398, emission: 54) }
    s.box(7, -1, 45, 1, 2, 3, paleGold, material: .metal, emission: 100, normal: .init(1, 0, 0.4))
    for z in 48...64 { let t = Float(max(0, z - 57)) / 8, shift = Int((3 * t).rounded())
      ellipseChords(rx: 5.4 - 3.5 * t, ry: 5.3 - 3.1 * t) { y, extent, u, v in
        let aperture = (50...58).contains(z) && abs(y * 2 + 1) < (z == 50 || z == 58 ? 6 : 9)
        s.box(-shift - extent, y, z, aperture ? extent : extent * 2 - 1, 1, 1, abs(u) > 0.55 ? shade : void, normal: .init(-v, u, t))
        let edge = (49...59).contains(z) && (abs(u) > 0.65 || z >= 58)
        s.box(aperture ? 0 : -shift + extent - 1, y, z, 1, 1, 1, aperture ? void : edge ? saffron : ochre,
          emission: aperture ? 0 : robeGlow, normal: .init(v, u, t)) } }
    // Tapered porcelain cheeks, hollow sockets, a long chiseled nose and split mouth.
    for z in 50...58 { let width = [2, 4, 6, 6, 8, 8, 8, 6, 4][z - 50]
      for y in -width / 2..<width / 2 {
        let edge = y == -width / 2 || y == width / 2 - 1, eye = (55...56).contains(z) && (y == -3 || y == -2 || y == 1 || y == 2)
        let cut = (z == 51 && y == 0) || (z == 52 && (-2...1).contains(y))
        let nose = (53...55).contains(z) && (-1...0).contains(y), ink: UInt32 = eye || cut ? void : edge ? 0x9C8F86 : 0xF1E7D9
        s.box(edge ? 3 : 4, y, z, nose ? 4 : 2, 1, 1, ink, emission: eye || cut ? 0 : 131, normal: .init(0.93, Float(y) * 0.12, 0.11)) } }
    for y in -5...4 { let x = 4 - abs(y + 1) / 2
      s.box(x - 2, y, 59, 3, 1, 2, y & 1 == 0 ? ribbonGold : shade, material: .metal, emission: 45) }
    for (x, y, tip) in [(3, -5, 71), (4, -2, 65), (4, 0, 74), (3, 3, 69), (0, 4, 66), (-2, -3, 68)] {
      for z in 60...tip {
        s.box(x - (z - 60) / 3, y + (y < 0 ? -1 : 1) * ((z - 60) / 4), z, 2, z < 63 ? 2 : 1, 1,
          z >= tip - 1 ? ribbonGold : shade, material: .metal, emission: z == tip ? 91 : 38, normal: .init(0.81, 0.17, 0.45)) } }
  } }
  private static let theaterStone: [UInt32] = [0x332B32, 0x483C43, 0x40363D, 0x302933, 0x504345], obsidian: UInt32 = 0x221F27
  private static func theaterStonework(_ s: inout Voxels) {
    s.box(-32, -35, 0, 61, 70, 2, obsidian, material: .slate)
    s.box(29, -23, 0, 3, 46, 2, theaterStone[0], material: .stone)
    s.box(32, -22, 0, 2, 44, 1, theaterStone[3], material: .stone) }
  private static func theater(_ beat: Int) -> Voxels { EldritchSculpt.build { s in
    let mortar: UInt32 = 0x181721, fracture: UInt32 = 0x625257, slate = theaterStone
    theaterStonework(&s.stack)
    for row in 0..<8 { let x = -32 + row * 8, w = min(29 - x, 8)
      MasonryGrammar.bond(0, 70, 8, phase: (row & 1) * 4) { u, d, lane in let mark = (row * 11 + lane * 3 + row * lane) % 5
        s.stack.box(x, u - 35, 2, w - 1, d - 1, 1, slate[mark], material: .stone)
        if mark == 1 { s.stack.box(x + 1, u - 34, 2, min(4, w - 2), 1, 1, fracture, material: .slate) } } }
    MasonryGrammar(stone: slate[0], cap: fracture).arch(&s.stack, VoxelSpan(false, -30, -31), 0, 37, 60, 13, 7, 9, broken: true)
    for side in [-1, 1] { let pillar = side * 28, limit = side < 0 ? 44 : 39
      s.stack.box(-32, pillar - 6, 3, 12, 12, 5, slate[1], material: .slate)
      for z in stride(from: 8, to: limit, by: 5) { let chip = (z * side + 48) % 4, x = -31 + chip / 2
        s.stack.box(x, pillar - 4, z, 9 - chip / 2, 8, 5, slate[(z + 7) % 5], material: .slate)
        s.stack.box(-22, pillar - 3 + chip, z + 1, 1, 2, 3, chip == 0 ? fracture : mortar, material: .slate) }
      for lane in 0..<(side < 0 ? 11 : 9) {
        let y = side * (29 - lane * 2), top = limit + min(9, lane * 2), tail = 10 + (lane * 13 + side * 3 + 4) % 19
        for z in stride(from: top - 2, through: tail, by: -2) {
          let flow = Float(top - z) / 41, wave = sin(Float(z) * 0.17 + Float(beat) * .pi / 2 + Float(side) * 0.9) * flow
          let x = -20 + (lane & 3) + Int((3.1 * wave).rounded()), drift = Int((1.8 * wave).rounded())
          let dye = [shade, ochre, saffron, ribbonGold][lane & 3]
          s.stack.box(x, y + drift, z, 2, 2, 2, z < tail + 3 && lane & 1 == 0 ? umber : dye, emission: 32,
            normal: .init(0.84, lane & 1 == 0 ? -0.5 : 0.5, 0.12)) } }
      for i in 0..<5 { let x = -20 + i * 3, y = side * (30 + (i & 1)) - 2
        s.stack.box(x, y, 3, 3 + i % 3, 4, 2 + (i * 3) % 5, slate[i], material: .slate) }
      let y = side * brazierY
      s.stack.box(brazierX - 4, y - 4, 3, 8, 8, 2, obsidian, material: .stone)
      s.stack.box(brazierX - 2, y - 2, 5, 4, 4, 4, slate[2], material: .stone)
      s.stack.box(brazierX - 4, y - 4, 9, 8, 8, 2, fracture, material: .slate)
      s.stack.box(brazierX - 3, y - 3, 11, 6, 6, 1, mortar, material: .slate)
      for j in -1...1 { let h = 4 + (beat + side * j + 4) % 4
        s.stack.box(brazierX + 2 * j - 1, y - 2, 11, 2, 4, h, j == 0 ? paleGold : 0xFC6B20, emission: 235) }
      s.stack.box(-22, pillar - 4, 36, 2, 8, 2, ochre, material: .metal); s.stack.box(-22, pillar - 1, 29, 2, 2, 6, ribbonGold, emission: 120) }
    let strokes: [[XYZ]] = [[.init(21, -13, 3), .init(21, -8, 3), .init(15, 0, 3), .init(7, 4, 3), .init(2, -2, 3), .init(4, -11, 3), .init(9, -11, 3), .init(10, -6, 3)],
      [.init(15, 0, 3), .init(20, 7, 3), .init(18, 13, 3), .init(10, 15, 3), .init(8, 9, 3)], [.init(15, 0, 3), .init(7, 1, 3), .init(1, 10, 3)]]
    for stroke in strokes { for i in 1..<stroke.count {
      s.raisedLine(stroke[i - 1], stroke[i], size: 2, depth: 2, color: i % 3 == 0 ? saffron : paleGold, material: .metal, emission: 186, normal: .init(0, 0, 1))
    } } } }
  private static func ellipseChords(rx: Float, ry: Float, _ visit: (Int, Int, Float, Float) -> Void) { let half = Int(ry.rounded(.up))
    for y in -half..<half { let u = (Float(y) + 0.5) / ry
      guard abs(u) < 1 else { continue }
      let v = (1 - u * u).squareRoot()
      visit(y, max(1, Int((rx * v).rounded())), u, v) } }
  private static func clothRow(_ s: inout Voxels, z: Int, rx: Float, ry: Float, shift: Int, tone: (_ lane: Int, _ front: Bool) -> UInt32?) { ellipseChords(rx: rx, ry: ry) { y, extent, u, v in
      if let back = tone(y, false) { s.box(shift - extent, y, z, extent, 1, 1, back, emission: robeGlow, normal: .init(-v, u, 0.05)) }
      if let front = tone(y, true) { let fold = (y + 20) % 4 == 2 ? 1 : 0
        s.box(shift, y, z, extent + fold, 1, 1, front, emission: robeGlow, normal: .init(v, u, 0.12)) } } } }
private struct EldritchSculpt { var stack = Voxels()
  static func build(_ detail: (inout Self) -> Void) -> Voxels { var s = Self(); detail(&s); return s.stack }
  mutating func oval(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int, step: Int = 2, material: CityVoxelMaterial = .matte, glow: UInt8 = 0, tone: (Float, Float, Float, Int, Int) -> UInt32) {
    stack.sculptOval(x, y, z, rx, ry, rz, step: step, material: material, glow: glow, clipAtWaterline: true, tone: tone) }
  mutating func curl(from start: XYZ, length: Float, lean: Float, curl: Float, yaw: Float, sway: Float, root: Float, tip: Float, glowTip: Bool, jadeFrom: Float, tint: Int) { var p = start, s: Float = 0, index = 0
    let plane = SIMD2(cos(yaw), sin(yaw)), side = SIMD3(-plane.y, plane.x, 0)
    while s <= length { let t = s / length, r = root + (tip - root) * t, ds = max(1.2, r * 0.85), theta = lean + curl * pow(t, 2.4), x = sin(theta), z = cos(theta)
      segment(p + side * (sway * t * t), r, .init(z * plane.x, z * plane.y, -x), t, index: index, glowTip: glowTip, jadeFrom: jadeFrom, tint: tint)
      (p, s, index) = (p + SIMD3(x * plane.x, x * plane.y, z) * ds, s + ds, index + 1) } }
  // Camber the silhouette in X after testing the outline in the Y/Z plane.
  mutating func batWing(side: Int, flex: Int) { typealias Joint = SIMD2<Float>
    let f = Float(flex), sy = Float(side), root = Joint(8, 23), elbow = Joint(16, 49 + f), wrist = Joint(32 + f * 0.5, 69 + f), claw = Joint(36 + f * 0.5, 74 + f)
    let fingers: [Joint] = [.init(46, 56 + f), .init(42 - f * 0.5, 34), .init(29, 21), .init(16, 23)]
    let outline = [root, elbow, wrist, fingers[0], SIMD2(36, 48), fingers[1], SIMD2(30, 38), fingers[2], SIMD2(20, 29), fingers[3]]
    func inside(_ q: SIMD2<Float>) -> Bool { var hit = false, b = outline[outline.count - 1]
      for a in outline { if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { hit.toggle() }
        b = a }
      return hit }
    func point(_ p: SIMD2<Float>, relief: Float = 0) -> XYZ { let span = (p.x - 8) / 38, x = -9 - (p.y - 23) * 0.11 - 6.6 * span * span + 2.6 * span + relief
      return .init(x, sy * p.x, p.y) }
    for z in pitches(22, 70 + flex, 2) { for y in pitches(8, 46, 2) { let q = SIMD2(Float(y) + 1, Float(z) + 1)
      guard inside(q) else { continue }
      let p = point(q), lane = side > 0 ? y : -y - 2, mark = (y * 7 + z * 13 + y * z / 4) & 15, near = (Float(z) - 29) / 45 + (Float(y) - 12) / 54
      let hue: UInt32 = near > 0.7 ? (mark < 3 ? 0x547E73 : 0x39665F) : (mark < 7 ? 0x315752 : 0x274641)
      stack.box(Int(p.x.rounded()) - 1, lane, z, 2, 2, 2, hue, emission: 23, normal: .init(0.87, sy * Float(y - 15) * 0.038, 0.2)) } }
    let n = XYZ(0.82, sy * 0.41, 0.32), stem = point(wrist, relief: 1)
    func vein(_ a: XYZ, _ b: XYZ, _ size: Int, _ color: UInt32, _ glow: UInt8) { raisedLine(a, b, size: size, depth: size, color: color, material: size == 1 ? .matte : .slate, emission: glow, normal: n) }
    for (i, finger) in fingers.enumerated() { let anchor = wrist + (finger - wrist) * 0.50, branch = anchor + SIMD2(i == 0 ? -1 : -4, -6 - Float(i % 2) * 2), middle = point(anchor, relief: 1.4)
      vein(stem, middle, 2, 0x729988, 35)
      vein(middle, point(finger, relief: 0.8), 2, 0x507569, 26)
      if inside(branch) { vein(middle, point(branch, relief: 1), 1, 0x659085, 24) } }
    let joint = point(elbow, relief: 2)
    vein(point(root, relief: 2), joint, 4, 0x356259, 29)
    vein(joint, stem, 3, 0x649484, 34)
    vein(stem, point(claw, relief: 2), 2, 0xADC1A0, 38) }
  mutating func raisedLine(_ a: XYZ, _ b: XYZ, size: Int, depth: Int, color: UInt32, material: CityVoxelMaterial, emission: UInt8, normal: XYZ) { let n = max(1, Int(simd_length(b - a).rounded(.up)))
    for i in 0...n { let p = a + (b - a) * (Float(i) / Float(n))
      stack.box(Int(p.x.rounded()) - depth / 2, Int(p.y.rounded()) - size / 2, Int(p.z.rounded()) - size / 2, depth, size, size, color, material: material, emission: emission, normal: normal) } }
  mutating func scutes(center: Texel, radii: XYZ, ink: UInt32, edge: UInt32) { for j in -1...2 { let z = j * 4, v = Float(z) / radii.z
      for i in -1...1 { let y = 4 * i + (j % 2 == 0 ? 0 : 1), w = Float(y) / radii.y, t = 1 - v * v - w * w
        guard t > 0.16 else { continue }
        let u = t.squareRoot(), x = center.x + Int((radii.x * u).rounded()), n = SIMD3(u, w, v + 0.34)
        stack.facets((x - 2, center.y + y - 2, center.z + z - 1, 3, 4, 2, .init(ink, .slate, 24), n), (x - 1, center.y + y - 1, center.z + z + 1, 2, 2, 1, .init(edge, .slate, 26), n)) } } }
  mutating func eyes(_ sockets: [(Int, Int, Int, Int, Int)], lift: Int = 0, blink: Bool = false) { for side in [-1, 1] { for (x, y, z, w, h) in sockets { eye(side: side, x, y, z + lift, w, blink ? 1 : h) } } }
  mutating func eye(side: Int, _ x: Int, _ y: Int, _ z: Int, _ width: Int, _ height: Int) { let lane = (side > 0 ? y : -y) - width / 2, row = z - height / 2, normal = XYZ(0.9, Float(side) * 0.28, 0.2)
    stack.box(x - 5, lane - 1, row - 1, 6, width + 2, height + 2, 0x122C29, material: .slate, emission: 16, normal: normal)
    let iris = CityVoxelEldritch.seafoam
    stack.box(x, lane, row, 2, width, height, iris, material: .glass, emission: height == 1 ? 169 : 223, normal: normal)
    if height > 1 { stack.facets((x + 1, lane + (side > 0 ? 1 : width - 2), row, 1, 1, height - 1, .init(CityVoxelEldritch.pupil, .slate, 27), normal),
             (x + 1, lane + (side > 0 ? 0 : width - 2), row + height - 1, 1, 2, 1, .init(0xE4FFF0, .glass, 249), normal)) }
    for k in 0..<width + 1 { let lift = k >= width / 2 ? 1 : 0, j = side > 0 ? k - 1 : width - k
      stack.box(x - 4 - lift, lane + j, row + height + lift, 5, 1, 2, k % 3 == 0 ? 0x6F9D81 : 0x4A7B65, material: .slate, emission: 30, normal: .init(0.74, Float(side) * 0.3, 0.6)) } }
  mutating func segment(_ p: XYZ, _ radius: Float, _ inner: XYZ, _ t: Float, index: Int, glowTip: Bool, jadeFrom: Float, tint: Int) {
    let (root, shaft, tip): (UInt32, UInt32, UInt32) = tint == 0 ? (0x366962, 0x467D69, 0x599784) : (0x254B47, 0x32675A, 0x528D78), r = max(1, Int(radius.rounded()))
    let lit = glowTip && t > 0.89, base = t < 0.25 ? root : t < 0.7 ? shaft : tip, pale = t >= jadeFrom, cx = Int(p.x.rounded()), cy = Int(p.y.rounded()), cz = Int(p.z.rounded())
    oval(cx, cy, cz, r, r, r, step: r >= 2 ? 2 : 1, material: .slate, glow: lit ? 105 : 27) { u, v, w, x, z in if lit { return CityVoxelEldritch.tipGlow }
      let facing = u * inner.x + w * inner.y + v * inner.z
      if pale && facing > 0.42 { return CityVoxelEldritch.jade }
      if facing < -0.35 && (x + z) & 3 == 0 { return CityVoxelEldritch.deep }
      return base }
    if pale && !lit && index % 3 == 1 { let dot = p + inner * (radius + 0.3), across = abs(inner.y) > abs(inner.x)
      stack.box(Int(dot.x.rounded(.down)), Int(dot.y.rounded(.down)), max(0, Int(dot.z.rounded(.down))), across ? 2 : 1, across ? 1 : 2, 1, CityVoxelEldritch.sucker, material: .slate, emission: 40) } } }
// MARK: - Abyssal basalt
struct CityAbyssMonolith: Sendable, Equatable { let variant: Int, center: CGPoint
  var footprint: CGRect { CityAbyssBasalt.shapes[variant].footprint.offsetBy(dx: center.x, dy: center.y) }
  var height: CGFloat { CityAbyssBasalt.shapes[variant].height }
  var stackKey: String { CityAbyssBasalt.shapes[variant].key } }
enum CityAbyssBasalt {
  static let scale = Scale.basaltScale
  struct Shape: Sendable { let key: String, model: ActorModel
    var footprint: CGRect { model.worldBox(at: .zero).footprint }
    var height: CGFloat { model.worldBox(at: .zero).maxZ }
    func stack() -> Voxels { model.stack } }
  static let shapes = [make(0, 42, 8, 7, 9, -4), make(1, 30, 9, 6, -4, 6), make(2, 52, 8, 7, -9, 4), make(3, 36, 7, 8, 5, 7)]
  static let rimZ: CGFloat = -9.5
  static let rimShapes = (0..<4).map { variant in Shape(key: "fantasy.rlyeh.rim.\(variant)", model: .init(.sculpt { s in
    let colors: [UInt32] = [0x16242C, 0x24363F, 0x16272D, 0x2C454A, 0x30494C]
    for i in 0..<10 { let hash = (i * 23 + variant * 19 + i * i * 11) % 31, x = (i - 5) * 5
      let front = 7 + hash % 12, peak = 83 + hash % 15 - abs(i - 5) * 2
      for (j, color) in colors.enumerated() { let z = j * peak / 5, height = (j + 1) * peak / 5 - z
        let nose = front + (j == 1 ? 5 : -j), back = -15 + (hash + j * 3) % 9
        s.box(x + (j < 2 ? -1 : j % 2), back, z, 5, nose - back, height, color, material: .slate, ao: hash % 5 == 0 ? 95 : 49)
        if j > 1 && hash % 3 == 1 {
          s.box(x + 1, nose - 1, z + 2, 1, 2, height - 3, 0x689189, material: .metal, ao: 56) } } } }, scale: scale)) }
  private static func make(_ variant: Int, _ height: Int, _ radiusX: Int, _ radiusY: Int, _ leanX: Int, _ leanY: Int) -> Shape {
    let shelves: [CGFloat] = [1, 0.89, 0.93, 0.72, 0.77, 0.58, 0.46], colors: [UInt32] = [0x273C41, 0x344D52, 0x52716E, 0x384F56, 0x25363D]
    return Shape(key: "fantasy.rlyeh.basalt.\(variant)", model: .init(.sculpt { s in
    for (level, extent) in shelves.enumerated() { let t = CGFloat(level) / CGFloat(shelves.count - 1), cx = Int((CGFloat(leanX) * t).rounded()), cy = Int((CGFloat(leanY) * t).rounded())
      let rx = Int((CGFloat(radiusX) * extent).rounded()), ry = Int((CGFloat(radiusY) * extent).rounded()), z = level * height / shelves.count, thickness = (level + 1) * height / shelves.count - z
      for column in -rx..<rx { let x = cx + column, chamfer = max(0, abs(column) - rx / 2), seam = (column + 18 + 2 * variant) % 5
        let chip = (column + 23 + level * 3 + variant) % 4 == 0 ? 1 : 0, lip = max(1, ry - chamfer - chip), (cut, notch) = (seam == 1 && level > 0 ? 1 : 0, seam == 3 ? 1 : 0)
        let y = cy - lip + cut, depth = cy + lip - y - notch
        guard depth > 0 else { continue }
        let cap = level == shelves.count - 1, rise = cap ? max(1, thickness - (leanX > 0 ? rx - column - 1 : rx + column) - chip) : thickness
        let color: UInt32 = level == 0 ? (seam == 1 ? 0x18272C : 0x24373C) : (cap && seam != 0 ? 0x60817B : colors[seam])
        s.box(x, y, z, 1, depth, rise, color, material: seam == 2 && level > 1 ? .metal : .slate, ao: seam == 0 || level == 0 ? 76 : 26) } } }, scale: scale)) } }
// MARK: - Fantasy vignettes
enum CityBirdModels {
  static let scale = Scale.gullScale, keys = (0..<4).map { "fantasy.rlyeh.gull.\($0)" }
  private static let plumage: [CityVoxelStack.Block] = [.init(-3, -1, 1, 7, 2, 2, 0x535D6C), .init(1, -1, 2, 3, 2, 2, 0x9D9F96), .init(-6, -1, 2, 3, 2, 1, 0x555A65)]
  static func woodBird(beat: Int) -> CityVoxelStack { let rise = beat == 0 ? 3 : beat == 2 ? -2 : 0
    var stack = Voxels()
    stack.stamp(plumage)
    for side in [-1, 1] { stack.box(-2, side < 0 ? -4 : 1, 2, 4, 3, 2, 0x787D80)
      stack.box(-3, side < 0 ? -8 : 4, 2 + rise, 4, 4, 2, 0x4C5969) }
    return stack }
  static let body: [Voxels.Block] = [.init(-3, -1, 0, 6, 2, 2, 0xC6CDCB), .init(2, -1, 1, 2, 2, 2, 0xE5E7DF), .init(4, 0, 1, 2, 1, 1, 0xB3A482), .init(-5, -1, 0, 3, 2, 1, 0xABB6B6)]
  static func stack(beat: Int) -> Voxels { var stack = Voxels()
    stack.stamp(body)
    let lift = [1, 3, 1, -2][beat]
    for side in [-1, 1] { for span in 0..<7 { let y = side == 1 ? span + 1 : -span - 2, z = lift * span / 5
        stack.box(1 - span / 2, y, z, span < 4 ? 3 : 2, 1, 1, span > 4 ? 0x525F63 : 0xD0D9D6) } }
    return stack } }
enum CityVoxelFantasy {
  static let ink: UInt32 = 0x211E30, scoutSkin: UInt32 = 0xA2EE7C, scoutShade: UInt32 = 0x6CC25E, scoutSuit: UInt32 = 0x3F8E9C, scanner: UInt32 = 0x59E8F6
  static func scoutKey(beat: Int, walking: Bool, scanning: Bool) -> String { "fantasy.scout.\(walking ? beat & 3 : 0).\(scanning)" }
  private static let scoutTorso: VoxelKit = [
    .init(-2, -2, 6, 4, 5, 5, scoutSuit, .metal), .init(-2, -2, 6, 4, 5, 1, 0x2C5D69, .metal),
    .init(-3, -1, 7, 1, 3, 3, 0x294A60, .metal), .init(-3, -1, 9, 1, 3, 1, scanner, .glass, glow: 105),
    .init(-2, -2, 10, 4, 5, 1, 0xA4D7C9, .metal), .init(1, -1, 7, 1, 3, 1, 0x7FF6FF, .glass, glow: 200),
    .init(-1, -4, 7, 2, 2, 4, scoutSkin), .init(-1, -4, 8, 2, 2, 1, 0x306579, .metal)]
  private static let scannerRaised: VoxelKit = [.init(0, 3, 9, 3, 2, 2, scoutSkin), .init(3, 3, 9, 2, 2, 2, 0x2F4F63), .init(5, 3, 10, 1, 2, 1, scanner, glow: 255)]
  private static let scannerLowered: VoxelKit = [.init(-1, 3, 7, 2, 2, 4, scoutSkin), .init(1, 3, 7, 2, 2, 1, 0x2F4F63), .init(2, 3, 8, 1, 1, 1, scanner, glow: 230)]
  private static let scoutHead: VoxelKit = [
    .init(-2, -2, 11, 5, 5, 2, scoutShade), .init(-3, -2, 12, 6, 5, 4, scoutSkin, glow: 46),
    .init(-2, -3, 12, 5, 7, 4, scoutSkin, glow: 46), .init(-2, -2, 16, 4, 5, 2, 0xC1FA91, glow: 46),
    .init(-2, -3, 12, 4, 7, 1, scoutShade), .init(3, 0, 12, 1, 1, 1, 0x376456),
    .init(3, -3, 13, 1, 2, 2, 0x1A1630), .init(3, -3, 15, 1, 1, 1, 0x1A1630), .init(3, -2, 14, 1, 1, 1, 0xC8FBFF, glow: 160),
    .init(3, 2, 13, 1, 2, 2, 0x1A1630), .init(3, 3, 15, 1, 1, 1, 0x1A1630), .init(3, 2, 14, 1, 1, 1, 0xC8FBFF, glow: 160),
    .init(0, -2, 18, 1, 1, 2, 0x4A9A74), .init(0, -2, 20, 1, 1, 2, 0xB8FF9A, glow: 255), .init(0, 2, 18, 1, 1, 2, 0x4A9A74), .init(0, 2, 20, 1, 1, 2, 0xB8FF9A, glow: 255)]
  static func scout(beat: Int, walking: Bool, scanning: Bool) -> Voxels { .sculpt { s in for y in [-2, 1] {
      let side = y < 0 ? -1 : 1, swing = walking ? (beat & 1 == 0 ? side : -side) : 0, lift = walking && beat == (side == 1 ? 3 : 1) ? 1 : 0
      s.joint(.init(swing - 1, y, lift + 1, 2, 2, 5 - lift, scoutShade), .init(swing - 1, y, lift, 3, 2, 1, 0x2D5562)) }
    s.stamp(scoutTorso)
    s.stamp(scanning ? scannerRaised : scannerLowered)
    s.stamp(scoutHead) } }
  static let meteorKey = "fantasy.meteor"
  static func meteor() -> Voxels { .sculpt { s in
    basalt(&s, 0, 0, 0, 12, 7, 4, 3)
    basalt(&s, 5, -3, 0, 8, 4, 1, 3)
    basalt(&s, -4, 3, 0, 7, 4, 3, 2)
  } }
  private static let magma: [(UInt32, UInt8)] = [(0x382120, 0), (0xC5351A, 132), (0xF94A12, 229), (0xFF7C1F, 255)]
  private static func basalt(_ s: inout Voxels, _ x: Int, _ y: Int, _ floor: Int, _ h: Int, _ radius: Int, _ phase: Int, _ heat: Int) {
    let lean = phase % 2 == 0 ? 1 : -1, (lava, glow) = magma[heat]
    for z in stride(from: 0, to: h, by: 2) {
      let r = 1 + radius * (h - z) / h, d = max(1, r - ((z + phase) / 3) % 2)
      let cx = x + lean * z / 4, cy = y + (phase % 3 - 1) * z / 5, step = min(2, h - z)
      let cut = max(1, r / 3 + (phase + z) % 3 / 2), rock: UInt32 = (phase + z / 2) % 4 == 0 ? 0x39313A : 0x241F27
      s.box(cx - r, cy - d + cut, floor + z, 2 * r, 2 * (d - cut), step, rock, material: .stone)
      s.box(cx - r + cut, cy - d, floor + z, 2 * (r - cut), 2 * d, step, rock, material: .stone)
      s.box(cx + r - 2, cy - d + cut, floor + z, 2, max(1, d - cut), step, 0x151419, material: .stone)
      if d > cut + 1, (z + phase) % 7 != 0 {
        // Coplanar cuts in the faces follow each narrowing shelf, rather than protruding.
        let fx = cx - r + cut + (z / 2 + phase) % (2 * (r - cut)), fy = cy + (z / 2 + phase) % (d - cut)
        s.box(fx, cy + d - 1, floor + z, 1, 1, step, lava, emission: glow)
        s.box(cx + r - 1, fy, floor + z + step - 1, 1, 1, 1, lava, emission: glow) } } }
  static func fairyKey(lush: Bool) -> String { "fantasy.fairy.\(lush ? "scarlet" : "dormant")" }
  static func fairyRing(lush: Bool) -> Voxels { .sculpt { s in for (i, tuft) in fairyTufts.enumerated() { let (x, y, cap, stem) = tuft, moss: UInt32 = lush ? (i % 3 == 0 ? 0x76A447 : 0x4D793F) : 0x6F7546
      s.joint(.init(x - 6, y - 5, 0, 12, 10, 2, moss, .foliage), .init(x - 4, y - 7, 0, 8, 14, 1, moss, .foliage))
      mushroom(&s, x, y, cap, stem, lush: lush)
      let dx = x < 0 ? 6 : -6, dy = i % 2 == 0 ? 6 : -6
      mushroom(&s, x + dx, y + dy, max(3, cap - 4), stem / 2, lush: lush)
      if lush { let ox = x + dx / 2, oy = y - dy
        s.joint(.init(ox, oy, 0, 2, 2, 7, 0x446F3B, .foliage), .init(ox - 3, oy, 3, 7, 2, 2, 0x78A64D, .foliage), .init(ox, oy - 2, 5, 2, 6, 2, 0x97B955, .foliage)) } } } }
  private static let fairyTufts: [(Int, Int, Int, Int)] = [(31, 6, 8, 13), (20, 23, 7, 10), (3, 31, 9, 14), (-15, 26, 6, 7),
    (-27, 16, 8, 11), (-32, -2, 7, 9), (-24, -20, 8, 15), (-9, -28, 6, 9), (10, -30, 9, 12), (27, -19, 7, 8)]
  private static func mushroom(_ s: inout Voxels, _ x: Int, _ y: Int, _ radius: Int, _ stem: Int, lush: Bool) { let (r, z, foot) = lush ? (radius, stem + 1, 2) : (max(2, radius / 2), max(3, stem / 3 + 1), 1)
    let (gill, edge, crown): (UInt32, UInt32, UInt32) = lush ? (0xFFE1AE, 0xB52D2D, 0xED5138) : (0x98795A, 0x765031, 0xA87748), rim = lush && r >= 5 ? 3 : 2, top = z + 1 + rim
    s.box(x - foot, y - foot, 1, 2 * foot, 2 * foot, z, lush ? 0xE4C397 : 0xA89371)
    for (level, radius, h, ink) in [(z, r - 1, 1, gill), (z + 1, r, rim, edge), (top, r - 1, foot, crown)] {
      s.cross(x: x, y: y, z: level, span: 2 * radius, thickness: 2 * (radius - max(1, radius / 3)), height: h, color: ink) }
    guard lush else { return }
    let cream: UInt32 = 0xFFF2CA
    s.box(x - 1, y - 1, top + 2, r >= 6 ? 3 : 1, 2, 1, cream, emission: 18)
    if r >= 5 { s.joint(.init(x - r + 2, y + 1, top + 2, 2, 2, 1, cream, glow: 18), .init(x + 2, y - r + 1, top + 1, 2, 2, 1, cream, glow: 18), .init(x + 1, y + r - 1, top - 2, 3, 1, 2, cream, glow: 18)) } }
  static let skySculptDensity = Scale.dragonSampling, dragonScale = Scale.dragonScale, dragonSwiftScale = Scale.swiftScale
  private static let dragonStroke = [1, 11, 16, 10, 0, -8, -12, -6]
  static func dragonWing(phase: Double) -> Int { Int(phase * Double(dragonStroke.count)) & (dragonStroke.count - 1) }
  static func dragonKey(wing: Int) -> String { "fantasy.dragon.\(wing)" }
  private static let dragonTail = [(-9, 0, 12, 6), (-16, -3, 11, 5), (-23, -7, 9, 4), (-29, -8, 7, 4),
    (-35, -6, 7, 3), (-40, -2, 8, 2), (-44, 3, 10, 2), (-47, 9, 13, 1), (-48, 15, 16, 1)]
  private static let deep: UInt32 = 0x194550, jade: UInt32 = 0x27846E, light: UInt32 = 0x6BC695
  private static let gold: UInt32 = 0xD79739, bright: UInt32 = 0xFFE19A, ivory: UInt32 = 0xFFF2C4
  private static let scales: [UInt32] = [deep, 0x20625E, jade, 0x35A07D, light, 0xAAEAB0]
  private static let dragonHull = [(-3, 0, 12, 12, 7, 7), (6, 0, 14, 8, 8, 8), (11, 0, 18, 6, 6, 7),
    (15, 0, 22, 5, 5, 7), (19, 0, 25, 5, 5, 5), (23, 0, 26, 6, 7, 6)]
  private static let dragonHead: VoxelKit = [
    .init(22, -4, 20, 10, 8, 2, gold), .init(25, -3, 20, 8, 6, 2, bright),
    .init(25, -4, 22, 8, 8, 2, 0x472939), .init(27, -3, 22, 6, 6, 1, 0xC46255),
    .init(25, -5, 24, 7, 10, 3, jade), .init(30, -4, 24, 4, 8, 3, 0x359779),
    .init(25, -3, 27, 8, 6, 1, light), .init(28, -2, 28, 4, 4, 1, 0x9BDD98),
    .init(21, -1, 31, 5, 2, 1, light), .init(23, -1, 32, 2, 2, 1, bright, .metal)]
  private static let dragonCheek: VoxelKit = [
    .init(17, 4, 23, 8, 3, 3, deep), .init(16, 6, 25, 6, 2, 2, jade),
    .init(14, 7, 26, 5, 2, 2, light), .init(12, 8, 27, 4, 1, 1, bright),
    .init(18, 5, 22, 4, 2, 2, jade), .init(16, 6, 22, 3, 2, 1, light),
    .init(22, 5, 26, 6, 2, 4, ink), .init(23, 6, 27, 4, 1, 2, 0xFF9924, .glass, glow: 215),
    .init(25, 6, 27, 1, 1, 2, ink), .init(26, 6, 28, 1, 1, 1, ivory, .glass, glow: 255),
    .init(20, 5, 30, 5, 2, 2, light), .init(24, 5, 29, 4, 2, 1, 0x95D991),
    .init(31, 2, 27, 2, 2, 1, deep), .init(32, 3, 26, 2, 1, 1, deep),
    .init(27, 4, 22, 1, 1, 2, ivory), .init(31, 3, 23, 1, 1, 1, ivory)]
  private static let dragonLeg: VoxelKit = [
    .init(-2, 5, 8, 6, 4, 6, jade), .init(-1, 7, 11, 4, 3, 3, 0x359C76),
    .init(0, 8, 13, 3, 2, 1, light), .init(-3, 6, 6, 6, 4, 4, deep),
    .init(-4, 7, 4, 4, 3, 4, jade), .init(-3, 7, 3, 4, 3, 2, gold),
    .init(-3, 6, 2, 5, 5, 2, deep), .init(-2, 7, 3, 3, 3, 1, jade)]
  private static func dragonSpine(_ s: inout Voxels, _ x: Int, _ y: Int, _ z: Int, _ h: Int) {
    // Thin swept sails, with a single ridge line rather than separate bright caps.
    for i in 0..<h {
      let width = 1 + 4 * (h - i - 1) / h
      let color: UInt32 = i == 0 ? deep : i * 3 < h * 2 ? 0x27796E : 0x87CB83
      s.box(x - 2 - i / 4, y - 1, z + i, width, 2, 1, color, normal: .init(0.4, 0, 1)) } }
  // Rigid surfaces are built once. Only the membranes and their spars follow the stroke.
  private static let dragonCore = Voxels.sculpt { s in
    for i in 1..<dragonTail.count {
      let (ax, ay, az, aw) = dragonTail[i - 1], (bx, by, bz, bw) = dragonTail[i]
      let steps = max(ax - bx, abs(by - ay))
      for j in 0..<steps {
        let x = ax + (bx - ax) * j / steps, y = ay + (by - ay) * j / steps
        let z = az + (bz - az) * j / steps, r = aw + (bw - aw) * j / steps, crown = z + (r + 1) / 2
        s.box(x - 2, y - r, z - r / 2, 3, 2 * r, r, j % 3 == 0 ? deep : 0x20625E)
        s.box(x - 2, y - r + 1, z - r / 2 - 1, 3, max(1, 2 * r - 2), 2, j == 0 ? gold : bright)
        s.box(x - 2, y - r, z, 3, 2 * r, crown - z, j % 3 == 0 ? jade : 0x359C76)
        s.box(x - 1, y - r / 2, crown, 2, r, 1, light)
        if (-41 ... -16).contains(x), (x + 1).isMultiple(of: 5) { dragonSpine(&s, x, y, crown, r) } } }
    for j in 0...7 {
      let r = j < 3 ? j + 1 : 1 + (7 - j) / 2
      s.box(-48 - r, 14 + j, 15 + j / 2, 2 * r, 1, r, jade)
      s.paint(-49, 14 + j, 15 + j / 2 + r, 2, 1, 1, .metal(j < 5 ? gold : bright)) }
    for (cx, cy, cz, rx, ry, rz) in dragonHull {
      s.sculptOval(cx, cy, cz, rx, ry, rz, step: 2, glow: 0, trim: { x, z, depth in
        depth + (cx < 19 && ((x + z / 2) & 3) == 0 ? 1 : 0)
      }) { u, v, _, x, z in
        if v < -0.57 || (cx >= 11 && cx <= 19 && u - v > 0.83) { return z % 4 < 2 ? gold : bright }
        let fleck = ((x + (z / 2 & 1) * 2) * 13 + z * 7) & 7
        let band = v < -0.4 ? 0 : v < -0.1 ? 1 : v < 0.52 ? 2 : 3
        return scales[band + (fleck == 0 ? 2 : fleck < 3 ? 1 : 0)] } }
    for (x, z, h) in [(-11, 16, 6), (-6, 18, 7), (-1, 19, 8), (4, 21, 8), (9, 24, 7), (14, 28, 5), (19, 30, 3)] {
      dragonSpine(&s, x, 0, z, h) }
    s.stamp(dragonHead)
    for far in [true, false] {
      s.stamp(dragonCheek, mirror: far)
      for i in 0..<10 {
        let r = 2 - i / 5, y = 4 + i / 2
        let color = i < 3 ? gold : i < 7 ? bright : ivory
        s.paint(20 - i - r, (far ? -y : y) - r, 29 + i, 2 * r + 1, 2 * r, 1, .metal(color)) }
      for x in [-9, 8] {
        let z = x < 0 ? 0 : 2
        s.stamp(dragonLeg, x: x, z: z, mirror: far)
        for toe in 0..<3 {
          let y = 6 + toe * 2, reach = toe == 1 ? 4 : 3
          s.placeBlock(.init(-1, y, 1, reach, 1, 2, bright), x: x, z: z, mirror: far)
          s.placeBlock(.init(reach - 2, y, 0, 1, 1, 2, ivory), x: x, z: z, mirror: far) } } }
    s.magnify(by: Float(skySculptDensity)) }
  // The wrist is at span 15. Each fingertip ends at a long chord between two scallops.
  private static let dragonWingEdge = [(6, -9), (9, -21), (11, -16), (13, -14), (12, -18),
    (9, -26), (5, -15), (0, -19), (-6, -6)]
  private static let dragonFingers = [(7, -21), (23, -26), (31, -19)]
  private static let membrane: [UInt32] = [0x16474E, 0x1B5C60, 0x226F70, 0x2F8980, 0x48A68D, 0x65C29C, 0x86D9AF]
  static func dragon(wing: Int) -> Voxels { .sculpt(dragonCore) { s in
    let n = skySculptDensity, lift = dragonStroke[wing], reach = 32 - abs(lift) / 4
    // A raised wrist and a drooping outer fan expose the web even on the upstroke.
    func altitude(_ span: Int) -> Int {
      let arch = min((span - 3) * 6 * n / 12, (35 - span) * 9 * n / 20 - 3 * n)
      return 15 * n + arch + lift * (span - 3) * n / 32 }
    for side in [-1, 1] {
      func row(_ span: Int) -> Int {
        let offset = 3 * n + (span - 3) * reach * n / 32
        return side < 0 ? -offset - n : offset }
      func normal(_ span: Int) -> XYZ {
        let slope = Float(lift) / Float(reach) + (span < 15 ? 0.5 : -0.45)
        return .init(-0.12, -Float(side) * slope, 1) }
      for span in 3...35 {
        let k = min((span - 3) / 4, dragonWingEdge.count - 2), t = span - 3 - k * 4
        let (l0, r0) = dragonWingEdge[k], (l1, r1) = dragonWingEdge[k + 1]
        let lead = l0 + (l1 - l0) * t / 4, trail = r0 + (r1 - r0) * t / 4
        let y = row(span), z = altitude(span), face = normal(span)
        for x in stride(from: trail, through: lead, by: 2) {
          let width = min(2, lead - x + 1), radial = max(0, 13 - x)
          var fold: Float = 6
          for (tip, end) in dragonFingers {
            let ray = 15 + Float((tip - 15) * radial) / Float(13 - end)
            fold = min(fold, abs(Float(span) - ray)) }
          let tone = min(6, (span - 3) / 7 + radial / 10 + 1)
          let shade = fold > 4 ? 2 : fold > 2 ? 1 : 0
          let panel = membrane[max(0, tone - shade)]
          s.box(x * n, y, z, width * n, n, n, panel, material: .matte, emission: 24, normal: face) }
        s.box(trail * n, y, z, n, n, n, 0x23635E, normal: face)
        s.box(lead * n, y, z, n, n, n, deep, normal: face)
        s.box(lead * n, y, z + n, n, n, 1, 0xBC914C, normal: face) }
      // One native-texel vein per finger. Shared normals keep stepped joints from sparkling.
      for (tip, end) in dragonFingers {
        for x in end...13 {
          let span = 15 + (tip - 15) * (13 - x) / (13 - end)
          s.box(x * n, row(span), altitude(span) + n, n, n, 1, 0xC5A55C, normal: normal(span)) } }
      s.paint(12 * n, row(15), altitude(15) + n, 3 * n, n, n, .metal(gold))
      s.paint(14 * n, row(15), altitude(15) + 2 * n, 2 * n, n, 1, .metal(bright)) } } }
  static func dragonSwiftKey(beat: Int) -> String { "fantasy.dragon.swift.\(beat)" }
  private static let swiftBody: VoxelKit = [
    .init(-4, -1, 2, 7, 2, 2, 0xCADAD8), .init(-2, -2, 3, 5, 4, 2, 0xFFFAE8),
    .init(-3, -1, 5, 6, 2, 1, 0x9BBCC1), .init(2, -2, 4, 3, 4, 2, 0xFFFAE8),
    .init(3, -1, 6, 2, 2, 1, 0x6093A2), .init(5, -1, 4, 2, 2, 1, 0xEAA045, .metal),
    .init(4, -2, 5, 1, 1, 1, ink), .init(4, 1, 5, 1, 1, 1, ink)]
  private static let swiftLift = [2, 0, -2, -1]
  static func dragonSwift(beat: Int) -> Voxels { .sculpt { s in
    s.stamp(swiftBody)
    for far in [true, false] {
      s.placeBlock(.init(-6, 0, 3, 3, 2, 1, 0xC1D9DE), mirror: far)
      s.placeBlock(.init(-8, 1, 3, 3, 1, 1, 0x5A8097), mirror: far)
      for i in 0..<5 {
        let y = 1 + 2 * i, z = 4 + swiftLift[beat] * i / 4, lead = 3 - i * i / 3
        s.placeBlock(.init(lead - 6 + i, y, z, 6 - i, 2, 1, i < 3 ? 0xCADDE3 : 0x597C94), mirror: far)
        s.placeBlock(.init(lead - 2, y, z + 1, 2, 2, 1, i < 4 ? 0xFFFBE6 : 0x9DBFC9), mirror: far) } } } }
  static func birdKey(beat: Int) -> String { "fantasy.bird.\(beat & 1)" }
  private static let birdHead: VoxelKit = [
    .init(1, -1, 0, 2, 3, 2, 0x5E86C2), .init(1, 0, 2, 2, 1, 1, 0x90C4DC),
    .init(3, 0, 0, 1, 1, 1, 0xF7C548), .init(2, -1, 1, 1, 1, 1, ink), .init(2, 1, 1, 1, 1, 1, ink)]
  private static let birdBody: VoxelKit = [
    .init(-2, -1, 1, 4, 3, 3, 0x5E86C2), .init(-1, -1, 1, 3, 3, 1, 0xF2B66D),
    .init(-2, -1, 2, 2, 3, 1, 0x3C5B8E), .init(-4, 0, 3, 3, 1, 1, 0x3C5B8E)]
  static func bird(beat: Int) -> Voxels { .sculpt { s in let peck = beat & 1
    s.stamp(birdBody)
    s.stamp(birdHead, z: 3 - peck)
    s.box(-1, 0, 0, 1, 1, 1, 0x8A6A3A) } } }
