import CoreGraphics
private typealias Scale = CityScale
typealias Mask = RoomEmissionMask
typealias Pavilion = CityVoxelBuildings
typealias Ruins = CityVoxelRuins
struct CityWindowLight: Hashable, Sendable {
  static let night = Self(darkness: 1)
  let bucket: Int
  init(darkness: Double) { bucket = Int((4 * min(1, max(0, darkness))).rounded()) }
  var isOn: Bool { bucket > 0 }
  func floored(_ b: Int) -> Self { Self(darkness: Double(max(bucket, b)) / 4) }
  var amount: Double { Double(bucket) / 4 }
  func emission(_ maximum: Int) -> UInt8 { UInt8(maximum * bucket / 4) }
  static func roomTint(busy: Float) -> UInt32 {
    mix(0xffdf9a, 0xffb861, Int((min(1, max(0, (busy - 0.6) / 0.4)) * 256).rounded()), 256) }
  func color(reflective: UInt32, warm: UInt32) -> UInt32 { bucket == 0 ? reflective : bucket == 4 ? warm : mix(reflective, warm, bucket, 4) } }
private func mix(_ a: UInt32, _ b: UInt32, _ n: Int, _ d: Int = 100) -> UInt32 {
  func channel(_ shift: Int) -> UInt32 { let x = Int((a >> shift) & 255), y = Int((b >> shift) & 255)
    return UInt32(clamping: x + (y - x) * n / d) << shift }
  return channel(16) | channel(8) | channel(0) }
// Local coordinates are along the wall, up from the sill and out toward the viewer.
struct VoxelSpan { let alongX: Bool, u, v: Int, back: Bool
  init(_ alongX: Bool, _ u: Int, _ v: Int, back: Bool = false) { (self.alongX, self.u, self.v, self.back) = (alongX, u, v, back) }
  func rect(_ x: Int, width w: Int, depth d: Int, out: Int = 0) -> (x: Int, y: Int, w: Int, d: Int) {
    let a = u + x, b = back ? v - out - d : v + out
    return alongX ? (a, b, w, d) : (b, a, d, w)
  }
  func lay(_ s: inout Voxels, _ x: Int, _ z: Int, _ w: Int, _ h: Int, _ d: Int, _ paint: Voxels.Paint, out: Int = 0, ao: UInt8 = 0) {
    let r = rect(x, width: w, depth: d, out: out)
    s.box(r.x, r.y, z, r.w, r.d, h, paint.color, material: paint.material, emission: paint.glow, emissionGroup: paint.group, ao: ao) }
}
struct MasonryGrammar { let stone, cap: UInt32
  enum Palette { case raw, civic, wall, slate }
  struct Weathering {
    let ruin: RuinTier?, decay: Wear, unknown: Bool
    var palette: Palette = .raw
    var dark: Bool { ruin?.dark == true }
    var lit: Bool { !dark && decay < 0.10 }
    func tone(_ color: UInt32, _ material: CityVoxelMaterial, _ surface: Palette? = nil) -> UInt32 {
      let fog: UInt32 = 0x8D9BA6
      switch surface ?? palette {
      case .raw: return color
      case .civic:
        // The civic palette rounds channels; pavilion pigments use integer interpolation.
        if dark { return CityVoxelCivic.mix(color, Ruins.cavity, material == .glass ? 0.65 : 0.32) }
        return ruin == .quarantined ? CityVoxelCivic.mix(color, fog, 0.17) : unknown ? CityVoxelCivic.mix(color, fog, 0.5) : color
      case .wall:
        let (pigment, weight): (UInt32, Int) = unknown ? (0xA5AFB7, 76) : dark ? (0x64666A, 56) : ruin == .quarantined ? (0xB6A490, 22) : (0xF4B76F, 4)
        return mix(color, pigment, weight)
      case .slate:
        return dark ? mix(color, 0x353641, 53) : unknown ? mix(color, fog, 52) : color
      } }
  }
  static func bond(_ start: Int, _ length: Int, _ pitch: Int, phase: Int = 0, _ block: (Int, Int, Int) -> Void) { var x = start
    while x < start + length { let joint = x + phase, width = min(pitch - joint % pitch, start + length - x)
      block(x, width, joint / pitch); x += width } }
  // Speckled bond uses the same face coordinates as laid blocks, with a style-specific seeded scatter.
  static func bond(_ s: inout Voxels, _ face: VoxelSpan, seed: Int, flecks: Int,
                   sample: (Int, (Int) -> Double) -> (u: Int, z: Int, w: Int, h: Int, color: UInt32)) {
    for i in 0..<flecks {
      let p = sample(i) { CityRandom.hashFraction(seed, $0) }
      face.lay(&s, p.u, p.z, p.w, p.h, 1, .stone(p.color)) } }
  func voussoir(_ s: inout Voxels, _ face: VoxelSpan, _ x: Int, _ z: Int, _ w: Int, _ h: Int, _ depth: Int, _ index: Int) {
    let key = index == 0, color = key ? cap : index & 1 == 0 ? mix(stone, cap, 42) : stone
    face.lay(&s, x, z, w, h, depth + (key ? 1 : 0), .stone(color)) }
  // Equal angular cuts keep joints close together at the spring and broad at the crown.
  func arch(_ s: inout Voxels, _ face: VoxelSpan, _ x: Int, _ spring: Int, _ w: Int, _ rise: Int, _ band: Int, _ depth: Int,
            deck: Int? = nil, fill: Voxels.Paint? = nil, broken: Bool = false) {
    let n = min(10, max(3, w / 12)), angle = Double.pi / Double(2 * n + 1)
    var left = 0
    for i in -n...n { let right = Int((Double(w) * (1 + sin((Double(i) + 0.5) * angle)) / 2).rounded()), width = right - left
      defer { left = right }
      if width == 0 || (broken && (-1...0).contains(i)) { continue }
      let z = spring + Int((Double(rise) * cos(Double(i) * angle)).rounded())
      if let deck { face.lay(&s, x + left, z, width, deck - z, depth, .stone(stone)) }
      if let fill { face.lay(&s, x + left, spring, width, z - spring, 1, fill) }
      voussoir(&s, face, x + left, z, width, band, depth + 1, i) } }
  func window(_ s: inout Voxels, _ face: VoxelSpan, _ z: Int, _ w: Int, _ h: Int, _ glass: Voxels.Paint, _ frame: UInt32,
              recess: Int, arch rise: Int = 0, transom: Bool = false) {
    let d = recess + 2, thickness = min(4, d), shade = Voxels.Paint.timber(frame)
    face.lay(&s, -1, z - 1, w + 2, h + 2, max(1, recess - 1), .stone(0x30313D), ao: 76)
    face.lay(&s, 0, z, w, h, 1, glass, out: recess - 1, ao: 30)
    face.lay(&s, 2, z + 1, w - 4, max(1, h / 5), 1, .init(mix(glass.color, 0xffebc6, 18), .glass, UInt8(clamping: Int(glass.glow) * 7 / 6), glass.group), out: recess)
    for x in [-2, w] { face.lay(&s, x, z, 2, h, d, shade) }
    let panes = max(2, w / 12)
    for i in 1..<panes { face.lay(&s, i * w / panes - 1, z, 2, h + rise, d, shade) }
    if rise > 0 { arch(&s, face, 0, z + h, w, rise, thickness, d - 1, fill: glass) }
    else { face.lay(&s, -4, z + h, w + 8, thickness, d, .stone(stone)) }
    if !transom { face.lay(&s, -4, z - thickness, w + 8, thickness, d + 1, .stone(cap)) } } }
struct AccretionWord: Hashable, Sendable {
  typealias Axis = DurationBank.Axis
  static let order: [Axis] = [.parked, .burn, .sync, .throttle, .fault, .scar, .vault, .freight, .relay, .serve, .train, .eval]
  private static let taus = order.map { LadderKit($0).tau }
  static let zero = Self(rawValue: 0)
  let rawValue: UInt64

  init(rawValue: UInt64) { self.rawValue = rawValue }
  init(axes: DurationBank, pips: Int = 0, verdict: Int = 0, mixVault: Double = 0) {
    var raw: UInt64 = 0
    for (i, axis) in Self.order.enumerated() {
      raw |= UInt64(min(15, 2 * axes[axis].depth(tau: Self.taus[i]))) << (4 * i) }
    let vault = mixVault >= 1 ? 3 : mixVault > 0 ? UInt64(3.999 * mixVault) : 0
    self.init(rawValue: raw | UInt64(max(0, min(pips, 8))) << 48 | UInt64(max(0, min(verdict, 2))) << 52 | vault << 54)
  }
  func bucket(_ i: Int) -> Int { Int(rawValue >> (4 * i) & 15) }
  func bucket(_ axis: Axis) -> Int { Self.order.firstIndex(of: axis).map { bucket($0) } ?? 0 }
  var pips: Int { Int(rawValue >> 48 & 15) }
  var verdict: Int { Int(rawValue >> 52 & 3) }
  var vaultMix: Int { Int(rawValue >> 54 & 3) }

  func next(axes: DurationBank) -> (AccretionWord, Double) {
    var winner = 0, fraction = 0.0
    for (i, axis) in Self.order.enumerated() where bucket(i) < 15 {
      let depth = 2 * axes[axis].depth(tau: Self.taus[i])
      guard depth < 15 else { continue }
      let f = depth - depth.rounded(.down)
      if f > fraction { (winner, fraction) = (i, f) } }
    return fraction == 0 ? (self, 0) : (.init(rawValue: rawValue + (1 << (4 * winner))), fraction)
  }

  func isNested(in other: Self) -> Bool {
    verdict == other.verdict && vaultMix == other.vaultMix && pips <= other.pips &&
      Self.order.indices.allSatisfy { bucket($0) <= other.bucket($0) }
  }
}

struct AccretionSockets: Sendable, Equatable {
  typealias Axis = DurationBank.Axis
  enum Layer: UInt8, Sendable { case roof, facade, arcade, parapet }
  struct Socket: Sendable, Equatable {
    let layer: Layer, point: Texel, face: Int8, extent: SIMD2<Int>
    var flat = false
    var curb = 0
  }
  let byAxis: [[Socket]]
  static let empty = Self(byAxis: [])

  fileprivate static func deal(_ sockets: [Socket], _ axes: [Axis], seed: UInt64, limit: Int = .max,
                               start: Int = 0, dropLast: Bool = false, into list: inout [[Socket]]) {
    var order = axes, random = SplitMix64(state: seed)
    for i in order.indices.dropFirst().reversed() { order.swapAt(i, Int(random.next() % UInt64(i + 1))) }
    for i in 0..<(sockets.count - (dropLast ? 1 : 0)) {
      guard i / order.count < limit else { break }
      list[order[i % order.count].rawValue].append(sockets[(start + i) % sockets.count]) }
  }
  fileprivate static func table() -> [[Socket]] { Array(repeating: [], count: Axis.allCases.count) }

  static func make(design: Pavilion.Design, building: BuildingSpec, base: Pavilion.RoofLayout, lot: CGRect? = nil) -> Self {
    let seed = UInt64(design.seed), roof = design.top(building: building)
    var table = table(), pads: [Socket] = []
    let pad = CGRect(x: -13, y: -13, width: 26, height: 26)
    for y in stride(from: roof.y + 19, through: roof.maxY - 19, by: 30) {
      for x in stride(from: roof.x + 19, through: roof.maxX - 19, by: 30) {
        let rect = pad.offsetBy(dx: CGFloat(x), dy: CGFloat(y))
        // The 30-texel grid already separates 26-texel pads from one another.
        guard base.clear(rect), !design.crossWing || roof.rear.footprint.contains(rect) ||
          roof.front(from: 0).footprint.contains(rect) else { continue }
        let lowX = x - 12, highX = x + 12, lowY = y - 12, highY = y + 12
        let a = design.roofSlope(atX: lowX, y: lowY, on: roof)
        let b = design.roofSlope(atX: highX, y: lowY, on: roof)
        let c = design.roofSlope(atX: lowX, y: highY, on: roof)
        let d = design.roofSlope(atX: highX, y: highY, on: roof)
        let top = max(a, b, c, d, design.roofSlope(atX: x, y: y, on: roof))
        let point = Texel(x, y, roof.z + top)
        pads.append(.init(layer: .roof, point: point, face: -1, extent: .init(26, 26), curb: top - min(a, b, c, d))) } }
    if !pads.isEmpty {
      let cut = Int(seed % UInt64(pads.count)), spare = pads.count > 7
      // Train shares the freight dock, but needs its thermal stack on work sites with a spare pad.
      if spare { table[Axis.train.rawValue].append(pads[(cut + pads.count - 1) % pads.count]) }
      deal(pads, [.burn, .throttle, .serve, .eval, .relay, .parked, .sync],
           seed: seed ^ 0xA1, limit: 3, start: cut, dropLast: spare, into: &table) }

    var facade: [Socket] = [], visitedGround = false
    Pavilion.Masonry.walk(design, building, design.height) { _, a, b in
      guard !visitedGround else { return }
      visitedGround = true
      for side in [false, true] where design.scaffoldFace != (side ? .right : .front) {
        // The outer side wall is the return wing, or the recessed arcade's upper hall.
        let shape = side ? b ?? a : a
        let (wall, grid) = shape.wall(side)
        let length = grid.length, bays = design.bayCount(length, base: true)
        let doorBay = min(bays - 1, max(0, (design.doorX - wall.x) * bays / max(1, length)))
        appendBays(wall, side: side, length: length, count: bays, skipping: side ? nil : doorBay,
                   z: shape.bottom, height: min(wall.z, roof.z - 16) - shape.bottom, into: &facade) } }
    deal(facade, [.burn, .throttle, .sync, .vault, .fault, .scar, .eval], seed: seed ^ 0xA2, into: &table)

    let front = wallLength(design.wing, side: false, wing: design.crossWing)
    var arcade: [Socket] = []
    for (i, offset) in [-36, -12, 12, 36].enumerated() {
      let width = min(38, front / 5), center = design.doorX + offset * front / 100
      let y0 = design.d + (design.arcade ? 32 : 17)
      let rect = CGRect(x: center - width / 2, y: y0, width: width, height: 40)
      let clear = rect.intersection(.init(x: 0, y: y0, width: front, height: 40)).intersection(lot ?? design.accretionLot)
      guard !clear.isNull else { continue }
      let x = Int(clear.minX.rounded(.up)), y = Int(clear.minY.rounded(.up))
      let w = Int(clear.maxX.rounded(.down)) - x, d = Int(clear.maxY.rounded(.down)) - y
      guard w >= 8, d >= 8 else { continue }
      let doorHalf = design.doorW / 2 + Scale.texels(0.25)
      let approach = x < design.doorX + doorHalf && x + w > design.doorX - doorHalf
      arcade.append(.init(layer: .arcade, point: .init(x, y, Scale.plotSlabHeightTexels), face: -1,
                          extent: .init(w, d), flat: i == 1 || i == 2 || approach)) }
    deal(arcade, [.serve, .freight, .train, .vault, .relay], seed: seed ^ 0xA3, into: &table)

    let runs = parapets([roof], wing: design.crossWing)
    deal(runs, [.relay, .eval, .sync], seed: seed ^ 0xA4, into: &table)
    return .init(byAxis: table)
  }

  static func civic(spans: [Pavilion.RoofSpan], bottom: Int, seed: UInt32) -> Self {
    var table = table(), bays: [Socket] = []
    for span in spans { for side in [false, true] {
      let length = side ? span.d : span.w, count = max(1, length / 38)
      appendBays(span, side: side, length: length, count: count, skipping: side ? nil : count / 2,
                 z: bottom + 5, height: span.z - bottom - 21, into: &bays) } }
    deal(bays, [.vault, .scar, .fault, .freight, .relay], seed: UInt64(seed) ^ 0xA2, into: &table)
    deal(parapets(spans, wing: false), [.relay], seed: UInt64(seed) ^ 0xA4, into: &table)
    return .init(byAxis: table)
  }

  private static func wallLength(_ span: Pavilion.RoofSpan, side: Bool, wing: Bool) -> Int {
    side ? (wing ? span.rearDepth : span.d) : (wing ? span.frontWidth : span.w)
  }
  private static func appendBays(_ span: Pavilion.RoofSpan, side: Bool, length: Int, count: Int, skipping: Int? = nil,
                                 z: Int, height: Int, layer: Layer = .facade, margin: Int = 3, into sockets: inout [Socket]) {
    guard height >= 8 else { return }
    for i in 0..<count where i != skipping {
      let start = i * length / count + margin, width = (i + 1) * length / count - start - margin
      if width >= 8 {
        sockets.append(.init(layer: layer, point: span.point(side, start, z, out: 0), face: side ? 1 : 0, extent: .init(width, height)))
      }
    }
  }
  private static func parapets(_ spans: [Pavilion.RoofSpan], wing: Bool) -> [Socket] {
    var sockets: [Socket] = []
    for span in spans { for side in [false, true] {
      let length = wallLength(span, side: side, wing: wing)
      let count = !side && length >= 80 ? 2 : 1
      appendBays(span, side: side, length: length, count: count, z: span.z - 16, height: 10,
                 layer: .parapet, margin: 4, into: &sockets) } }
    return sockets
  }
}

enum Accretion {
  typealias Axis = DurationBank.Axis
  typealias Socket = AccretionSockets.Socket
  private static let steel: UInt32 = 0x8B9BA3, housing: UInt32 = 0x63808A, soot: UInt32 = 0x3A3632
  private static let conduit: UInt32 = 0x2B3A4A, link: UInt32 = 0x8BE04E, teal: UInt32 = 0x00C2D1, violet: UInt32 = 0xA77DFF
  private static let tape: UInt32 = 0xF2C94C, dark: UInt32 = 0x1C1C1C, board: UInt32 = 0x1E2329
  private static let crate: UInt32 = 0xB8864B, band: UInt32 = 0x5A4632, amber: UInt32 = 0xFFB020

  private static func active(_ sockets: AccretionSockets, axis: Axis, count: Int, _ visit: (Socket, Int, Int) -> Void) {
    let index = axis.rawValue
    guard count > 0, index < sockets.byAxis.count else { return }
    for (j, socket) in sockets.byAxis[index].prefix(1 + (count - 1) / 3).enumerated() {
      visit(socket, count - 1 - 3 * j, j) }
  }
  static func visit(_ sockets: AccretionSockets, word: AccretionWord, seed: UInt64, burnOverflow: Int = 0, _ emit: (Voxels.Block) -> Void) {
    for (i, axis) in AccretionWord.order.enumerated() {
      let count = word.bucket(i) + (axis == .burn ? burnOverflow : 0)
      active(sockets, axis: axis, count: count) { socket, stage, j in
        kit(axis, socket, stage: stage, word: word, seed: seed ^ UInt64(0xA0 + axis.rawValue) ^ UInt64(j), emit) } }
  }
  private static let flueX = -9, finStep = 5
  private static func flueHeight(_ stage: Int) -> Int { 8 + 3 * stage }
  /// Emits the mouths of already-built roof flues, without constructing the voxel kits.
  static func visitBurnStacks(_ sockets: AccretionSockets, word: AccretionWord, burnOverflow: Int = 0, _ visit: (Texel) -> Void) {
    active(sockets, axis: .burn, count: word.bucket(.burn) + burnOverflow) { socket, stage, _ in
      if socket.layer == .roof { visit(socket.point &+ Texel(flueX, 0, flueHeight(stage))) } }
  }

  static func kit(_ axis: Axis, _ socket: Socket, stage s: Int, word: AccretionWord, seed: UInt64, _ emit: (Voxels.Block) -> Void) {
    let p = socket.point, wide = socket.extent.x, high = socket.extent.y
    func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
             _ color: UInt32, _ material: CityVoxelMaterial = .metal, glow: UInt8 = 0, group: UInt16 = 0) {
      guard w > 0, d > 0, h > 0 else { return }
      emit(.init(p.x + x, p.y + y, p.z + z, w, d, h, color, material, glow: glow, group: group))
    }
    func wall(_ u: Int, _ v: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
              _ color: UInt32, _ material: CityVoxelMaterial = .metal, glow: UInt8 = 0, group: UInt16 = 0) {
      let a = max(0, u), b = max(0, z), width = min(wide, u + w) - a, height = min(high, z + h) - b
      let out = v + 6
      if socket.face == 1 { box(out, a, b, d, width, height, color, material, glow: glow, group: group) }
      else { box(a, out, b, width, d, height, color, material, glow: glow, group: group) }
    }
    func floor(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
               _ color: UInt32, _ material: CityVoxelMaterial = .metal, glow: UInt8 = 0) {
      let a = max(0, x), b = max(0, y)
      box(a, b, z, min(wide, x + w) - a, min(high, y + d) - b, h, color, material, glow: glow)
    }
    func turned(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32, glow: UInt8 = 0) {
      switch SplitMix64.mix(seed) & 3 {
      case 0: box(x, y, z, w, d, h, color, glow: glow)
      case 1: box(-y - d, x, z, d, w, h, color, glow: glow)
      case 2: box(-x - w, -y - d, z, w, d, h, color, glow: glow)
      default: box(y, -x - w, z, d, w, h, color, glow: glow) }
    }
    let verdict: UInt32 = word.verdict == 1 ? 0x3FB950 : word.verdict == 2 ? 0xF85149 : board
    let verdictGlow: UInt8 = word.verdict == 0 ? 0 : 90
    let mid = wide / 2
    if socket.layer == .roof { box(-4, -4, -socket.curb, 8, 8, socket.curb, conduit, .stone) }
    switch (socket.layer, axis) {
    case (.roof, .burn):
      box(-7, -6, 0, 14, 12, 6, housing)
      box(4, 6, 3, 3, 2, 2, 0x75827B, glow: 70, group: Mask.indicator)
      for z in stride(from: 6, through: 6 + finStep * (s / 3), by: finStep) {
        box(-7, -6, z, 14, 12, 4, 0x75969B, group: Mask.fins)
        box(-7, -6, z + 4, 14, 12, 1, soot) }
      let height = flueHeight(s), foot = -socket.curb
      for dx in [-2, 1] {
        box(flueX + dx, -2, foot, 1, 4, height - foot, conduit)
        box(flueX - 1, dx, foot, 2, 1, height - foot, soot) }
      for z in stride(from: 6, to: height, by: 6) { box(flueX - 3, -3, z, 6, 6, 1, soot) }
    case (.roof, .throttle):
      for i in 0...s / 5 {
        let x = i % 2 * 14 - 7, y = i / 2 * 14 - 7
        box(x - 6, y - 6, 0, 12, 12, 4, housing)
        box(x - 1, y - 1, 4, 3, 3, 2, steel)
        box(x - 4, y, 6, 8, 1, 1, 0xB4D5D6) }
      if s >= 3 {
        box(-1, -1, 0, 2, 2, 12, steel)
        box(-9, -1, 12, 18, 2, 2, 0xB4D5D6) }
    case (.roof, .sync):
      box(-3, -3, 0, 6, 6, 8, conduit)
      turned(-1, -1, 8, 2 + 2 * min(6, s), 2, 2, conduit)
      for x in stride(from: 0, through: min(12, 2 * s), by: 4) { turned(x, -1, 10, 1, 2, 1, link, glow: 70) }
    case (.roof, .serve):
      for i in 0...s / 4 {
        let u = -9 + 6 * i, h = 18 + 4 * i
        box(u - 1, u - 1, 0, 3, 3, h, steel)
        box(u - 4, u - 1, h - 6, 3, 2, 2, steel)
        box(u + 2, u - 1, h - 6, 3, 2, 2, steel)
        box(u - 1, u - 1, h, 3, 3, 2, teal, .glass, glow: 90) }
    case (.roof, .train):
      Voxels.roundRows(5, step: 2) { y, half in
        box(-half, y, 0, 2 * half, 2, 12, 0x4A4440, .stone)
        for k in 0...s {
          if k > 0 { box(-half, y, 10 + 3 * k, 2 * half, 2, 2, 0x4A4440, .stone) }
          box(-half, y, 12 + 3 * k, 2 * half, 2, 1, 0xFF7A1A, glow: 80) } }
    case (.roof, .eval):
      box(-1, -1, 0, 2, 2, 14 + s, steel)
      box(-4, 0, 13, 3, 1, 1, steel)
      box(1, 0, 13, 4, 1, 1, steel)
      box(0, -4, 13, 1, 3, 1, steel)
      for (x, y) in [(-6, 0), (5, 0), (0, -6)] { box(x, y, 13, 2, 2, 2, 0xE8E8E8) }
    case (.roof, .relay):
      for z in stride(from: 0, to: 20 + 2 * s, by: 4) {
        box(-1, -1, z, 3, 3, min(4, 20 + 2 * s - z), z / 4 % 2 == 0 ? tape : dark) }
      turned(2, -1, 18, 11, 2, 2, tape)
      turned(-12, -1, 18, 11, 2, 2, dark)
      turned(12, 0, 10, 1, 1, 8, dark)
    case (.roof, .parked):
      box(-7, -6, 0, 14, 12, 14, housing)
      box(-9, -8, 14, 18, 16, 2, 0x2F6FB5, .wood)
      for (x, y) in [(-9, -8), (8, 7), (-9, 7), (8, -8)] { box(x, y, 6, 1, 1, 8, 0xD8343C) }
      if s >= 6 { box(0, 0, 16, 3, 3, 2, amber, .glass, glow: 90) }
    case (.facade, .burn):
      let growth = 0.35 - 0.65 * expm1(-Double(s) / 7.4)
      let reach = max(1, Int(Double(high - 6) * growth))
      for u in stride(from: 0, to: wide, by: 3) { wall(u, 0, 6, 1, 3, reach, 0x75969B, group: Mask.fins) }
      for u in stride(from: 1, to: wide, by: 6) {
        let growth = Double(s * (4 + u % 5)) / 4
        let run = 2 + Int(Double(high - 2) * growth / (Double(high) + growth))
        wall(u, 0, high - run, 1, 1, run, soot, .stone) }
    case (.facade, .throttle), (.facade, .parked):
      for k in 0...s / 2 { wall(0, 0, high * 3 / 4 - 2 * k, wide, 2, 1, axis == .parked ? soot : steel) }
    case (.facade, .sync):
      wall(mid - 2, 0, 0, 4, 3, high, conduit)
      for z in stride(from: 10, to: high, by: 12) { wall(mid - 1, 3, z, 2, 1, 2, link, .glass, glow: 70) }
    case (.facade, .eval):
      let u = max(0, mid - 8)
      wall(u, 0, high / 2, 16, 2, 10, board)
      wall(u + 2, 2, high / 2 + 3, 6, 1, 4, verdict, .glass, glow: verdictGlow)
      for k in 0..<min(3, word.pips) {
        let z = word.verdict == 1 ? 4 + k : word.verdict == 2 && k != 1 ? 6 : 4
        wall(u + 10 + 2 * k, 2, high / 2 + z, 1, 1, 2, violet, .glass, glow: 60) }
    case (.facade, .vault):
      for k in 0...s / 3 {
        let u = (k % max(1, wide / 11)) * 11, z = (k / max(1, wide / 11)) * 18
        let roll = Int(SplitMix64.mix(seed ^ UInt64(k)) % 3)
        if roll < word.vaultMix {
          wall(u, 0, z, 10, 2, 14, 0x5B6670)
          wall(u + 2, 2, z + 4, 6, 1, 6, 0xC9B37E)
          for x in [1, 8] { for y in [1, 12] { wall(u + x, 2, z + y, 1, 1, 1, 0xC9B37E) } }
          wall(u + 4, 2, z + 15, 2, 1, 2, 0xFF9F1C, .glass, glow: 80)
        } else {
          wall(u, 0, z, 8, 7, 7, crate, .wood)
          wall(u, 7, z + 2, 8, 1, 2, band, .wood) } }
    case (.facade, .freight):
      let u = max(0, mid - 7)
      wall(u, 0, 0, 14, 2, 12, 0x6B7178)
      for z in [1, 5, 10] { wall(u, 2, z, 14, 1, 1, tape) }
    case (.facade, .fault):
      let z = high - 4
      for u in stride(from: 0, to: wide, by: 3) { wall(u, 0, z, 3, 2, 2, u % 6 == 0 ? tape : dark) }
      for k in 0..<(2 + s) {
        let r = SplitMix64.mix(seed ^ 0xF0 ^ UInt64(k))
        wall(Int(r % UInt64(wide)), 0, 1 + Int((r >> 8) % UInt64(max(1, z - 4))),
             3 + Int((r >> 16) % 3), 1, 2 + Int((r >> 20) % 3), 0x2A2826, .stone) }
    case (.facade, .scar):
      for k in 0..<(2 * (1 + s)) {
        let r = SplitMix64.mix(seed ^ 0x5C ^ UInt64(k)), h = 4 + Int(r % 11)
        wall(Int((r >> 8) % UInt64(wide)), 0, high * (2 + k % 2) / 5 - h, 1, 1, h, 0x7A4A2E, .stone) }
      for k in 0..<(s / 3) {
        let r = SplitMix64.mix(seed ^ 0x5D ^ UInt64(k))
        wall(Int(r % UInt64(wide)), 1, Int((r >> 8) % UInt64(high - 5)), 6, 2, 5, 0x9C7A4F, .wood) }
    case (.facade, .relay), (.parapet, .relay):
      let columns = max(1, wide / 4)
      for k in 0..<word.pips {
        wall(4 * (k % columns), 0, 4 * (k / columns), 3, 2, 3, violet, .glass, glow: 60) }
    case (.parapet, .eval):
      wall(mid - 4, 0, 0, 8, 2, 5, board)
      wall(mid - 3, 2, 1, 6, 1, 3, verdict, .glass, glow: verdictGlow)
    case (.parapet, .sync):
      for k in 0...s / 4 {
        wall(10 * k, 0, 0, 5, 2, 4, conduit)
        wall(10 * k + 1, 2, 1, 3, 1, 2, link, .glass, glow: 60) }
    case (.arcade, .serve):
      // The socket bounds clip the disc to its bay. Neighbouring bays keep their own floor.
      let radius = Scale.texels(1.2 + 0.175 * CGFloat(s + 1)), center = high / 2
      for y in stride(from: 0, to: high, by: 4) { for x in stride(from: 0, to: wide, by: 4) {
        let dx = x + 2 - mid, dy = y + 2 - center
        if dx * dx + dy * dy <= radius * radius {
          floor(x, y, 0, 4, 4, 1, (x / 4 + y / 4) % 2 == 0 ? 0xD9D2C3 : 0xC8BFAD, .stone) } } }
      if !socket.flat {
        for k in 0...s / 6 {
          let x = mid - 5 + (k == 0 ? 0 : (k == 1 ? -12 : 12)), y = center - 4
          guard x >= 1, x + 11 <= wide else { continue }
          floor(x, y, 1, 10, 8, 7, 0x6A5140, .wood)
          floor(x - 1, y - 1, 8, 12, 10, 2, teal)
          floor(x + 1, y + 8, 4, 8, 1, 3, teal, .glass, glow: 60) } }
    case (.arcade, .train), (.arcade, .freight):
      if !socket.flat {
        floor(mid - 15, 0, 0, 30, 12, 6, 0x8A8F94, .stone)
        floor(mid - 15, 0, 6, 30, 1, 1, tape)
        for k in 0...s / 3 {
          let x = mid - 12 + (k % 3) * 8, z = 6 + (k / 3) * 6
          floor(x, 2, z, 7, 7, 6, crate, .wood)
          floor(x, 9, z + 2, 7, 1, 2, band, .wood) } }
      for k in 0...s / 5 { floor(mid - 13 + 10 * k, 12, 0, 1, 8, 1, tape, .stone) }
    case (.arcade, .vault):
      if socket.flat { floor(mid - 4, 4, 0, 8, 8, 1, 0x5B6670) }
      else { for k in 0...s / 4 {
        floor(mid - 4, 4, 7 * k, 8, 8, 7, crate, .wood)
        floor(mid - 4, 12, 7 * k + 2, 8, 1, 2, band, .wood) } }
    case (.arcade, .relay):
      floor(mid - 4, 4, 0, 8, 6, 1, violet, .stone)
      if !socket.flat {
        floor(mid - 1, 6, 1, 2, 2, 15, steel)
        floor(mid - 2, 5, 16, 4, 4, 3, violet, .glass, glow: 60)
        for k in 0..<min(4, word.pips) { floor(mid - 4 + 2 * k, 7, 9, 1, 4, 2, violet) } }
    default: break
    }
  }
}

enum BurnoutFittings {
  private static let post: UInt32 = 0x5A6068, white: UInt32 = 0xF2F2EE, tape: UInt32 = 0xF2C94C, net: UInt32 = 0x3F4A52
  private static let inset = 4, thickness = 4, height = 32, pitch = 36, stripe = 5

  private static func corners(_ roof: Pavilion.RoofSpan, wing: Bool) -> [SIMD2<Int>] {
    let x = roof.x + inset, y = roof.y + inset, right = roof.maxX - inset, front = roof.maxY - inset
    if wing {
      let elbowX = roof.x + roof.frontWidth - inset, elbowY = roof.y + roof.rearDepth - inset
      return [.init(x, y), .init(right, y), .init(right, elbowY), .init(elbowX, elbowY), .init(elbowX, front), .init(x, front)]
    }
    return [.init(x, y), .init(right, y), .init(right, front), .init(x, front)]
  }
  private static func support(_ design: Pavilion.Design, _ roof: Pavilion.RoofSpan, x: Int, y: Int) -> Int {
    design.surface(roof, .init(x, y, 0)) - 2
  }
  private static func mount(_ design: Pavilion.Design, _ roof: Pavilion.RoofSpan) -> Texel {
    let x = roof.x + (design.crossWing ? roof.frontWidth : roof.w) - inset, y = roof.maxY - inset
    return .init(x, y, support(design, roof, x: x, y: y))
  }
  private static func beaconColor(_ depth: Double) -> UInt32 {
    let alarm = mix(0xFFB020, 0xFF3B30, Int(100 * Curve.ss(1.5, 3.5, depth)))
    return mix(alarm, 0xB22218, Int(75 * exhaust(depth: max(0, depth - 3.5)))) }
  static func beacon(design: Pavilion.Design, building: BuildingSpec, depth: Double) -> (point: Texel, color: UInt32)? {
    guard depth >= 0.5 else { return nil }
    let p = mount(design, design.top(building: building))
    return (.init(p.x, p.y, p.z + height + 4), beaconColor(depth))
  }
  /// Cache geometry in half-log-depth steps, independently of the fixed 4-bit telemetry word.
  static func overflow(depth: Double) -> Int { max(0, Int(2 * depth) - 15) }
  /// Continuous normalized plume strength; the renderer can grow plume height independently.
  static func exhaust(depth: Double) -> Double { depth / (depth + 2) }

  static func visit(_ design: Pavilion.Design, building: BuildingSpec, bucket: Int, _ emit: (Voxels.Block) -> Void) {
    guard bucket > 0 else { return }
    let roof = design.top(building: building)
    func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int,
             _ color: UInt32, _ material: CityVoxelMaterial = .metal) {
      guard w > 0, d > 0, h > 0 else { return }
      emit(.init(x, y, z, w, d, h, color, material))
    }
    let p = mount(design, roof), half = thickness / 2, depth = Double(bucket) * 0.5
    box(p.x - half, p.y - half, p.z, thickness, thickness, height, post)
    box(p.x - 3, p.y - 3, p.z + height, 6, 6, 2, post)
    emit(.init(p.x - 2, p.y - 2, p.z + height + 2, 4, 4, 4, beaconColor(depth), .glass, glow: 120))
    guard bucket > 1 else { return }
    let fenceProgress = bucket - 1
    // A corner post owns the vertex; each adjoining rail ends against that post. The L-wing
    // uses its actual outline, not two rectangles with a fence across the middle.
    let outline = corners(roof, wing: design.crossWing)
    for i in outline.indices {
      let a = outline[i], b = outline[(i + 1) % outline.count], alongX = a.y == b.y
      if a.x != p.x || a.y != p.y {
        box(a.x - half, a.y - half, support(design, roof, x: a.x, y: a.y), thickness, thickness, height, post) }
      let fixed = alongX ? a.y : a.x
      let start = (alongX ? min(a.x, b.x) : min(a.y, b.y)) + half
      let end = (alongX ? max(a.x, b.x) : max(a.y, b.y)) - half
      func rail(_ u: Int, _ length: Int, _ color: UInt32) {
        let center = u + length / 2, x = alongX ? center : fixed, y = alongX ? fixed : center
        box(alongX ? u : x - half, alongX ? y - half : u, support(design, roof, x: x, y: y),
            alongX ? length : thickness, alongX ? thickness : length, height, color) }
      for u in stride(from: start, to: end, by: pitch) {
        guard fenceProgress > (i + (u - start) / pitch) % 5 else { continue }
        let panelEnd = min(end, u + pitch), postEnd = u == start ? u : min(panelEnd, u + thickness)
        rail(u, postEnd - u, post)
        for v in stride(from: postEnd, to: panelEnd, by: stripe) {
          rail(v, min(stripe, panelEnd - v), (v - postEnd) / stripe % 2 == 0 ? white : tape) } }
    }

    guard bucket >= 6 else { return }
    // Find the second sill in the same wall grammar that lays out the masonry windows.
    var sill: (Pavilion.RoofSpan, Int)?, firstSideSill: Int?
    func scan(_ shape: Pavilion.Masonry.HallShape) {
      let (wall, _) = shape.wall(true), z = shape.bottom + shape.rows.center(0)
      if let first = firstSideSill, z > first { sill = (wall, z); return }
      if firstSideSill == nil { firstSideSill = z }
      if shape.rows.count > 1 { sill = (wall, shape.bottom + shape.rows.center(1)) } }
    Pavilion.Masonry.walk(design, building, design.height) { _, a, b in
      guard sill == nil else { return }
      scan(a)
      if sill == nil, let b { scan(b) } }
    if let (wall, z) = sill {
      let length = min(wall.d - 8, 108), start = wall.y + (wall.d - length) / 2, x = wall.maxX
      let reach = Scale.texels(1.2), sag = Scale.texels(0.3)
      if length > 8 {
        func level(_ u: Int) -> Int { z - sag * u * (2 * reach - u) / (reach * reach) }
        // Narrow strands leave the mesh visually open; the host stack uses opaque boxes.
        for u in stride(from: 0, to: reach, by: 6) {
          let end = min(reach, u + 6), top = level(u), low = level(end)
          box(x + u, start, top - 1, 1, length, 1, net, .matte)
          for y in stride(from: start, to: start + length, by: 8) {
            box(x + u, y, low - 1, end - u, 1, top - low + 1, net, .matte) } }
        box(x + reach - 1, start, level(reach), 1, length, 2, net)
        for y in [start - 1, start + length - 1] {
          box(x - 1, y, z - 2, 3, 3, 7, post)
          box(x + 2, y, z + 3, reach - 2, 2, 2, post)
          box(x + reach - 2, y, level(reach), 2, 2, z + 3 - level(reach), post) } }
    }

    guard bucket >= 8 else { return }
    // Streaks hang from a fixed eave line and only lengthen downward, so every deeper bucket nests the shallower one.
    let grow = depth - 4, patina = exhaust(depth: grow * 2), reach = (roof.z - Scale.plotSlabHeightTexels) * 3 / 4
    let pigment = mix(design.facade, 0x3A3632, Int(40 + 55 * patina))
    func streak(_ side: Bool, _ u: Int, _ w: Int, _ h: Int) {
      let length = min(reach, h), span = reach - length, growth = Double(h + 6) * 0.6 * grow
      let height = length + Int(Double(span) * growth / (Double(span) + growth + 1))
      let a = roof.point(side, u, roof.z - height - 5, out: 1)
      box(a.x, a.y, a.z, side ? 1 : w, side ? w : 1, height, pigment, .stone) }
    for side in [false, true] {
      let length = side ? (design.crossWing ? roof.rearDepth : roof.d) : (design.crossWing ? roof.frontWidth : roof.w)
      for u in stride(from: 3, to: length - 3, by: 7) {
        let roll = SplitMix64.mix(UInt64(design.seed) ^ UInt64(u) ^ (side ? 0xB4 : 0x44))
        streak(side, u, min(length - u, 2 + Int((roll >> 6) % 5)), 3 + Int(roll % 29))
        // Density thickens continuously: each bay's secondary run appears once the patina passes its seeded threshold.
        if u + 4 < length - 3, Double(roll >> 40 & 0xFF) / 256 < patina { streak(side, u + 4, min(length - u - 4, 2), 2 + Int((roll >> 20) % 17)) } } }
  }
}

protocol CityVoxelMason { var stack: Voxels { get set }
  var weathering: MasonryGrammar.Weathering { get }
  var inset: Int { get } }
extension CityVoxelMason {
  mutating func place(_ p: Voxels.Block, x: Int = 0, y: Int = 0, z: Int = 0) {
    box(x + p.x, y + p.y, z + p.z, p.w, p.d, p.h, p.color, p.material, emission: p.glow, group: p.group) }
  mutating func accrete(_ sockets: AccretionSockets, word: AccretionWord, seed: UInt64, burnOverflow: Int = 0) {
    Accretion.visit(sockets, word: word, seed: seed, burnOverflow: burnOverflow) { place($0) } }
  mutating func burnout(_ design: Pavilion.Design, building: BuildingSpec, bucket: Int) {
    BurnoutFittings.visit(design, building: building, bucket: bucket) { place($0) } }
  var lit: Bool { weathering.lit }
  var dark: Bool { weathering.dark }
  func tone(_ color: UInt32, _ material: CityVoxelMaterial) -> UInt32 { weathering.tone(color, material) }
  mutating func crackWall(_ span: Pavilion.RoofSpan, _ side: Bool, bottom: Int, seed: UInt32, relief: Int = 14) {
    guard let tier = weathering.ruin else { return }
    Ruins.wall(&stack, span: span.insetFace(side: side, by: inset), bottom: bottom, side: side, seed: seed, tier: tier, relief: relief) }
  mutating func boardedWindow(_ span: Pavilion.RoofSpan, _ side: Bool, _ x: Int, _ z: Int, _ w: Int, _ h: Int, sequence: Int, relief: Int = 10) -> Bool {
    guard dark || Float(sequence % 5) < 4 * Curve.ss(0.15, 0.35, weathering.decay) else { return false }
    Ruins.window(&stack, span: span.insetFace(side: side, by: inset), side: side, x: x, z: z, width: w, height: h, sequence: sequence, relief: relief)
    return true }
  func facade(_ span: Pavilion.RoofSpan, _ side: Bool, _ x: Int, out: Int = 0) -> VoxelSpan { span.voxelFace(side, x, out: out - inset) }
  mutating func casement(_ span: Pavilion.RoofSpan, _ side: Bool, _ x: Int, _ z: Int, _ w: Int, _ h: Int, _ glass: UInt32,
                        _ frame: UInt32, _ trim: UInt32, _ group: UInt16, rise: Int = 0) {
    let face = facade(span, side, x), transom = group == Mask.transom, pane = Voxels.Paint(tone(glass, .glass), .glass, lit && group != 0 ? (transom ? 210 : 165) : 0, group)
    let masonry = MasonryGrammar(stone: tone(trim, .stone), cap: tone(mix(trim, 0xfff0d7, 22), .stone)), wood = tone(frame, .wood), recess = max(1, 3 - inset)
    masonry.window(&stack, face, z, w, h, pane, wood, recess: recess, arch: rise, transom: transom)
    if !transom { face.lay(&stack, 0, z + h * 2 / 3, w, 2, recess + 2, .timber(wood)) } }
  // Concentric plinth, facade and cornice bands. Only the first band takes the ground occlusion.
  mutating func courses(_ s: Pavilion.RoofSpan, _ bands: (Int, Int, Int, UInt32)..., baseAO: UInt8 = 0) {
    for (i, (pad, z, h, pigment)) in bands.enumerated() { box(s.x + pad, s.y + pad, z, s.w - 2 * pad, s.d - 2 * pad, h, pigment, ao: i == 0 ? baseAO : 0) } }
  mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
            _ material: CityVoxelMaterial = .stone, emission: UInt8 = 0, group: UInt16 = 0, normal: XYZ? = nil, ao: UInt8 = 0) { guard w > 0, d > 0, h > 0 else { return }
    let paint = tone(color, material), glow: UInt8 = lit ? emission : 0
    stack.box(x, y, z, w, d, h, paint, material: material, emission: glow, emissionGroup: group, normal: normal, ao: ao) }
  mutating func fit(_ kit: VoxelKit, x: Int, y: Int, z: Int) { for p in kit { place(p, x: x, y: y, z: z) } }
  mutating func face(_ span: Pavilion.RoofSpan, _ side: Bool, _ u: Int, _ z: Int, _ width: Int, _ height: Int,
             out: Int = 0, depth: Int = 1, _ color: UInt32, _ material: CityVoxelMaterial = .stone, emission: UInt8 = 0, group: UInt16 = 0, ao: UInt8 = 0) {
    let wall = facade(span, side, u, out: out), paint = Voxels.Paint(tone(color, material), material, emission == 0 || !lit ? 0 : emission, group)
    wall.lay(&stack, 0, z, width, height, depth, paint, ao: ao) }
  mutating func strip(_ span: Pavilion.RoofSpan, _ alongX: Bool, _ u: Int, _ v: Int, _ z: Int,
            _ length: Int, _ breadth: Int, _ height: Int, _ color: UInt32, _ material: CityVoxelMaterial, normal: XYZ? = nil) { let p = span.course(alongX, u, v, length, breadth)
    box(p.x, p.y, z, p.w, p.d, height, color, material, normal: normal) }
  mutating func mortar(_ x: Int, _ y: Int, _ z: Int, _ width: Int, _ depth: Int, _ shade: UInt32) { box(x, y + depth, z, width, 1, 1, shade)
    box(x + width, y, z, 1, depth, 1, shade) } }
enum CityVoxelBuildings {
  static let texels = Scale.groundTexelsPerWorldUnit
  private static let slab = Scale.plotSlabHeightTexels
  static var foundationZ: CGFloat { Scale.world(slab) }
  private static let plinth = 14, doorLeafInset = 2, ink: UInt32 = 0x343443, timber: UInt32 = 0x684437, brass: UInt32 = 0xad7946, iron: UInt32 = 0x58616d, stone: UInt32 = 0x989387
  private static let paper: UInt32 = 0xeed9ad, crownHeadroom = 151
  static let courseHeight = Scale.storeyTexels
  static var maximumCourseRise: CGFloat { Scale.world(3 * courseHeight) }
  struct Activity { let state: SiteState.BuildingUse, heat: Int, owner: Bool
    var soot: UInt8 = 0, ruin: RuinTier? = nil, decay: Wear = 0, warning: Int = 0, isStalled = false, windowLight: CityWindowLight = .night, emission: RoomEmissionMask = .empty, breaches: [Breach] = [], remodel = false
    var integrity: Float = 1, embers: UInt8 = 0
    var intact: Bool { ruin == nil && decay < 0.10 && breaches.isEmpty } }
  enum ScaffoldFace: CaseIterable, Sendable { case front, right, back, left
    var alongX: Bool { self == .front || self == .back } }
  struct Design: Sendable { let district: CityDistrict, slot: Int, seed: UInt32, w, d, campusHeight: Int, facade: UInt32, variants: Int, scaffoldFace: ScaffoldFace, kickoffPallet: SIMD2<Int>?
    fileprivate let accretionLot: CGRect
    fileprivate(set) var course: UInt8 = 0
    var height: Int { campusHeight + Int(course) * courseHeight }
    init(plot: CityPlot, building: BuildingSpec, slot: Int, construction: Bool = true) { (district, self.slot) = (CityAtlasLayout.kind(for: plot.node), slot)
      let plotSeed = CityRandom.stringHash(plot.id)
      (seed, variants) = (plotSeed &+ UInt32(truncatingIfNeeded: slot) &* 0x9e37_79b9, (Int(plotSeed % 10) + slot * 3) % 10)
      (w, d, campusHeight) = (max(36, Scale.texels(building.bw)), max(36, Scale.texels(building.bd)), max(32, Scale.texels(min(building.h, CityRenderer.maxBuildingWorldHeight))))
      facade = CityVoxelCivic.hex(CalmCityStyle.pavilionBase(facade: building.facade))
      let scale = Scale.groundTexelsPerWorldUnit
      accretionLot = .init(x: -building.ox * scale, y: -building.oy * scale, width: plot.w * scale, height: plot.d * scale)
      scaffoldFace = construction ? Self.clearScaffoldFace(plot: plot, building: building) : .front
      kickoffPallet = !construction ? nil : scaffoldFace == .right ? Self.rightScaffoldPallet(plot: plot, building: building, width: w, depth: d) : SIMD2(w + 1, d - 9) }
    private static func rightScaffoldPallet(plot: CityPlot, building: BuildingSpec, width: Int, depth: Int) -> SIMD2<Int>? {
      let origin = Pavilion.origin(plot: plot, building: building), lot = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
      for point in [SIMD2(width + 18, depth - 31), SIMD2(width + 1, depth + 3), SIMD2(width + 1, -30), SIMD2(width - 16, -30), SIMD2(-16, depth - 30)] {
        let foot = CGRect(x: origin.x + Scale.world(point.x - 1), y: origin.y + Scale.world(point.y - 1), width: Scale.world(16), height: Scale.world(30))
        guard lot.contains(foot), !plot.buildings.contains(where: { neighbor in CGRect(x: plot.x + neighbor.ox, y: plot.y + neighbor.oy, width: neighbor.bw, height: neighbor.bd).intersects(foot)
        }) else { continue }
        return point }
      return nil }
    private static func clearScaffoldFace(plot: CityPlot, building: BuildingSpec) -> ScaffoldFace {
      let x = building.ox..<(building.ox + building.bw), y = building.oy..<(building.oy + building.bd), need = Scale.world(17)
      var best = ScaffoldFace.front, largest: CGFloat = -.infinity
      for face in ScaffoldFace.allCases {
        let positive = face == .front || face == .right, (range, across, boundary) = face.alongX ? (x, y, plot.d) : (y, x, plot.w), edge = positive ? across.upperBound : across.lowerBound
        var clearance = positive ? boundary - edge : edge
        for n in plot.buildings where n.ox != x.lowerBound || n.oy != y.lowerBound {
          let (along, across, span, depth) = face.alongX ? (n.ox, n.oy, n.bw, n.bd) : (n.oy, n.ox, n.bd, n.bw), far = across + depth
          guard along < range.upperBound, along + span > range.lowerBound else { continue }
          if positive ? far > edge : across < edge { clearance = min(clearance, positive ? across - edge : edge - far) } }
        if clearance >= need { return face }
        if clearance > largest { (best, largest) = (face, clearance) } }
      return best }
    private var winged: Bool { (variants == 4 || variants == 7) && w >= 146 && d >= 94 }
    var crossWing: Bool { winged && course < 3 }
    var masonry: Bool { district == .large || district == .metropolis }
    var gambrel: Bool { variants == 2 || variants == 9 }
    var mansard: Bool { variants == 3 || variants == 5 }
    var cupola: Bool { masonry && variants == 5 }
    var turret: Bool { masonry && variants == 8 }
    var clock: Bool { masonry && variants == 1 }
    var arcade: Bool { course < 3 && (variants == 1 || variants == 3 || variants == 8) && w >= 140 }
    var doorX: Int { winged ? w / 3 : w * (variants % 2 == 0 ? 44 : 56) / 100 }
    var arcadeRadius: Int { min(69, doorX - 8, w - doorX - 8) }
    static let entrySteps: [(margin: Int, lift: Int, depth: Int, rise: Int)] = [(7, 0, 16, 3), (5, 3, 11, 4), (4, 7, 7, 5)]
    static let arcadeOffset = 20, pillarWidth = 8, pillarDepth = 9, plinthWidth = 12, plinthDepth = 13
    func frontage(at base: CGPoint, finished: Bool = true, scaffold: Scaffold? = nil) -> [CityWorldBox] {
      func solid(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int) -> CityWorldBox {
        .init(x: base.x + Scale.world(x), y: base.y + Scale.world(y), w: Scale.world(w), d: Scale.world(d),
              z0: Scale.world(slab + z), z1: Scale.world(slab + z + h)) }
      var solids = finished ? Self.entrySteps.map { s in solid(doorX - doorW / 2 - s.margin, d, s.lift, doorW + 2 * s.margin, s.depth, s.rise) } : []
      if finished, arcade, scaffold?.design.scaffoldFace != .front {
        for i in 0...3 { let p = doorX - arcadeRadius + arcadeRadius * 2 * i / 3
          solids.append(solid(p - Self.plinthWidth / 2, d + Self.arcadeOffset - 2, 0, Self.plinthWidth, Self.plinthDepth, 6))
          solids.append(solid(p - Self.pillarWidth / 2, d + Self.arcadeOffset, 6, Self.pillarWidth, Self.pillarDepth, doorH + plinth - 14)) } }
      if let scaffold { for u in [scaffold.left, scaffold.middle, scaffold.right] {
        func post(_ u: Int, _ v: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int) {
          let r = scaffold.localRect(u, v, w, d)
          solids.append(solid(r.x, r.y, z, r.w, r.d, h)) }
        post(u - 2, scaffold.outer - 2, 0, 6, 6, scaffold.footingHeight)
        post(u, scaffold.outer, scaffold.footingHeight, 3, 3, scaffold.span)
        post(u, 0, scaffold.footingHeight, 3, 2, scaffold.span) } }
      return solids }
    var doorW: Int { min(46, max(Scale.minBuildingDoorWidthTexels + 2 * doorLeafInset, w * 27 / 100)) }
    static let doorProjection = 8
    var storefront: CityScale.ShopFront {
      .init(x: Scale.world(doorX), y: Scale.world(d + Self.doorProjection), z: Scale.world(slab + plinth + 1),
            width: doorW - 2 * doorLeafInset, height: Scale.doorLeafHeightTexels)
    }
    var doorH: Int { min(Scale.portalHeightLimit, max(Scale.minBuildingDoorHeightTexels, campusHeight * (district == .hamlet ? 43 : 30) / 100)) }
    var doorLamp: XYZ { .init(Float(doorX + doorW / 2 + 12), Float(d + 10), Float(slab + plinth + doorH - 10)) }
    var diodeX: Int { doorX - doorW / 2 - 8 }
    var diodeZ: Int { slab + plinth + doorH - 11 }
    var wing: RoofSpan { .init(x: 0, y: 0, w: w, d: d, z: slab + height, annexCourse: course) }
    fileprivate var framed: Bool { district == .hamlet || district == .town }
    var pitched: Bool { !masonry || variants != 0 }
    var ridgeAlongX: Bool { variants != 1 && variants != 6 && variants != 9 }
    func level(_ fraction: CGFloat) -> Int { Int((CGFloat(campusHeight) * fraction).rounded()) }
    func tier(inset: CGFloat, z: Int) -> RoofSpan { let amount = min((min(w, d) - 32) / 2, Scale.texels(inset)), shift = variants == 6 || variants == 9 ? amount * 2 / 3 : 0
      return .init(x: amount + shift, y: amount - shift, w: w - 2 * amount, d: d - 2 * amount, z: z, annexCourse: course) }
    func top(building: BuildingSpec) -> RoofSpan { tier(inset: building.tiers.last?.inset ?? 0, z: slab + height) }
    /// The stair head in the far corner of a flat roof; the rest of it is free to stand on.
    func monitor(on roof: RoofSpan) -> RoofSpan { RoofSpan(x: roof.x + 7, y: roof.y + 7, w: roof.w * 25 / 100, d: roof.d * 33 / 100, z: roof.z + 19) }
    func gableRidgeStep(run: Int, rise: Int, textured: Bool) -> Int {
      let brokenPitch = textured && gambrel, rowSize = textured && !brokenPitch ? 7 : 5, pitchStep = max(1, rise * rowSize / max(1, run / 2))
      return brokenPitch ? max(1, pitchStep / 3) : pitchStep }
    func roofPeak(on roof: RoofSpan) -> Texel { if !pitched { let monitor = monitor(on: roof)
        return .init(roof.x + roof.w / 6 + roof.w * 47 / 200, roof.y + roof.d / 5 + monitor.d / 2, monitor.z + 15 + gableRidgeStep(run: monitor.d, rise: 15, textured: false) + 6) }
      let rise = rise(of: roof), depth = crossWing ? roof.rearDepth : roof.d, alongX = crossWing || ridgeAlongX
      let trim = mansard ? 9 : gableRidgeStep(run: alongX ? depth : roof.w, rise: rise, textured: true) + 6
      return .init(roof.x + roof.w / 2, roof.y + depth / 2, roof.z + rise + trim) }
    func rise(of roof: RoofSpan) -> Int { guard pitched else { return 12 }
      if mansard || gambrel || clock { return min(60, max(24, min(roof.w, roof.d) * 39 / 100)) }
      let span = ridgeAlongX ? roof.d : roof.w
      return max(15, min(60, span * style.pitch / 100)) }
    private var style: (pitch: Int, rhythm: Int, coolers: Int) { switch district {
      case .hamlet: (variants % 2 == 0 ? 33 : 26, 52, 0); case .town: (28, 52, 0)
      case .mid: (23, 57, 1); case .large: (18, 61, 1)
      case .metropolis: (21, 49, 2); case .civic: (21, 49, 0) } }
    fileprivate func surface(_ roof: RoofSpan, _ p: Texel) -> Int { roof.z + roofSlope(atX: p.x, y: p.y, on: roof) }
    var coolerCount: Int { style.coolers }
    func cooler(on roof: RoofSpan, index: Int) -> Texel {
      let (u, v) = !pitched ? (66 + index * 17, 13) : crossWing ? (74 + index * 17, 49) : ridgeAlongX ? (53 + index * 23, 77) : (75, 48 + index * 24), x = roof.x + roof.w * u / 100, y = roof.y + roof.d * v / 100
      return .init(x, y, roof.z + roofSlope(atX: x, y: y, on: roof) - 3) }
    func roofSlope(atX x: Int, y: Int, on roof: RoofSpan) -> Int { guard pitched else { return 7 }
      let u = x - roof.x, v = y - roof.y, peak = rise(of: roof)
      if crossWing { let rear = profile(v, run: roof.rearDepth, peak: peak), front = v >= roof.rearDepth / 2 ? profile(u, run: roof.frontWidth, peak: peak) : 0
        return max(rear, front) + 7 }
      if mansard { let edge = min(u, roof.w - u, v, roof.d - v)
        return profile(edge, run: min(roof.w, roof.d), peak: peak) + 7 }
      return profile(ridgeAlongX ? v : u, run: ridgeAlongX ? roof.d : roof.w, peak: peak) + 7 }
    func profile(_ cross: Int, run: Int, peak: Int) -> Int { let distance = max(0, min(cross, run - cross)), half = max(1, run / 2)
      guard gambrel || mansard else { return distance * peak / half }
      let knee = max(1, half / 3), shoulder = peak * 3 / 4
      if distance <= knee { return shoulder * distance / knee }
      return shoulder + (peak - shoulder) * (distance - knee) / max(1, half - knee) }
    func chimney(on roof: RoofSpan) -> Texel {
      if !pitched { return .init(roof.x + roof.w * 38 / 100, roof.y + roof.d * 13 / 100, roof.z + rise(of: roof) + (district == .hamlet ? 23 : 28)) }
      let x = roof.x + roof.w * (cupola ? 19 : ridgeAlongX ? 28 : 48) / 100, y = roof.y + (crossWing ? roof.rearDepth / 2 : roof.d * (ridgeAlongX ? 50 : 25) / 100)
      return .init(x, y, roof.z + rise(of: roof) + (district == .hamlet ? 23 : 28)) }
    func maximumZ(on roof: RoofSpan, fixtures: [RoofFixture], era: SiteState.Era = .idle) -> Int {
      let mast = fixtures.contains { if case .antennaMast = $0 { true } else { false } }, peak = roof.z + rise(of: roof)
      var top = peak + (mast || district == .metropolis ? 89 : cupola || turret ? 81 : 45)
      if era >= .campus { top = max(top, peak + 60) }
      if era >= .thriving { top = max(top, crown(on: roof).top + 2) }
      if era == .citadel { top = max(top, spireTop(on: roof) + 2) }
      return top }
    struct Crown: Sendable { let x, y, foot, top: Int, tower: Bool }
    func towerRadius(on roof: RoofSpan) -> Int { min(cupola ? 18 : 25, min(roof.w, roof.d) / 5) }
    func crown(on roof: RoofSpan) -> Crown { if cupola || turret { let r = towerRadius(on: roof), top = roof.z + rise(of: roof) + 75
        return .init(x: roof.x + (cupola ? roof.w * 40 / 100 : r), y: roof.y + (cupola ? roof.d / 2 : roof.d - r), foot: top, top: top, tower: true) }
      let (dx, dy): (Int, Int) = if !pitched { (max(16, roof.w * 9 / 100), roof.d * 86 / 100) } else if crossWing { (roof.frontWidth / 2, roof.d * 84 / 100) }
        else if mansard { ridgeAlongX ? (roof.w * 44 / 100, roof.d / 2) : (roof.w / 2, roof.d * 78 / 100) }
        else { ridgeAlongX ? (max(16, roof.w * 13 / 100), roof.d / 2) : (roof.w / 2, roof.d * 82 / 100) }
      let x = roof.x + dx, y = roof.y + dy, foot = roof.z + roofSlope(atX: x, y: y, on: roof) - 4
      return .init(x: x, y: y, foot: foot, top: foot + 46, tower: false) }
    func mastPoint(on roof: RoofSpan) -> (x: Int, y: Int) { !pitched ? (roof.x + roof.w * 52 / 100, roof.y + roof.d * 12 / 100) : (roof.x + roof.w * (ridgeAlongX ? 79 : 50) / 100, roof.y + (crossWing ? roof.rearDepth / 2 : roof.d * (ridgeAlongX ? 50 : 76) / 100)) }
    func spireTop(on roof: RoofSpan, crown mounted: Crown? = nil) -> Int { let base = (mounted ?? crown(on: roof)).top, available = slab + height + crownHeadroom - 2 - base
      return base + max(18, min(64, available)) }
    func ownerLamp(on roof: RoofSpan) -> Texel {
      let fraction = !pitched ? 92 : cupola ? 65 : ridgeAlongX ? 59 : 50, x = roof.x + roof.w * fraction / 100, y = roof.y + (crossWing ? roof.rearDepth / 2 : roof.d / 2)
      return .init(x, y, roof.z + rise(of: roof) + 28) }
    func bayCount(_ width: Int, base: Bool) -> Int { min(6, max(base ? 2 : 1, (width + (variants % 2) * 16) / style.rhythm)) }
    func rowLayout(_ h: Int, ground: Bool) -> Rows { let count = min(5, max(1, (h + 19) / (district == .metropolis ? 59 : 68))), bay = max(1, h / count)
      return .init(count: count, bay: bay, head: min(42, max(12, bay * (ground ? 52 : 62) / 100))) } }
  struct RoofSpan: Equatable, Sendable { let x, y, w, d, z: Int
    var annexCourse: UInt8 = 0
    var frontWidth: Int { w * 65 / 100 }
    var rearDepth: Int { d * (63 + Int(annexCourse) * 37 / 3) / 100 }
    var footprint: CGRect { .init(x: x, y: y, width: w, height: d) }
    fileprivate var rear: Self { .init(x: x, y: y, w: w, d: rearDepth, z: z) }
    fileprivate func front(from start: Int) -> Self { .init(x: x, y: y + start, w: frontWidth, d: d - start, z: z) }
    fileprivate func returnWing(top: Int) -> Self { .init(x: x + frontWidth, y: y, w: w - frontWidth, d: rearDepth, z: top) }
    func course(_ alongX: Bool, _ u: Int, _ v: Int, _ l: Int, _ b: Int) -> (x: Int, y: Int, w: Int, d: Int) { alongX ? (x + u, y + v, l, b) : (x + v, y + u, b, l) }
    func facade(_ side: Bool, along: Int, out: Int, width: Int, depth: Int) -> (x: Int, y: Int, w: Int, d: Int) { voxelFace(side, along, out: out).rect(0, width: width, depth: depth) }
    func point(_ side: Bool, _ u: Int, _ z: Int, out: Int) -> Texel { side ? SIMD3(x + w + out, y + u, z) : SIMD3(x + u, y + d + out, z) }
    func voxelFace(_ side: Bool, _ u: Int, out: Int = 0) -> VoxelSpan { VoxelSpan(!side, (side ? y : x) + u, (side ? maxX : maxY) + out) }
    func along(_ p: Texel, side: Bool) -> Int { side ? p.y - y : p.x - x }
    func wall(_ side: Bool, start: Int) -> Self { side ? Self(x: x, y: y + start, w: w, d: d - start, z: z) : self }
    var maxX: Int { x + w }
    var maxY: Int { y + d }
    func insetFace(side: Bool, by inset: Int) -> Self {
      Self(x: x, y: y, w: w - (side ? inset : 0), d: d - (side ? 0 : inset), z: z, annexCourse: annexCourse) } }
  struct Rows: Sendable { let count, bay, head: Int
    func center(_ row: Int) -> Int { bay * row + bay * 54 / 100 } }
  // The count pass and the painter must visit exactly the same wings, door bays and corners.
  struct Masonry: Sendable {
    struct Hall: Sendable { let shape: HallShape, front, side: Range<Int>
      var span: RoofSpan { shape.span }
      var bottom: Int { shape.bottom } }
    struct FloorPlan: Sendable { let span: RoofSpan, bottom: Int, halls: [Hall] }
    let design: Design, height: Int, complete: Bool, tiers: [FloorPlan], inventory: MasonryInventory, tierKey: String
    // A tier has one continuous hall, an L-shaped pair, or an arcade with an upper hall.
    fileprivate static func walk(_ design: Design, _ building: BuildingSpec, _ height: Int, _ visit: (RoofSpan, HallShape, HallShape?) -> Void) {
      let campus = max(1, building.tiers.count)
      for i in 0..<(campus + Int(design.course)) {
        let added = max(0, i + 1 - campus), tier = building.tiers.isEmpty ? nil : building.tiers[min(i, campus - 1)]
        let top = added == 0 ? design.level(tier?.f1 ?? 1) : design.campusHeight + added * courseHeight
        guard top <= height else { break }
        let base = slab + (added == 0 ? max(plinth, design.level(tier?.f0 ?? 0)) : top - courseHeight)
        let span = design.tier(inset: tier?.inset ?? 0, z: slab + top)
        func hall(_ s: RoofSpan, _ start: Int = 0, deck: Int? = nil) -> HallShape { .init(span: s, bottom: deck ?? base, index: deck == nil ? i : i + 1, sideStart: start, design: design) }
        if design.crossWing { visit(span, hall(span.front(from: 0), span.rearDepth), hall(span.returnWing(top: span.z))) } else if design.arcade && i == 0 && span.z - base >= 86 {
          let deck = base + min(78, (span.z - base) * 2 / 3)
          let recess = 31 * (3 - Int(design.course)) / 3
          visit(span, hall(.init(x: span.x, y: span.y, w: span.w - recess, d: span.d, z: deck)), hall(span, deck: deck)) } else { visit(span, hall(span), nil) } } }
    struct Bays: Sendable { let length, count, width: Int
      init(_ length: Int, design: Design, ground: Bool) { (self.length, count) = (length, design.bayCount(length, base: ground && length >= 78))
        width = min(42, max(9, length / count * (design.masonry ? 61 : 54) / 100)) }
      func center(_ bay: Int) -> Int { length * (2 * bay + 1) / (2 * count) } }
    struct HallShape: Sendable { let span: RoofSpan, bottom, index, sideStart: Int, rows: Rows, front, side: Bays
      var habitable: Bool { span.z - bottom > 3 }
      init(span: RoofSpan, bottom: Int, index: Int, sideStart: Int, design: Design) { (self.span, self.bottom, self.index, self.sideStart) = (span, bottom, index, sideStart)
        let ground = index == 0
        (rows, front, side) = (design.rowLayout(span.z - bottom, ground: ground), .init(span.w, design: design, ground: ground), .init(span.d - sideStart, design: design, ground: ground)) }
      func wall(_ right: Bool) -> (RoofSpan, Bays) { (span.wall(right, start: sideStart), right ? side : front) }
      func excludes(_ bay: Int, design: Design) -> Bool { index == 0 && abs(span.x + front.center(bay) - design.doorX) < (design.doorW + front.width) / 2 + 2 }
      func capacity(_ design: Design) -> Int { guard habitable else { return 0 }
        let rooms = rows.count * (front.count + side.count - 1)
        return index != 0 ? rooms : (0..<(front.count - 1)).reduce(rooms) { excludes($1, design: design) ? $0 - 1 : $0 } } }
    static func completedRoomCount(design: Design, building: BuildingSpec) -> Int { var count = 0
      walk(design, building, design.height) { _, a, b in count += a.capacity(design) + (b?.capacity(design) ?? 0) }
      return count }
    init(design: Design, building: BuildingSpec, height: Int, complete: Bool) { (self.design, self.height, self.complete) = (design, height, complete)
      var tiers = [FloorPlan](), inventory = MasonryInventory(), mass = 0
      func hall(_ shape: HallShape) -> Hall {
        func openings(_ side: Bool) -> Range<Int> { let first = inventory.openings.count, rows = shape.rows, (span, grid) = shape.wall(side)
          guard shape.habitable else { return first..<first }
          for row in 0..<rows.count { let z = shape.bottom + rows.center(row)
            for bay in 0..<grid.count where side || row != 0 || !shape.excludes(bay, design: design) { inventory.add(mass: mass, floor: z, side: side, distanceFromCorner: grid.count - 1 - bay,
                      position: span.point(side, grid.center(bay), z, out: 3), width: grid.width, height: rows.head) } }
          return first..<inventory.openings.count }
        defer { mass += 1 }
        return .init(shape: shape, front: openings(false), side: openings(true)) }
      Self.walk(design, building, height) { span, a, b in tiers.append(.init(span: span, bottom: a.bottom, halls: b.map { [hall(a), hall($0)] } ?? [hall(a)])) }
      (self.tiers, self.inventory) = (tiers, inventory)
      tierKey = tiers.map { "\($0.span.x),\($0.span.y),\($0.span.w),\($0.span.d),\($0.bottom),\($0.span.z)" }.joined(separator: ";") } }
  static func plan(for plot: CityPlot, building: BuildingSpec, slot: Int, condition: BuildingPlan.Condition,
                   era: SiteState.Era, host: Bool, previous: BuildingPlan? = nil) -> BuildingPlan {
    let id = BuildingID(plotID: plot.id, slot: slot), previous = previous.flatMap { $0.id == id ? $0 : nil }
    var design = previous?.pavilion?.design ?? Design(plot: plot, building: building, slot: slot)
    design.course = condition.course
    // Only a physical rebuild has a construction course. Scheduler progress
    // changes the activity of an installed building, never its presence.
    let complete = condition.progress == nil
    let height = condition.progress.map { (design.height * max(1, Int($0)) + 4) / 8 } ?? design.height
    let assigned = condition.progress != nil ? SiteState.BuildingUse.building : SiteState.buildingUse(plot, slot: condition.remodel ? nil : slot)
    let ruin = condition.tier(slot), decay = condition.decay
    let look = BuildingPlan.Look(state: assigned, ruin: ruin, decay: decay, remodel: condition.remodel)
    let painted: SiteState.BuildingUse = ruin.map { $0.dark ? .drained : .free } ?? (decay < 0.10 ? assigned : .free)
    let activity = Activity(state: painted, heat: 0, owner: false, ruin: ruin, decay: decay, remodel: look.remodel)
    let era = complete && activity.intact ? (host ? era : era == .kickoff ? .idle : min(era, .campus)) : .idle
    let host = complete && activity.intact && host
    let base = origin(plot: plot, building: building), datum = CityWorldAnchor(x: base.x, y: base.y, z: 0)
    let footprint = CGRect(x: base.x, y: base.y, width: Scale.world(design.w), height: Scale.world(design.d))
    let reuseMasonry = previous?.pavilion?.design.course == design.course && previous?.pavilion?.height == height && previous?.pavilion?.complete == complete
    let masonry = reuseMasonry ? previous!.pavilion! : Masonry(design: design, building: building, height: height, complete: complete)
    let form: BuildingPlan.Form, solids: [CityWorldBox], layout: RoofLayout?
    if let damaged = condition.damagedMass(footprint, z: foundationZ, bottom: slab,
      height: condition.collapsed.contains(slot) ? min(height, Scale.texels(1.3)) : height,
      entrance: base.x + Scale.world(design.doorX), tier: ruin) {
      (form, solids, layout) = (damaged.form, damaged.solids, nil)
    } else if let previous, reuseMasonry, previous.look.matchesGeometry(of: look), previous.era == era,
              previous.telemetryRoof == host, !previous.solids.isEmpty, { if case .shell = previous.form { return false }; return true }() {
      (form, solids, layout) = (previous.form, previous.solids, previous.roof)
    } else {
      layout = complete ? roofLayout(design: design, building: building, activity: activity, era: era, telemetry: host) : nil
      let top = stack(design: design, building: building, activity: activity, height: height, complete: complete, era: era, layout: layout, masonry: masonry).worldBox(at: base)
      let staging = activity.intact ? scaffold(for: design, state: assigned, height: height, complete: complete, era: era, remodel: look.remodel) : nil
      let drawn = Scale.texels(top.maxZ - foundationZ)
      (form, solids) = (staging != nil ? .scaffold(drawn) : .intact(drawn),
                        [footprint.cityBox(foundationZ, top.maxZ)] + design.frontage(at: base, finished: complete && activity.intact, scaffold: staging)) }
    let bounds = BuildingPlan.envelope(solids) ?? footprint.cityBox(foundationZ, foundationZ)
    if reuseMasonry, var previous {
      previous.update(form: form, bounds: bounds, solids: solids, look: look, era: era, roof: layout, telemetryRoof: host)
      return previous }
    let roof = complete ? design.top(building: building) : stalledRoof(design, building: building, height: height), crest = complete ? design.roofPeak(on: roof)
      : SIMD3(roof.x + roof.w / 2, roof.y + roof.d / 2, roof.z + (design.pitched ? min(12, design.rise(of: roof)) : 5))
    return .init(id: id, inventory: masonry.inventory, origin: datum,
                 roofSockets: [.init(anchor: datum.offset(texels: crest))], physicalBounds: bounds, pavilion: masonry,
                 form: form, solids: solids, look: look, era: era, roof: layout, telemetryRoof: host) }
  static func origin(plot: CityPlot, building: BuildingSpec) -> CGPoint { .init(x: plot.x + building.ox, y: plot.y + building.oy) }
  struct RoofLayout: Sendable {
    enum Kind: Equatable, Sendable { case monitor, tower, crown, chimney, cooler, smokestack, radar, ownerLamp, pennant, beacon
      case mast(Int), dormer(RoofSpan, Int), crossGable(RoofSpan) }
    struct Mount: Sendable { let kind: Kind, footprint: CGRect, point: Texel }
    fileprivate(set) var mounts: [Mount] = []
    fileprivate(set) var crown: Design.Crown?
    func point(for kind: Kind) -> Texel? { mounts.first { $0.kind == kind }?.point }
    @discardableResult fileprivate mutating func reserve(_ kind: Kind, _ p: Texel, _ extent: CGRect) -> Bool { let footprint = extent.offsetBy(dx: CGFloat(p.x), dy: CGFloat(p.y))
      guard clear(footprint) else { return false }
      mounts.append(.init(kind: kind, footprint: footprint, point: p))
      return true }
    fileprivate func clear(_ f: CGRect) -> Bool { !mounts.contains { m in let r = m.footprint
        return f.minX <= r.maxX && f.maxX >= r.minX && f.minY <= r.maxY && f.maxY >= r.minY } }
    fileprivate func nearest(_ target: SIMD2<Int>, _ envelope: CGRect, _ support: CGRect, _ roof: RoofSpan, _ wing: Bool) -> SIMD2<Int>? { var best: SIMD2<Int>?, distance = Int.max
      func consider(_ p: SIMD2<Int>) -> Bool { let dx = p.x - target.x, dy = p.y - target.y, d = dx * dx + dy * dy
        guard d < distance else { return true }
        guard clear(envelope.offsetBy(dx: CGFloat(p.x), dy: CGFloat(p.y))) else { return false }
        (best, distance) = (p, d)
        return true }
      // Preserve search order: clamped target, then each reserved edge on X crossed with each edge on Y.
      for i in 0..<(wing ? 2 : 1) where distance > 0 { let s = !wing ? roof : i == 0 ? roof.rear : roof.front(from: 0)
        let lo = SIMD2(s.x + 5 - Int(support.minX), s.y + 5 - Int(support.minY)), hi = SIMD2(s.x + s.w - 5 - Int(support.maxX), s.y + s.d - 5 - Int(support.maxY))
        guard lo.x <= hi.x, lo.y <= hi.y else { continue }
        let pick = SIMD2(min(max(target.x, lo.x), hi.x), min(max(target.y, lo.y), hi.y))
        if consider(pick) { continue }
        var xs = [pick.x], ys = [pick.y]
        for m in mounts { let r = m.footprint
          for a in [Int(r.minX - envelope.maxX) - 1, Int(r.maxX - envelope.minX) + 1] where (lo.x...hi.x).contains(a) { xs.append(a) }
          for b in [Int(r.minY - envelope.maxY) - 1, Int(r.maxY - envelope.minY) + 1] where (lo.y...hi.y).contains(b) { ys.append(b) } }
        for a in xs { for b in ys { _ = consider(.init(a, b)) } } }
      return best } }
  static func roofLayout(design: Design, building: BuildingSpec, activity: Activity, era: SiteState.Era, telemetry: Bool) -> RoofLayout {
    let roof = design.top(building: building), rise = design.rise(of: roof)
    let dressed = era >= .settling && activity.ruin == nil && activity.state != .unknown && activity.state != .building, crowned = dressed && era >= .thriving
    var layout = RoofLayout()
    func footprint(_ x: Int, _ y: Int) -> CGRect { .init(x: -x, y: -y, width: 2 * x, height: 2 * y) }
    func spanMount(_ kind: RoofLayout.Kind, _ s: RoofSpan, _ margin: CGFloat) -> Bool {
      layout.reserve(kind, .init(s.x, s.y, s.z), CGRect(x: 0, y: 0, width: s.w, height: s.d).insetBy(dx: -margin, dy: -margin)) }
    func mount(_ kind: RoofLayout.Kind, _ target: SIMD2<Int>, _ extent: CGRect, support: CGRect? = nil, zBias: Int = 0, absoluteZ: Int? = nil) {
      guard let p = layout.nearest(target, extent, support ?? extent, roof, design.crossWing) else { return }
      let z = absoluteZ ?? (roof.z + design.roofSlope(atX: p.x, y: p.y, on: roof) + zBias)
      layout.reserve(kind, .init(p.x, p.y, z), extent) }
    let crown = design.crown(on: roof), peak = SIMD3(crown.x, crown.y, crown.foot)
    if crown.tower { let radius = design.towerRadius(on: roof) + 8
      layout.reserve(.tower, peak, footprint(radius, radius)) } else if !design.pitched { _ = spanMount(.monitor, design.monitor(on: roof), 8) }
    if crowned { if crown.tower { layout.crown = crown } else { let extent = footprint(11, 11)
        if !layout.reserve(.crown, peak, extent) { mount(.crown, .init(peak.x, peak.y), extent, zBias: -4) }
        if let p = layout.point(for: .crown) { layout.crown = .init(x: p.x, y: p.y, foot: p.z, top: p.z + 46, tower: false) } } }
    func secondaryRoof(crossGable: Bool, offset: Int) {
      let alongX = design.ridgeAlongX, (along, cross) = alongX ? (roof.w, roof.d) : (roof.d, roof.w), width = crossGable ? min(56, max(26, along * 34 / 100)) : min(35, along / 4)
      let (start, run, z) = crossGable ? (cross / 2, cross - cross / 2, roof.z) : (cross * 67 / 100, cross * 24 / 100, roof.z + rise / (design.mansard || design.gambrel ? 2 : 3) + 28)
      for bay in [offset, offset < 50 ? 69 : 29, 50, 85, 16] {
        let center = min(along - width / 2 - 4, max(width / 2 + 4, along * bay / 100)), r = roof.course(alongX, center - width / 2, start, width, run)
        let s = RoofSpan(x: r.x, y: r.y, w: r.w, d: r.d, z: z)
        if spanMount(crossGable ? .crossGable(s) : .dormer(s, 609 + offset), s, crossGable ? 9 : 8) { return } } }
    if design.pitched && !design.crossWing { let shortSide = min(roof.w, roof.d), primary = design.turret ? 44 : 27, crossGabled = crowned && !design.mansard
      if crossGabled { secondaryRoof(crossGable: true, offset: primary) }
      if shortSide > 82 && (design.district != .hamlet || design.variants.isMultiple(of: 2)) { if !crossGabled { secondaryRoof(crossGable: false, offset: primary) }
        if (!design.masonry && shortSide > 142 && (design.gambrel || design.mansard)) || (crowned && design.mansard && shortSide > 100) { secondaryRoof(crossGable: false, offset: 73) } } }
    let vent = design.chimney(on: roof)
    mount(.chimney, .init(vent.x, vent.y), footprint(10, 10), absoluteZ: vent.z)
    // Reserve even idle sockets: telemetry changes cannot move already baked roof equipment.
    if telemetry { func shoulder(_ x: Int, _ y: Int) -> SIMD2<Int> { .init(roof.x + (design.crossWing ? roof.frontWidth : roof.w) * x / 100, roof.y + roof.d * y / 100) }
      mount(.pennant, shoulder(67, 84), CGRect(x: -6, y: -10, width: 48, height: 24), support: CGRect(x: -6, y: -5, width: 33, height: 10))
      mount(.beacon, shoulder(76, 23), footprint(9, 9)) }
    let lamp = design.ownerLamp(on: roof)
    mount(.ownerLamp, .init(lamp.x, lamp.y), footprint(12, 12), absoluteZ: lamp.z)
    func fixtureMount(_ kind: RoofLayout.Kind, _ dx: CGFloat, _ dy: CGFloat, _ rx: Int, _ ry: Int) {
      mount(kind, SIMD2(roof.x + roof.w / 2 + Scale.texels(dx), roof.y + roof.d / 2 + Scale.texels(dy)), footprint(rx, ry), zBias: -3) }
    var mastHeight: Int?
    for fixture in building.fixtures { switch fixture {
      case let .antennaMast(height): mastHeight = min(82, max(38, Scale.texels(height)))
      case let .acUnit(x, y): fixtureMount(.cooler, x, y, 11, 10)
      case let .smokestack(x, y): fixtureMount(.smokestack, x, y, 10, 10)
      case let .radarDish(x, y): fixtureMount(.radar, x, y, 17, 17) } }
    if mastHeight == nil { mastHeight = design.district == .metropolis ? 49 + design.variants % 6 * 4 : dressed && era == .campus ? 40 + design.variants % 4 * 3 : nil }
    if let mastHeight { let p = design.mastPoint(on: roof)
      mount(.mast(mastHeight), .init(p.x, p.y), footprint(15, 8), zBias: -2) }
    let count = design.coolerCount, campusCooler = dressed && era >= .campus && count < 2
    for index in 0..<(count + (campusCooler ? 1 : 0)) { let p = design.cooler(on: roof, index: index)
      mount(.cooler, .init(p.x, p.y), footprint(11, 10), zBias: -3) }
    return layout }
  struct Skybridge {
    static let halfWidth = 26, overhang = 5, corniceDrop = 4, clearance = 18
    private static let roofBase = 39, roofCourses = 6, courseRise = 3
    static let ridge = roofBase + roofCourses * courseRise
    let start, end: CityWorldAnchor, alongX: Bool
    // Use a segmental arch under low galleries, retaining the truck envelope below the spring.
    private static func vaultDepth(_ z: CGFloat) -> Int { min(94, Scale.texels(z - Scale.Vehicle.serviceTruck.height) - 2) }
    var drop: Int { Self.vaultDepth(start.z) }
    var length: CGFloat { alongX ? end.x - start.x : end.y - start.y }
    var run: Int { Int((length * texels - 1e-8).rounded(.up)) }
    private static var margin: CGFloat { Scale.world(halfWidth + overhang) }
    var bounds: CityWorldBox { let r = Self.margin
      return .init(minX: start.x - (alongX ? 0 : r), maxX: end.x + (alongX ? 0 : r), minY: start.y - (alongX ? r : 0), maxY: end.y + (alongX ? r : 0),
                   minZ: start.z - Scale.world(drop), maxZ: start.z + Scale.world(Self.ridge)) }
    func foot(_ t: CGFloat, lane: Int = 0, height: Int = 0) -> CityWorldAnchor { let a = t * length, b = Scale.world(lane)
      return .init(x: start.x + (alongX ? a : b), y: start.y + (alongX ? b : a), z: start.z + Scale.world(height)) }
    func section(_ i: Int, of n: Int) -> Self {
      func cut(_ k: Int) -> CityWorldAnchor { k == n ? end : foot(Scale.world(run * k / n) / length) }
      return Self(start: cut(i), end: cut(i + 1), alongX: alongX) }
    struct Dock { let box: CityWorldBox, eave: CGFloat
      var design: Design? = nil, tiers: [Tier] = []
      func clearTop(_ top: CGFloat) -> CGFloat {
        guard let design, let tier = tiers.first(where: { Scale.world(design.level($0.f1) + slab) >= top - Scale.world(ridge) }) else { return top }
        return min(top, Scale.world(design.level(tier.f1) + slab - corniceDrop - clearance)) }
      func wall(_ z: CGFloat, _ alongX: Bool, _ positive: Bool) -> CGRect {
        guard let d = design else { return box.footprint }
        let tier = tiers.first { Scale.world(d.level($0.f1) + slab) >= z }
        let s = d.tier(inset: tier?.inset ?? (d.course > 0 ? tiers.last?.inset ?? 0 : 0), z: 0)
        let wing = d.crossWing && positive
        return CGRect(x: box.minX + Scale.world(s.x), y: box.minY + Scale.world(s.y), width: Scale.world(wing && !alongX ? s.frontWidth : s.w),
                      height: Scale.world(wing && alongX ? s.rearDepth : s.d)) } }
    static func route(from sources: [Dock], to targets: [Dock], past blocks: [CityWorldBox]) -> Self? {
      var best: Self?, score = CGFloat.infinity
      for a in sources { for b in targets { let eave = min(a.eave, b.eave)
        // Allow a full storey of visible wall behind a pitched roof's foreground overhang.
        let reveal: CGFloat = a.design != nil && b.design != nil && eave >= 9 ? 2.5 : 0
        var topZ = eave - Scale.world(clearance) - reveal
        // A taller pavilion can land on a setback storey; keep its terrace cornice clear too.
        while true { let next = min(a.clearTop(topZ), b.clearTop(topZ))
          if next == topZ { break }
          topZ = next }
        let z = topZ - Scale.world(ridge), depth = vaultDepth(z)
        guard depth >= 28, z - Scale.world(depth) > max(a.box.minZ, b.box.minZ) else { continue }
        for axis in [true, false] {
          func u(_ r: CGRect) -> CGFloat { axis ? r.minX : r.minY }
          func v(_ r: CGRect) -> CGFloat { axis ? r.minY : r.minX }
          func far(_ r: CGRect) -> CGFloat { axis ? r.maxX : r.maxY }
          func edge(_ r: CGRect) -> CGFloat { axis ? r.maxY : r.maxX }
          let (near, farDock) = u(a.box.footprint) < u(b.box.footprint) ? (a, b) : (b, a)
          let l = near.wall(topZ, axis, true), r = farDock.wall(topZ, axis, false), start = far(l), end = u(r)
          // A suspended gallery crosses a street, not a district. Never fly over a third roof.
          guard end - start >= Scale.world(44), end - start <= 36, end - start < score else { continue }
          var left = max(v(l), v(r)) + margin
          let right = min(edge(l), edge(r)) - margin, pad = margin + 0.4
          // Clip the shared facade interval by every roof intersecting the full corridor, including the eaves.
          while left <= right { var limit = right, next = left
            for block in blocks where block != a.box && block != b.box { let rect = block.footprint
              guard far(rect) + 0.4 > start, u(rect) - 0.4 < end, edge(rect) + pad > left else { continue }
              if v(rect) - pad <= left { next = max(next, edge(rect) + pad) } else { limit = min(limit, v(rect) - pad) } }
            if next > left { left = next; continue }
            // Among clear corridors prefer the one whose soffit is visible past the foreground roofs.
            for c in [limit, (left + limit) / 2] {
              func dock(_ t: CGFloat) -> CityWorldAnchor { .init(x: axis ? t : c, y: axis ? c : t, z: z) }
              let candidate = Self(start: dock(start), end: dock(end), alongX: axis)
              var cost = end - start
              for i in 1...4 { let p = candidate.foot(CGFloat(i) / 5, lane: halfWidth, height: -20)
                for block in blocks where block.maxZ > p.z && block != a.box && block != b.box {
                  let ray = max(0, block.minX - p.x, block.minY - p.y)
                  if ray < min(block.maxX - p.x, block.maxY - p.y, (block.maxZ - p.z) * IsoProjection.raySlope) {
                    cost += 6; break } } }
              if cost < score { (score, best) = (cost, candidate) } }
            break } } } }
      return best }
    // Draw at the same section anchor as the gallery's front fittings.
    func conduitTray(syncBucket: Int) -> Voxels { .sculpt { s in
      guard syncBucket > 0, run > 0 else { return }
      let tray = VoxelSpan(alongX, 0, Self.halfWidth + 2)
      tray.lay(&s, 0, Self.roofBase - 9, run, 2, 4, .metal(0x2B3A4A))
      for u in stride(from: 4, to: run, by: 10) {
        tray.lay(&s, u, Self.roofBase - 7, 1, 1, 2, .glass(0x8BE04E, 70), out: 2) }
      for u in stride(from: 7, to: run, by: 36) {
        tray.lay(&s, u, Self.roofBase - 7, 2, 3, 2, .metal(0x8B9BA3)) }
    } }
    func stack(front: Bool, light: CityWindowLight) -> Voxels { .sculpt { s in
      let half = Self.halfWidth, n = max(1, (run + 178) / 356), stone = MasonryGrammar(stone: 0xBA9979, cap: 0xFCE0AC)
      let deck = VoxelSpan(alongX, 0, -half), face = VoxelSpan(alongX, 0, front ? half - 7 : -half + 7, back: !front)
      let pane = Voxels.Paint.glass(light.color(reflective: 0xc49a69, warm: 0xffbc6a), light.emission(190))
      if front {
        deck.lay(&s, 0, Self.roofBase - 4, run, 4, 2 * half + 8, .stone(stone.cap), out: -4)
        for i in 0..<Self.roofCourses { let edge = i * 5 - Self.overhang, tint: UInt32 = i == Self.roofCourses - 1 ? 0x947452 : i & 1 == 0 ? 0x405267 : 0x526476
          deck.lay(&s, 0, Self.roofBase + Self.courseRise * i, run, Self.courseRise, 2 * (half - edge), .init(tint, .slate), out: edge) }
      } else {
        deck.lay(&s, 0, -9, run, 5, 2 * half + 4, .stone(0x746865), out: -2)
        deck.lay(&s, 0, -4, run, 4, 2 * half, .stone(stone.cap)) }
      for i in 0..<n { let x = run * i / n, width = run * (i + 1) / n - x, bays = max(1, width / 42)
        if !front { let vault = VoxelSpan(alongX, 0, 1 - half)
          MasonryGrammar(stone: 0x675852, cap: 0x917664).arch(&s, vault, x, -drop, width, drop - 24, 8, 2 * half - 2, deck: -9)
          let rim = VoxelSpan(alongX, 0, half - 1)
          stone.arch(&s, rim, x, -drop, width, drop - 24, 12, 4)
          rim.lay(&s, x + width / 2 - 8, -28, 16, 21, 5, .stone(stone.cap)) }
        for edge in [x, x + width - 8] {
          face.lay(&s, edge, 16 - drop, 8, drop + 19, 8, .stone(stone.stone))
          for k in 0..<4 { face.lay(&s, edge - k, -drop + k * 5, 8 + k * 2, 5, 8 + k, .stone(k == 1 ? stone.stone : stone.cap)) } }
        for j in 0..<bays { let u = x + 6 + (width - 12) * j / bays, w = x + 6 + (width - 12) * (j + 1) / bays - u
          let opening = VoxelSpan(alongX, u + 3, face.v, back: !front)
          stone.window(&s, opening, 4, w - 6, 27, pane, 0x543F37, recess: 4) } } } } }
  static func repairBarrier(beacon: Bool) -> Voxels { .sculpt { s in
    for x in [-11, 9] { s.joint(.init(x - 3, -4, 0, 7, 8, 3, iron, .metal), .init(x, -2, 3, 3, 4, 15, timber, .wood)) }
    s.box(-14, -2, 9, 28, 4, 7, SiteState.Enamel.stalled, material: .wood)
    for x in [-5, 2] { s.box(x, 2, 10, 3, 1, 5, ink) }
    s.box(7, -3, 16, 7, 6, 5, SiteState.Enamel.stalled, material: .glass, emission: beacon ? 245 : 15) } }
  static let radarPedestalHeight = 16
  static func fanPhase(time: Double, utilization: Double, running: Bool) -> Int {
    guard running, utilization > 0 else { return 0 }
    return Int(floor(time * (2 + utilization * 12))) & 3 }
  static func coolerRotors(phase: Int) -> Voxels { .sculpt { s in
    for x in [-5, 5] {
      for spoke in 0..<4 { let a = Double(spoke * 4 + (x > 0 ? phase : -phase)) * .pi / 8, dx = cos(a), dy = sin(a)
        for r in 1...4 { let u = Int((dx * Double(r)).rounded()), v = Int((dy * Double(r)).rounded())
          s.box(x + u, v, 0, 1, 1, 1, r == 4 ? 0x63808a : 0xb4d5d6, material: .metal) } }
      s.box(x - 1, -1, 1, 3, 3, 1, iron, material: .metal) } } }
  static func radarHead() -> Voxels { .sculpt { stack in
    stack.box(-4, -3, -2, 7, 6, 5, iron, material: .metal)
    for y in pitches(-12, 12, 3) { let lip = abs(y + 1), x = -5 + lip * lip / 22, taper = lip / 4
      stack.joint(.init(x, y, 3 + taper, 3, 3, 15 - 2 * taper, 0x9cb2b7, .metal), .init(x + 2, y, 4 + taper, 1, 3, 13 - 2 * taper, 0xc6d3d0, .metal)) }
    stack.joint(.init(-3, -1, 9, 12, 2, 2, iron, .metal), .init(8, -2, 8, 4, 4, 4, brass, .metal)) } }
  static func worldBounds(plot: CityPlot, building: BuildingSpec) -> CityWorldBox { let at = origin(plot: plot, building: building), height = min(building.h, CityRenderer.maxBuildingWorldHeight)
    return .init(x: at.x - 0.40, y: at.y - 0.40, w: building.bw + 0.80, d: building.bd + 1.55, z0: foundationZ, z1: foundationZ + height + 4.2) }
  struct Scaffold {
    static let minimumHeight = 52
    let design: Design, height: Int, wantsLift: Bool
    var hasLift: Bool { wantsLift && liftWidth >= liftDepth }
    var width: Int { design.scaffoldFace.alongX ? design.w : design.d }
    var left: Int { width / 9 }
    var middle: Int { width / 2 }
    var right: Int { width * 8 / 9 }
    let outer = 12, footingHeight = 4, deckY = 2, liftDepth = Scale.humanShoulderTexels + 2
    var span: Int { max(Self.minimumHeight, height) - footingHeight }
    var levels: Int { min(5, max(1, span / CityScale.storeyTexels)) }
    var deckX: Int { left - 3 }
    var deckWidth: Int { (hasLift ? middle : right) + 3 - deckX }
    var deckFront: Int { outer + 3 }
    var workDeckTop: Int { deckTop(levels) }
    var workerY: Int { deckY + Scale.humanShoulderTexels / 2 }
    var lamp: Texel { .init(middle + 1, outer + 3, workDeckTop + 11) }
    var liftWidth: Int { min(18, (right - middle - 3) & ~1) }
    var liftX: Int { (middle + 3 + right - liftWidth) / 2 }
    var hoistBeamBottom: Int { workDeckTop + CityVoxelProps.hoistHeadroom }
    func deckTop(_ level: Int) -> Int { footingHeight + span * level / levels - 2 }
    func localPoint(_ u: Int, _ v: Int) -> SIMD2<Int> { let face = design.scaffoldFace
      return face.alongX ? SIMD2(u, face == .front ? design.d + v : -v) : SIMD2(face == .right ? design.w + v : -v, u) }
    fileprivate func localRect(_ u: Int, _ v: Int, _ w: Int, _ d: Int) -> (x: Int, y: Int, w: Int, d: Int) {
      let a = localPoint(u, v), b = localPoint(u + w, v + d)
      return (min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x), abs(a.y - b.y))
    }
    func worldPoint(origin: CGPoint, _ u: Int, _ v: Int) -> CGPoint { let point = localPoint(u, v)
      return .init(x: origin.x + Scale.world(point.x), y: origin.y + Scale.world(point.y)) }
    func worldRect(origin: CGPoint, _ u: Int, _ v: Int, _ width: Int, _ depth: Int) -> CGRect {
      .citySpan(worldPoint(origin: origin, u, v), worldPoint(origin: origin, u + width, v + depth)) } }
  static func scaffold(for design: Design, state: SiteState.BuildingUse, height: Int, complete: Bool, era: SiteState.Era, remodel: Bool = false) -> Scaffold? { let construction = state == .building || remodel
    guard construction || (complete && era == .kickoff && state.acceptsOccupants) else { return nil }
    let workingHeight = remodel ? height : construction ? max(plinth, complete ? (plinth + height) * 2 / 3 : height) : plinth + (height - plinth) * 55 / 100
    return .init(design: design, height: workingHeight, wantsLift: construction) }
  static func visualBounds(at origin: CGPoint, design: Design, building: BuildingSpec, height: Int, complete: Bool, scaffold: Bool, drained: Bool,
               era: SiteState.Era = .idle, shellTop: Int? = nil) -> CGRect {
    let front = scaffold || era == .kickoff ? 41 : drained ? 36 : design.arcade ? 33 : 23, margin = scaffold ? 18 : 12, pallet = era == .kickoff ? design.kickoffPallet : nil
    let left = max(margin, pallet.map { 1 - $0.x } ?? 0), rear = max(margin, pallet.map { 1 - $0.y } ?? 0), right = max(margin + 4, pallet.map { $0.x + 15 - design.w } ?? 0)
    let bodyTop = shellTop ?? (complete ? design.maximumZ(on: design.top(building: building), fixtures: building.fixtures, era: era) : slab + height + 18)
    let crewTop = scaffold ? slab + max(Scaffold.minimumHeight, height) + Scale.humanHeightTexels + 7 : 0, top = max(bodyTop, crewTop)
    return CityWorldBox(x: origin.x - CGFloat(left) / texels, y: origin.y - CGFloat(rear) / texels, w: CGFloat(design.w + left + right) / texels,
              d: CGFloat(design.d + rear + front) / texels, z0: foundationZ, z1: CGFloat(top) / texels).projectedBounds }
  static func lights(_ design: Design, building: BuildingSpec, activity: Activity, night: Double,
             era: SiteState.Era = .idle, layout planned: RoofLayout? = nil, plan: BuildingPlan? = nil, complete: Bool = true) -> [CityPixelLight] { let light = CityWindowLight(darkness: night)
    guard activity.breaches.isEmpty, light.isOn, activity.decay < 0.10, activity.ruin?.dark != true, activity.state != .drained, activity.state != .unknown else { return [] }
    let night = Float(light.amount), cold = activity.isStalled
    func source(_ p: XYZ, _ tint: UInt32, _ radius: Float, _ power: Float) -> CityPixelLight { .init(position: p, color: tint, radius: radius, intensity: night * power) }
    if activity.ruin == .quarantined { guard activity.warning != 0 else { return [] }
      return [.init(position: design.doorLamp, color: SiteState.Code.draining.scene.pigment.enamel, radius: 68, intensity: night * Float(activity.warning) * 0.07)] }
    guard activity.state == .allocated else { return [] }
    var lights = [source(design.doorLamp, cold ? SiteState.Enamel.stalled : SiteState.Enamel.fan, 116, cold ? 0.12 : 0.60)]
    plan?.appendLights(to: &lights, emission: activity.emission)
    guard complete, activity.owner || era == .citadel else { return lights }
    let layout = planned ?? roofLayout(design: design, building: building, activity: activity, era: era, telemetry: false)
    if activity.owner, let p = layout.point(for: .ownerLamp) { lights.append(source(XYZ(p), SiteState.Enamel.owner, 110, 0.78)) }
    if era == .citadel, let crown = layout.crown { let top = design.spireTop(on: design.top(building: building), crown: crown)
      lights.append(source(SIMD3(Float(crown.x), Float(crown.y), Float(top - 8)), cold ? SiteState.Enamel.stalled : SiteState.Enamel.fan, 170, 0.95)) }
    return lights }
  static func collapse(design: Design, height: Int) -> StructuralDamage {
    let wing = design.wing, frontage = RoofSpan(x: wing.x, y: wing.y, w: design.crossWing ? wing.frontWidth : wing.w, d: wing.d, z: slab + height)
    return .init(span: frontage, bottom: slab, seed: design.seed, entrance: design.doorX) }
  static func warningVent(design: Design, building: BuildingSpec, height: Int, complete: Bool, layout: RoofLayout?) -> Texel {
    let roof = complete ? design.top(building: building) : stalledRoof(design, building: building, height: height), vent = design.chimney(on: roof)
    if complete { return layout?.point(for: .chimney) ?? vent }
    return .init(vent.x, vent.y, design.surface(roof, vent) + 13) }
  static func stalledRoof(_ design: Design, building: BuildingSpec, height: Int) -> RoofSpan { let inset = building.tiers.last { design.level($0.f1) <= height }?.inset ?? 0
    return design.tier(inset: inset, z: slab + max(plinth + 4, height)) }
  enum Layer { case combined, shell, fittings }
  static func stack(design: Design, building: BuildingSpec, activity: Activity, height: Int, complete: Bool,
            era: SiteState.Era = .idle, layout planned: RoofLayout? = nil, masonry: Masonry? = nil, layer: Layer = .combined,
            accretion: AccretionWord = .zero, accretionSockets: AccretionSockets? = nil, burnOverflow: Int = 0) -> Voxels {
    let ruin = activity.ruin, decay = activity.decay, healthy = ruin == nil && decay < 0.10, scaffold = healthy
      ? scaffold(for: design, state: activity.state, height: height, complete: complete, era: era, remodel: activity.remodel) : nil
    var painter = Painter(design: design, activity: activity, era: complete && healthy ? era : .idle, scaffoldFace: scaffold?.design.scaffoldFace)
    if layer == .fittings && !healthy { return painter.stack }
    if StructuralDamage.collapsed(ruin, decay, integrity: activity.integrity) {
      let cold = ruin == nil
      let main = decay.footingsOnly ? StructuralDamage(span: design.wing, bottom: slab, seed: design.seed) : collapse(design: design, height: height)
      main.collapse(&painter.stack, wear: decay, cold: cold)
      if design.crossWing && !decay.footingsOnly { let rear = design.wing.returnWing(top: slab + height * 3 / 4)
        StructuralDamage(span: rear, bottom: slab, seed: design.seed ^ 0x9E37_79B9).collapse(&painter.stack, wear: decay, cold: cold) }
      return painter.stack }
    if layer != .fittings { painter.foundation() }
    if !complete && activity.state == .building && healthy { painter.risingShell(height: height)
      if let scaffold { painter.scaffold(scaffold) }
      return painter.stack }
    let temporary = layer != .fittings && !complete, roof = temporary ? stalledRoof(design, building: building, height: height) : design.top(building: building)
    let shell = layer == .fittings ? nil : masonry ?? Masonry(design: design, building: building, height: height, complete: complete)
    if let model = shell {
      for (index, tier) in model.tiers.enumerated() { painter.storey(tier, inventory: model.inventory)
        if index + 1 < model.tiers.count { painter.terrace(tier.span, depth: 4 + index) } }
      if !temporary { painter.roof(roof) } }
    if temporary || layer != .shell { painter.entry()
      let layout = temporary ? nil : planned ?? roofLayout(design: design, building: building, activity: activity, era: era, telemetry: false)
      if let layout { painter.roofDetails(roof, layout: layout, hardware: decay < 0.10 && ruin?.dark != true) } else { painter.temporaryRoof(roof) }
      if let ruin, temporary || ruin.dark { painter.finishRuin(ruin, roof: roof) } else if decay >= 0.10 { painter.silentChimney(roof) } else if let layout {
        painter.eraLayers(roof, crown: layout.crown)
        if activity.state == .building { painter.barrier() }
        // W43 C4: telemetry only decides how much of each fixed socket is drawn; the base layout is never touched.
        if complete, healthy, accretion != .zero {
          let sockets = accretionSockets ?? .make(design: design, building: building, base: layout)
          painter.accrete(sockets, word: accretion, seed: UInt64(design.seed), burnOverflow: burnOverflow)
          painter.burnout(design, building: building, bucket: accretion.bucket(.burn) + burnOverflow) } }
      if let scaffold { painter.scaffold(scaffold) } }
    if let shell {
      let damage = StructuralDamage(span: roof, bottom: slab, seed: design.seed), root = shell.tiers.first?.halls.first?.span
      damage.finish(&painter.stack, wear: decay, impacts: activity.breaches, inventory: shell.inventory, root: root)
      painter.stack.jaggedSink(collapse(design: design, height: height), integrity: min(activity.integrity, decay.wearIntegrity), height: height,
                               storey: courseHeight, glow: activity.embers) }
    let char = Float(activity.soot) / 255
    return painter.stack.scorched(char: char, top: Float(slab) + Float(height) * (0.3 + 0.7 * Curve.ss(0, 0.6, char))) }
  private struct Painter: CityVoxelMason { let design: Design, activity: Activity, era: SiteState.Era, scaffoldFace: ScaffoldFace?
    var stack = Voxels(baseZ: slab)
    private var lush: Bool { era >= .thriving && !drained && !unknown }
    private var w: Int { design.w }
    private var d: Int { design.d }
    private var variant: Int { design.variants }
    private var drained: Bool { dark }
    private var unknown: Bool { activity.state == .unknown }
    var weathering: MasonryGrammar.Weathering { .init(ruin: activity.ruin, decay: activity.decay, unknown: unknown) }
    private var wall: UInt32 { weathering.tone(design.facade, .stone, .wall) }
    private static let roofPigments: [UInt32] = [0x40516b, 0x40516b, 0x647862, 0x46756f, 0xa35740, 0x715762, 0x985e44, 0x495460]
    private var slate: UInt32 { weathering.tone(Self.roofPigments[Int((design.seed >> 16) % 8)], .slate, .slate) }
    private func hash(_ index: Int) -> Double { CityRandom.hashFraction(Int(design.seed), index) }
    let inset = 0
    mutating func foundation() { let block = drained ? 0x807976 : stone, span = RoofSpan(x: -2, y: -2, w: w + 4, d: d + 4, z: slab + plinth)
      courses(design.wing, (-4, slab, 4, 0x666168), (-2, slab + 4, plinth - 4, block), baseAO: 70)
      for side in [false, true] { let length = side ? span.d : span.w
        for course in 0..<2 { let level = slab + 5 + course * 5, wall = facade(span, side, 2)
          wall.lay(&stack, 0, level, length - 4, 5, 1, .stone(0x6f6c66))
          MasonryGrammar.bond(0, length - 4, 21, phase: 10 * course) { u, width, i in let shade = mix(block, paper, Int(hash(i + course * 177) * 27))
            wall.lay(&stack, u, level + 1, width - 1, 4, 2, .stone(shade)) } } }
      courses(design.wing, (-4, span.z - 2, 4, mix(block, paper, 30))) }
    mutating func finishRuin(_ tier: RuinTier, roof: RoofSpan) { silentChimney(roof)
      guard tier == .abandoned else { return }
      let frontWidth = design.crossWing ? design.wing.frontWidth : w
      for index in 0..<3 { let x = max(0, frontWidth - 24 - index * min(24, frontWidth / 3)), y = d + 4 + index % 2 * 7, seed = design.seed &+ UInt32(index) &* 0x9e37_79b9
        Ruins.rubbleChip(&stack, x: x, y: y, z: slab, seed: seed) } }
    private static let brokenVent: VoxelKit = [ .init(-7, -7, 0, 14, 14, 11, 0x79574e, .stone), .init(-7, -7, 11, 14, 4, 5, 0x85685d, .stone), .init(-7, -3, 11, 4, 8, 3, 0x58505a, .stone)]
    mutating func silentChimney(_ roof: RoofSpan) { let vent = design.chimney(on: roof), base = design.surface(roof, vent) - 3
      fit(Self.brokenVent, x: vent.x, y: vent.y, z: base)
      Ruins.crackChimney(&stack, x: vent.x - 7, y: vent.y - 7, w: 14, d: 14, top: base + 16, wear: activity.decay) }
    mutating func storey(_ tier: Masonry.FloorPlan, inventory: MasonryInventory) { for hall in tier.halls { self.hall(hall, inventory: inventory) }
      if design.arcade, tier.halls.count == 2 { let span = tier.span, deck = tier.halls[1].bottom, recess = span.w - tier.halls[0].span.w
        colonnade(span, side: true, start: 5, length: span.d - 10, floor: tier.bottom, deck: deck, offset: max(-8, -recess / 2))
        box(span.w - recess, 0, deck - 4, recess + 2, span.d, 5, mix(stone, paper, 47)) } }
    private mutating func hall(_ hall: Masonry.Hall, inventory: MasonryInventory) { let shape = hall.shape, span = hall.span, bottom = hall.bottom, index = hall.shape.index, height = span.z - bottom
      guard height > 3 else { return }
      let upper = index > 0, soot = Double(activity.soot) / 255
      let plaster = mix(mix(wall, paper, index * (drained ? 4 : 11)), 0x4a4440, 45 * Int(activity.soot) / 255)
      let corniceStain = Int(60 * Curve.ss(0.10, 1, soot))
      box(span.x, span.y, bottom, span.w, span.d, height, plaster)
      let lightBeam = mix(timber, 0xb98960, 21 + variant * 4), frameWidth = design.district == .hamlet ? 7 : 5, rows = shape.rows, masonry = design.masonry
      for side in [false, true] { let (span, grid) = shape.wall(side), length = grid.length, bays = grid.count, rail = masonry ? mix(plaster, stone, 45) : lightBeam, rim = mix(rail, paper, 30)
        let material: CityVoxelMaterial = masonry ? .stone : .wood
        for row in 0...rows.count { let z = min(span.z - 4, bottom + rows.bay * row)
          face(span, side, 0, z, length, 4, depth: 4, rail, material)
          face(span, side, 0, z + 3, length, 1, depth: 5, rim, material) }
        if corniceStain > 0 { face(span, side, 0, span.z - 6, length, 2, depth: 1, mix(plaster, 0x4a4440, corniceStain), .stone) }
        for bay in 0...bays { let pos = min(length - frameWidth, length * bay / bays), stonePost = masonry && bay != 0 && bay != bays
          face(span, side, pos, bottom, frameWidth, height, depth: 5, stonePost ? mix(plaster, stone, 38) : lightBeam, stonePost ? .stone : .wood)
          guard design.framed else { continue }
          for z in pitches(bottom + 5, span.z - 3, 19) where hash(z &+ pos &+ index * 133) < 0.52 { face(span, side, pos + 1, z, 1, 8, out: 5, timber, .wood) } }
        for i in (side ? hall.side : hall.front) {
          let opening = inventory.openings[i], p = opening.position, width = opening.width, center = span.along(p, side: side), sill = opening.sill, seq = 1013 * index + (side ? 397 : 0) + i
          glazing(span, side: side, center - width / 2, sill, width, opening.height, sequence: seq, plaster: plaster, group: opening.group)
          if !side && scaffoldFace != .front && (upper || p.z > bottom + rows.center(0))
            && width >= 22 && !design.arcade && !drained && bays - 1 - opening.bay.x == bays / 2 && (lush || hash(seq + 42) < 0.50) {
            balcony(span.x + center - width / 2 - 5, span.y + span.d, sill - 5, width + 10, 21) } }
        crackWall(span, side, bottom: bottom, seed: design.seed &+ UInt32(index * 43 + (side ? 13 : 0)))
        let wall = facade(span, side, 0), count = min(48, height * length / (masonry ? 550 : 850)), seed = Int(design.seed)
        MasonryGrammar.bond(&stack, wall, seed: seed, flecks: count) { i, roll in
          let u = Int(roll(i * 7 + (side ? 159 : 0)) * Double(max(1, length - 12))), z = bottom + Int(roll(i * 13 + 401) * Double(max(1, height - 5)))
          return (u, z, 3 + i % 8, 1 + i % 2, roll(i * 23 + 835) < 0.5 ? mix(plaster, ink, 8) : mix(plaster, paper, 34)) } } }
    private mutating func glazing(_ span: RoofSpan, side: Bool, _ x: Int, _ z: Int, _ w: Int, _ h: Int, sequence: Int, plaster: UInt32, dormer: Bool = false, group: UInt16 = 0) {
      if boardedWindow(span, side, x, z, w, h, sequence: sequence) { return }
      func piece(_ u: Int, _ v: Int, _ w: Int, _ h: Int, offset: Int = 0, depth: Int, _ tone: UInt32, _ material: CityVoxelMaterial = .wood) {
        face(span, side, x + u, z + v, w, h, out: offset, depth: depth, tone, material) }
      let reflective: UInt32 = unknown ? 0x99a8ae : side ? 0x4d697e : 0x607f91
      casement(span, side, x, z, w, h, reflective, mix(timber, paper, unknown ? 39 : 15), mix(plaster, paper, 30), group)
      if !dormer && scaffoldFace != (side ? .right : .front) && !unknown && w > 19 && (lush || hash(sequence + 131) < 0.31) { piece(-2, -6, w + 4, 6, offset: 7, depth: 7, 0x9b583c)
        piece(-3, -2, w + 6, 2, offset: 7, depth: 8, 0xdd9960)
        for branch in pitches(0, w - 2, 5) { let leaf = Int(hash(sequence + branch + 46) * 5)
          piece(branch - 1, -2, 6, 4 + leaf, offset: 8, depth: 6, leaf < 2 ? 0x487354 : 0x77984e, .foliage)
          if leaf > 1 { piece(branch, leaf, 3, 3, offset: 13, depth: 2, variant % 2 == 0 ? 0xf68461 : 0xffce62, .foliage) } } }
      if !dormer && design.district == .hamlet && w > 15 && sequence % 2 == 0 { for shutter in [-8, w + 3] { piece(shutter, 1, 5, h - 1, depth: 4, 0x507464) } } }
    mutating func terrace(_ span: RoofSpan, depth: Int) { if design.crossWing { ledge(span.rear, depth: depth)
        ledge(span.front(from: span.rearDepth), depth: depth) } else { ledge(span, depth: depth) }
      if variant == 6 || variant == 9 { railing(span.x + 3, span.y + span.d - 3, span.z + 2, span.w - 6) } }
    private mutating func railing(_ x: Int, _ y: Int, _ z: Int, _ width: Int) {
      let (frame, material, spacing, post, rail): (UInt32, CityVoxelMaterial, Int, Int, UInt32) = variant % 2 == 0 ? (ink, .metal, 7, 2, brass) : (timber, .wood, 10, 3, 0xae7248)
      for u in pitches(2, width - 3, spacing) { box(x + u, y, z, post, 3, 13, frame, material)
        if material == .wood { box(x + u - 1, y - 1, z + 5, 5, 5, 4, mix(timber, brass, 40), .wood) } }
      box(x, y - 1, z + 12, width, 5, 3, rail, material)
      for u in [0, width - 4] { stack.joint(.init(x + u, y - 1, z, 4, 5, 16, frame, material), .init(x + u - 1, y - 2, z + 16, 6, 7, 2, brass, .metal)) } }
    private mutating func balcony(_ x: Int, _ y: Int, _ z: Int, _ width: Int, _ depth: Int) {
      stack.joint(.init(x - 2, y, z - 3, width + 4, depth, 5, mix(stone, paper, 54), .stone), .init(x, y, z + 2, width, depth, 2, 0x986046, .wood))
      railing(x, y + depth - 4, z + 4, width)
      for u in [x, x + width - 4] { box(u, y, z + 16, 4, depth - 3, 3, brass, .metal)
        for v in pitches(4, depth - 5, 7) { box(u, y + v, z + 4, 3, 3, 12, timber, .wood) } }
      guard lush else { return }
      for (n, u) in pitches(x + 6, x + width - 10, 12).enumerated() {
        stack.joint(.init(u, y + depth - 11, z + 4, 9, 6, 8, 0x9b583c, .matte), .init(u - 1, y + depth - 12, z + 11, 11, 8, 2, 0xc77a4c, .matte))
        stack.joint(.init(u, y + depth - 11, z + 13, 9, 6, 5, n % 2 == 0 ? 0x487354 : 0x5f8a4e, .foliage), .init(u + 3, y + depth - 7, z + 17, 3, 3, 2, n % 2 == 0 ? 0xf68461 : 0xffce62, .foliage)) } }
    private mutating func colonnade(_ span: RoofSpan, side: Bool, start: Int, length: Int, floor: Int, deck: Int, offset: Int) {
      let count = side ? max(1, length / 48) : 3, limestone = mix(stone, paper, 68), spring = deck - 19
      for i in 0...count { let p = start + length * i / count
        face(span, side, p - Design.pillarWidth / 2, floor, Design.pillarWidth, spring - floor, out: offset, depth: Design.pillarDepth, limestone)
        for level in [floor, spring - 5] { face(span, side, p - Design.plinthWidth / 2, level, Design.plinthWidth, 6, out: offset - 2, depth: Design.plinthDepth, mix(stone, paper, 42)) }
        guard i < count else { break }
        let width = start + length * (i + 1) / count - p, wall = facade(span, side, p, out: offset)
        MasonryGrammar(stone: limestone, cap: paper).arch(&stack, wall, 0, spring - 3, width, 16, 6, 9, deck: deck) } }
    mutating func ledge(_ roof: RoofSpan, depth: Int) { box(roof.x - depth, roof.y - depth, roof.z - 4, roof.w + 2 * depth, roof.d + 2 * depth, 6, mix(slate, paper, 28), .stone, ao: 24)
      box(roof.x - depth - 2, roof.y - depth - 2, roof.z, roof.w + 2 * depth + 4, roof.d + 2 * depth + 4, 2, mix(slate, paper, 50), .stone) }
    private static let doorSwitch: VoxelKit = [.init(-4, 0, -4, 9, 8, 8, iron, .metal), .init(-3, 8, -2, 6, 1, 4, ink, .glass)]
    mutating func entry() { let x = design.doorX - design.doorW / 2, width = design.doorW, z = slab + plinth, h = design.doorH
      if drained { return glazing(design.wing, side: false, x, z, width, h, sequence: 993, plaster: wall) }
      if !unknown { fit(Self.doorSwitch, x: design.diodeX, y: d, z: design.diodeZ) }
      box(x - 4, d, z - 1, width + 8, 5, h + 8, timber, .wood)
      let door: UInt32 = unknown ? 0x899798 : activity.state == .building ? 0x78634a : 0x3d5e54
      // The entrance surround can grow with the facade, but the opening and
      // handle serve a person. Glaze the surplus above the lintel as a fanlight.
      let leaf = Scale.doorLeafHeightTexels, clear = width - 2 * doorLeafInset
      box(x + doorLeafInset, d + 5, z + 1, clear, 3, leaf, door, .wood, group: Mask.door, ao: 44)
      for u in pitches(6, width - doorLeafInset, 6) { box(x + u, d + Design.doorProjection, z + 3, 1, 1, leaf - 5, mix(door, ink, 40), .wood) }
      box(x + width / 2 - 1, d + 8, z + leaf / 2 - 1, 3, 4, 3, brass, .metal)
      if h > leaf + 3 {
        box(x + doorLeafInset, d + 5, z + leaf + 3, clear, 2, h - leaf - 3, 0x668288, .glass)
        for u in pitches(doorLeafInset + 7, width - doorLeafInset, 8) {
          box(x + u, d + 7, z + leaf + 3, 1, 1, h - leaf - 3, timber, .wood) }
      }
      for (step, tint) in zip(Design.entrySteps, [stone, mix(stone, paper, 24), mix(stone, paper, 36)]) {
        box(x - step.margin, d, slab + step.lift, width + 2 * step.margin, step.depth, step.rise, tint) }
      if !unknown { let lamp = Texel(design.doorLamp)
        fit(Self.doorLantern, x: lamp.x, y: lamp.y, z: lamp.z) }
      guard scaffoldFace != .front else { return }
      if design.arcade { let deck = z + h + 11, radius = design.arcadeRadius, left = design.doorX - radius
        colonnade(design.wing, side: false, start: left, length: radius * 2, floor: slab, deck: deck, offset: Design.arcadeOffset)
        balcony(left - 5, d, deck + 2, radius * 2 + 10, 32)
        return }
      awning(x - 7, z + h + 7, width + 14)
      if design.framed { for step in 0..<6 { for u in [x - 7 - step * 2, x + width + 4 + step * 2] { box(u, d + 2, z + h - step * 2, 3, 4, 3, timber, .wood) } } } }
    private mutating func awning(_ x: Int, _ z: Int, _ width: Int) {
      let accent: UInt32 = [0xb14d39, 0x40776c, 0x526e93][variant % 3], neutral: UInt32 = unknown ? 0xb5b9ad : 0xe8d2aa, span = design.district == .metropolis ? 14 : 19
      box(x, d, z - 2, width, span, 2, timber, .wood)
      for stripe in pitches(0, width, 7) { let pigment = stripe % 14 == 0 && !unknown ? accent : neutral, strip = min(7, width - stripe)
        for run in pitches(0, span, 4) { box(x + stripe, d + run, z + (span - run) / 3, strip, min(4, span - run), 2, pigment, .matte) }
        box(x + stripe, d + span, z - stripe % 2, strip, 1, 4, mix(pigment, ink, 12), .matte) } }
    private static let ownerLantern: [Voxels.Course] = [.init(-12, 22, 22, 4, timber, .wood), .init(-8, 20, 20, 2, 0xe8a644, .metal),
      .init(-6, 14, 14, 15, 0x8395a2, .glass, emission: 242, group: Mask.ownerLamp)]
    private static let ownerCap: [Voxels.Course] = [.init(9, 24, 24, 2, 0x805133, .metal), .init(11, 18, 18, 2, 0xe3a241, .metal),
      .init(13, 12, 12, 2, 0xe3a241, .metal), .init(15, 6, 6, 2, 0xe3a241, .metal)]
    private static let doorLantern: VoxelKit = [.init(-4, -4, -6, 8, 8, 3, iron, .metal),
      .init(-3, -3, -3, 6, 6, 8, 0x8395a2, .glass, glow: 215, group: Mask.lantern), .init(-5, -5, 5, 10, 10, 3, timber, .wood),
      .init(-4, 3, -3, 1, 1, 8, iron, .metal), .init(3, 3, -3, 1, 1, 8, iron, .metal), .init(-1, -1, 8, 2, 2, 3, brass, .metal)]
    mutating func roof(_ span: RoofSpan) {
      if !design.pitched { ledge(span, depth: 8)
        box(span.x + 4, span.y + 4, span.z + 2, span.w - 8, span.d - 8, 4, slate, .slate)
        for n in pitches(5, span.w - 4, 14) { box(span.x + n, span.y + 5, span.z + 6, 1, span.d - 10, 1, mix(slate, paper, 19), .slate) }
        // A parapet all round, as high as a hip.
        for y in [span.y - 1, span.y + span.d - 4] { box(span.x - 1, y, span.z + 2, span.w + 2, 5, 17, mix(slate, paper, 24)) }
        for x in [span.x - 1, span.x + span.w - 4] { box(x, span.y + 4, span.z + 2, 5, span.d - 8, 17, mix(slate, paper, 19)) }
        let monitor = design.monitor(on: span)
        box(monitor.x, monitor.y, span.z + 4, monitor.w, monitor.d, 15, wall)
        roofWindow(monitor, side: false, span.z + 6, monitor.w - 14, 10, sequence: 732)
        box(monitor.x + monitor.w, monitor.y + monitor.d / 2 - 7, span.z + 6, 2, 14, 17, timber, .wood)
        gable(monitor, alongX: true, rise: 15, overhang: 4, textured: false)
        return }
      let rise = design.rise(of: span)
      if design.crossWing { let rear = span.rear, front = span.front(from: rear.d / 2)
        gable(rear, alongX: true, rise: rise, overhang: 9)
        gable(front, alongX: false, rise: rise, overhang: 9)
        if front.w > 80 && rise >= 29 { roofWindow(front, side: false, front.z + 2, 22, 17, sequence: 610) }
        return }
      if design.mansard { mansard(span, rise: rise) } else { gable(span, alongX: design.ridgeAlongX, rise: rise, overhang: 10) }
      if design.clock { dial(span, rise: rise) }
      if design.cupola || design.turret { tower(span, rise: rise) } }
    private mutating func crossGable(_ span: RoofSpan, rise: Int) { let width = design.ridgeAlongX ? span.w : span.d, peak = min(rise, max(14, width * 55 / 100))
      gable(span, alongX: !design.ridgeAlongX, rise: peak, overhang: 6)
      let windowHeight = min(18, peak - 6)
      guard windowHeight >= 8 else { return }
      roofWindow(span, side: !design.ridgeAlongX, span.z + 3, 14, windowHeight, sequence: 0) }
    private mutating func mansard(_ roof: RoofSpan, rise: Int) { let run = min(roof.w, roof.d), half = run / 2, knee = half / 3, flashing = mix(slate, 0x99c4ac, 61)
      ledge(roof, depth: 7)
      var edge = 0
      while edge < half { let next = min(half, edge + (edge < knee ? 4 : 7)), low = design.profile(edge, run: run, peak: rise)
        let high = design.profile(next, run: run, peak: rise), band = next - edge, x = roof.x + edge, y = roof.y + edge, w = roof.w - 2 * edge, d = roof.d - 2 * edge
        let h = high - low + 6, z = roof.z + low, belt = edge < knee && next >= knee, shade = belt ? flashing : mix(slate, paper, edge % 8 == 0 ? 12 : 3), slope = Float(high - low) / Float(band)
        for sign in [-1, 1] { let u = sign < 0 ? x : x + w - band, v = sign < 0 ? y : y + d - band, bend = Float(sign) * slope
          stack.facets((x, v, z, w, band, h, .init(shade, .slate), .init(0, bend, 1)), (u, y + band, z, band, d - 2 * band, h, .init(shade, .slate), .init(bend, 0, 1)))
          box(u, v, z + h - 1, band, band, 3, flashing, .metal) }
        if !belt { for u in pitches(x + band + edge % 11, x + w - band, 15) { box(u, y + d - band, z + h, min(8, x + w - u), 2, 1, mix(shade, paper, 16), .slate) } }
        edge = next }
      box(roof.x + half - 2, roof.y + half - 2, roof.z + rise + 4, roof.w - 2 * half + 4, roof.d - 2 * half + 4, 5, flashing, .metal) }
    private mutating func dial(_ span: RoofSpan, rise: Int) { let x = span.x + span.w / 2, y = span.y + span.d, z = span.z + rise * 40 / 100, r = min(22, rise / 3, span.w / 5)
      for v in -r...r { for inner in [false, true] where !inner || abs(v) <= r - 3 { let radius = inner ? r - 3 : r, half = Int(Double(radius * radius - v * v).squareRoot())
        box(x - half, inner ? y + 6 : y, z + v, half * 2 + 1, inner ? 1 : 6, 1, inner ? paper : brass, inner ? .glass : .metal) } }
      for sign in [-1, 1] { stack.joint(.init(x - 1, y + 7, z + sign * (r - 5) - 1, 3, 1, 3, timber), .init(x + sign * (r - 5) - 1, y + 7, z - 1, 3, 1, 3, timber)) }
      for step in 0...r / 2 { stack.joint(.init(x + step, y + 7, z + step, 2, 2, 2, ink, .metal), .init(x - step, y + 7, z + step / 2, 2, 2, 2, ink, .metal)) }
      box(x - 2, y + 8, z - 2, 5, 2, 5, brass, .metal) }
    private mutating func tower(_ span: RoofSpan, rise: Int) {
      let bell = design.cupola, r = design.towerRadius(on: span), center = design.crown(on: span), x = center.x, y = center.y, base = span.z + rise + 6
      let trim = mix(stone, paper, 60), foot = bell ? span.z + rise / 2 : span.z - 31
      octagon(x, y, foot, r, base - foot, mix(wall, stone, 20))
      octagon(x, y, base - 5, r + 3, 6, trim)
      if bell { stack.posts(x: x, y: y, z: base, rx: r - 3, ry: r - 3, size: 5, height: 26, timber, .wood)
        box(x - 2, y - 2, base + 16, 4, 4, 10, iron, .metal)
        octagon(x, y, base + 11, 7, 10, brass, .metal)
        octagon(x, y, base + 7, 10, 5, 0xe8ac54, .metal)
        box(x - 2, y - 2, base + 4, 5, 5, 4, ink, .metal) } else {
        octagon(x, y, base, r, 26, wall)
        let drum = RoofSpan(x: x - r, y: y - r, w: 2 * r, d: 2 * r, z: base + 26)
        for side in [false, true] { roofWindow(drum, side: side, base + 4, 14, 18, sequence: 615) } }
      crownCap(x, y, base + 25, r + 4, trim: trim, tint: mix(slate, 0x81b79f, bell ? 60 : 18), metal: false, tall: true) }
    private mutating func crownCap(_ x: Int, _ y: Int, _ z: Int, _ radius: Int, trim: UInt32, tint: UInt32, metal: Bool, tall: Bool) {
      let (rim, count, cap, strength) = tall ? (4, 10, 3, 14) : (3, 5, 2, 16), highlight = mix(tint, paper, strength)
      octagon(x, y, z, radius, rim, trim)
      for n in 0..<count { let r = tall ? 2 + radius * (count - n) / count : 2 * (count - n), lit = tall ? n % 3 == 0 : n % 2 != 0
        octagon(x, y, z + rim + n * 3, r, 3, lit ? highlight : tint, metal ? .metal : .slate) }
      let peak = z + rim + count * 3
      stack.joint(.init(x - 1, y - 1, peak, 3, 3, tall ? 13 : 4, brass, .metal), .init(x - cap, y - cap, peak + (tall ? 4 : 2), 2 * cap + 1, 2 * cap + 1, tall ? 6 : 2, 0xe7ac55, .metal)) }
    private mutating func octagon(_ x: Int, _ y: Int, _ z: Int, _ r: Int, _ h: Int, _ color: UInt32, _ material: CityVoxelMaterial = .stone) { let bevel = r / 2
      box(x - r, y - r + bevel, z, r * 2, (r - bevel) * 2, h, color, material)
      for offset in pitches(0, bevel, 2) { let width = r - offset - 1, band = min(2, bevel - offset)
        box(x - width, y + r - bevel + offset, z, width * 2, band, h, color, material)
        box(x - width, y - r + bevel - offset - band, z, width * 2, band, h, color, material) } }
    private mutating func gable(_ span: RoofSpan, alongX: Bool, rise: Int, overhang: Int, textured: Bool = true) {
      let (run, length) = alongX ? (span.d, span.w) : (span.w, span.d), end = length + overhang, broken = textured && design.gambrel, row = textured && !broken ? 7 : 5
      let ridgeStep = design.gableRidgeStep(run: run, rise: rise, textured: textured), verge = mix(timber, paper, 24)
      for cross in pitches(-overhang, run + overhang, row) {
        let band = min(row, run + overhang - cross), center = cross + band / 2, h = broken ? design.profile(center, run: run, peak: rise) : max(0, rise - abs(2 * center - run) * rise / run)
        let step = broken && min(center, run - center) <= run / 6 ? max(2, rise * row * 9 / (run * 2)) : ridgeStep
        let core = max(0, cross), z = span.z + h, tilt = Float(center > run / 2 ? step : -step) / Float(row), normal = alongX ? XYZ(0, tilt, 1) : XYZ(tilt, 0, 1)
        let even = ((cross + overhang) / row).isMultiple(of: 2), tone = mix(slate, paper, even ? 13 : 3)
        strip(span, alongX, 0, core, span.z - 2, length, min(run, cross + band) - core, h + 3, wall, .stone)
        strip(span, alongX, -overhang, cross, z, end + overhang, band, step + 4, tone, .slate, normal: normal)
        guard textured else { continue }
        strip(span, alongX, end, cross, z - 3, 2, band, step + 7, verge, .wood)
        strip(span, alongX, end, cross, z + step + 3, 3, band, 2, brass, .metal)
        for p in pitches(-overhang + (even ? 3 : 9), end - 2, 14) { let tint = Int(hash(p + cross * 29 + 763) * 22)
          strip(span, alongX, p, cross + 1, z + step + 4, min(5 + tint % 5, end - p), min(3, band - 1), 1, mix(tone, paper, tint), .slate, normal: normal) } }
      let ridge = mix(slate, design.district == .metropolis ? 0x8fb6a5 : paper, 27)
      strip(span, alongX, -overhang - 1, run / 2 - 3, span.z + rise + ridgeStep + 2, end + overhang + 2, 7, 4, ridge, .slate)
      for side in [-overhang, run + overhang - 4] { strip(span, alongX, -overhang, side, span.z - 2, end + overhang, 4, 5, timber, .wood) } }
    private mutating func roofWindow(_ s: RoofSpan, side: Bool, _ z: Int, _ width: Int, _ height: Int, sequence: Int) { let center = (side ? s.d : s.w) / 2
      glazing(s, side: side, center - width / 2, z, width, height, sequence: sequence, plaster: wall, dormer: true) }
    private mutating func dormer(_ dormer: RoofSpan, eave: Int, sequence: Int) { let width = design.ridgeAlongX ? dormer.w : dormer.d
      box(dormer.x, dormer.y, eave, dormer.w, dormer.d, dormer.z - eave, mix(wall, paper, 21))
      roofWindow(dormer, side: !design.ridgeAlongX, dormer.z - 23, width - 12, 19, sequence: sequence)
      if design.gambrel || variant == 3 { ledge(dormer, depth: 3)
        box(dormer.x - 4, dormer.y - 4, dormer.z + 2, dormer.w + 8, dormer.d + 8, 4, slate, .slate) } else { gable(dormer, alongX: !design.ridgeAlongX, rise: 13, overhang: 5, textured: false) } }
    // Layout reserves secondary roofs before hardware, so the same scan preserves draw order on dark buildings.
    mutating func roofDetails(_ roof: RoofSpan, layout: RoofLayout, hardware: Bool) { let rise = design.rise(of: roof)
      for mount in layout.mounts { let p = mount.point
        switch mount.kind {
        case let .dormer(span, sequence): dormer(span, eave: roof.z, sequence: sequence)
        case let .crossGable(span): crossGable(span, rise: rise)
        case _ where !hardware: continue
        case .chimney: let foot = min(roof.z + rise / 2, design.surface(roof, p) - 4)
          chimney(p.x, p.y, from: foot, to: p.z)
        case .cooler: cooler(p.x, p.y, p.z)
        case let .mast(height): mast(p.x, p.y, p.z, height)
        case .smokestack: chimney(p.x, p.y, from: p.z - 5, to: p.z + 24)
        case .radar: box(p.x - 3, p.y - 3, p.z, 6, 6, radarPedestalHeight, iron, .metal)
        case .ownerLamp: let foot = design.surface(roof, p) - 3
          box(p.x - 2, p.y - 2, foot, 4, 4, p.z - foot - 3, brass, .metal)
          stack.courses(Self.ownerLantern, x: p.x, y: p.y, z: p.z, lit: lit)
          stack.posts(x: p.x, y: p.y, z: p.z - 6, rx: 9, ry: 9, size: 3, height: 15, brass, .metal)
          stack.courses(Self.ownerCap, x: p.x, y: p.y, z: p.z)
        case .monitor, .tower, .crown, .pennant, .beacon: break } } }
    private mutating func chimney(_ x: Int, _ y: Int, from: Int, to: Int) { box(x - 8, y - 8, from, 16, 16, to - from - 4, 0x9c6252)
      for z in pitches(from + 3, to - 5, 6) { mortar(x - 8, y - 8, z, 16, 16, 0xbd8b73)
        box(x - 5 + z % 7, y + 8, z - 3, 1, 1, 3, 0x754f4c) }
      box(x - 10, y - 10, to - 5, 20, 20, 2, slate, .slate)
      for off in [-10, 7] { stack.joint(.init(x + off, y - 10, to - 3, 3, 20, 3, 0xa0a09b, .stone), .init(x - 7, y + off, to - 3, 14, 3, 3, 0xa0a09b, .stone)) } }
    private static let housing: VoxelKit = [.init(-10, -7, -4, 20, 14, 17, iron, .metal), .init(-11, -8, 11, 22, 16, 3, 0x9aaab0, .metal)]
    private mutating func cooler(_ x: Int, _ y: Int, _ z: Int) { fit(Self.housing, x: x, y: y, z: z)
      for u in [x - 5, x + 5] { octagon(u, y, z + 14, 5, 1, ink, .metal) }
      for level in [z + 3, z + 6, z + 9] { box(x - 7, y + 7, level, 12, 1, 1, ink, .metal)
        box(x + 10, y - 5, level, 1, 10, 1, 0x75969b, .metal, group: Mask.fins) }
      box(x + 6, y + 8, z + 4, 3, 2, 2, 0x75827b, .metal, emission: 70, group: Mask.indicator) }
    private mutating func mast(_ x: Int, _ y: Int, _ z: Int, _ height: Int) { stack.joint(.init(x - 6, y - 6, z - 5, 12, 12, 9, iron, .metal), .init(x - 1, y - 1, z, 3, 3, height - 3, 0x8b9ba3, .metal))
      for (e, radius) in [(height / 2, 13), (height * 3 / 4, 9)] { stack.joint(.init(x - radius, y, z + e, radius * 2 + 1, 2, 2, iron, .metal), .init(x + 1, y - 7, z + e, 2, 15, 2, iron, .metal))
        for sign in [-1, 1] { box(x + sign * radius - 1, y - 1, z + e - 2, 3, 4, 6, brass, .metal) } }
      box(x - 2, y - 2, z + height - 3, 5, 5, 4, 0x8395a2, .glass, emission: 105, group: Mask.beacon) }
    mutating func eraLayers(_ roof: RoofSpan, crown: Design.Crown?) { guard era > .idle, !unknown, activity.state != .building else { return }
      if era == .kickoff { guard !drained else { return }
        crates()
        return }
      courtyard()
      guard let crown else { return }
      if !crown.tower { cupola(crown) }
      if era == .citadel { spire(crown, top: design.spireTop(on: roof, crown: crown)) } }
    private mutating func crates() { guard let pallet = design.kickoffPallet else { return }
      let x = pallet.x, y = pallet.y
      box(x - 1, y - 1, slab, 16, 30, 2, timber, .wood, ao: 40)
      for (dy, z, size) in [(0, slab + 2, 13), (15, slab + 2, 12), (2, slab + 15, 10)] { let tone: UInt32 = z > slab + 2 ? 0xc79a5d : 0xb08250, band = mix(tone, ink, 30)
        box(x, y + dy, z, size, size, size, tone, .wood, ao: 22)
        for level in [z + 2, z + size - 3] { box(x, y + dy + size, level, size, 1, 1, band, .wood) }
        stack.joint(.init(x + size, y + dy, z + size / 2, 1, size, 1, band, .wood), .init(x + size / 2 - 1, y + dy + size, z, 2, 1, size, mix(tone, ink, 18), .wood)) } }
    private mutating func courtyard() { let wallTone = mix(stone, paper, 22), cap = mix(stone, paper, 52), sx = w + 6, y0 = d * 40 / 100, y1 = d + 23
      box(sx, y0, slab, 6, y1 - y0, 9, wallTone, .stone, ao: 30)
      box(sx - 1, y0 - 1, slab + 9, 8, y1 - y0 + 2, 2, cap)
      for v in pitches(y0 + 4, y1 - 8, 13) { box(sx + 6, v, slab + 3, 1, 7, 3, mix(wallTone, ink, 10)) }
      if !design.arcade { let x0 = max(w * 76 / 100, design.doorX + design.doorW / 2 + 15)
        if sx + 6 - x0 >= 12 { box(x0, d + 17, slab, sx + 6 - x0, 6, 9, wallTone, .stone, ao: 30)
          stack.joint(.init(x0 - 1, d + 16, slab + 9, sx + 8 - x0, 8, 2, cap, .stone), .init(x0 - 4, d + 15, slab, 8, 10, 15, cap, .stone),
                .init(x0 - 5, d + 14, slab + 15, 10, 12, 2, mix(stone, paper, 66), .stone)) } }
      stack.joint(.init(sx - 1, d + 15, slab + 11, 9, 9, 7, 0x4f7a50, .foliage), .init(sx + 1, d + 17, slab + 17, 5, 5, 3, 0x7fa25a, .foliage))
      guard !design.arcade, scaffoldFace != .front else { return }
      let doorLeft = design.doorX - design.doorW / 2, doorRight = design.doorX + design.doorW / 2, frontRight = design.crossWing ? design.wing.frontWidth : w
      let left = doorLeft - 14 - 8, right = frontRight - 8 - (doorRight + 14), width = min(46, max(left, right))
      guard width >= 26 else { return }
      let x = left >= right ? doorLeft - 14 - width : doorRight + 14
      awning(x, slab + plinth + design.doorH + 4, width) }
    private mutating func cupola(_ crown: Design.Crown) { let x = crown.x, y = crown.y, foot = crown.foot, copper = design.seed.isMultiple(of: 2)
      let dome: UInt32 = copper ? 0x5f9f8a : mix(slate, paper, 8), trim = mix(stone, paper, 60), drum = foot + 10
      box(x - 10, y - 10, foot, 20, 20, 10, mix(wall, stone, 25), .stone, ao: 30)
      box(x - 11, y - 11, drum - 2, 22, 22, 2, trim)
      octagon(x, y, drum, 8, 14, mix(wall, paper, 18))
      stack.joint(.init(x - 3, y + 7, drum + 3, 6, 2, 8, 0x607f91, .glass), .init(x + 7, y - 3, drum + 3, 2, 6, 8, 0x607f91, .glass))
      stack.posts(x: x, y: y, z: drum, rx: 8, ry: 8, size: 2, height: 14, timber, .wood)
      crownCap(x, y, drum + 14, 11, trim: trim, tint: dome, metal: copper, tall: false) }
    private mutating func spire(_ crown: Design.Crown, top: Int) { let x = crown.x, y = crown.y, base = crown.top - 2, lantern = top - 15
      octagon(x, y, base, 6, 4, brass, .metal)
      let shaft = max(0, lantern - (base + 4))
      for (n, half) in [3, 2, 1].enumerated() { let z = base + 4 + shaft * n / 3, h = base + 4 + shaft * (n + 1) / 3 - z
        box(x - half, y - half, z, half * 2 + 1, half * 2 + 1, h, n == 1 ? mix(slate, paper, 20) : slate, .slate) }
      box(x - 6, y - 6, lantern, 12, 12, 2, 0xe8a644, .metal)
      box(x - 4, y - 4, lantern + 2, 8, 8, 8, 0x8395a2, .glass, emission: 252, group: Mask.beacon)
      stack.posts(x: x, y: y, z: lantern + 2, rx: 5, ry: 5, size: 2, height: 8, brass, .metal)
      stack.courses(Self.spireCap, x: x, y: y, z: lantern) }
    private static let spireCap: [Voxels.Course] = [.init(10, 12, 12, 2, 0x805133, .metal), .init(12, 8, 8, 2, 0xe3a241, .metal), .init(14, 3, 3, 1, brass, .metal)]
    mutating func temporaryRoof(_ roof: RoofSpan) { if design.pitched { gable(roof, alongX: design.ridgeAlongX, rise: min(12, design.rise(of: roof)), overhang: 6, textured: false) } else {
        ledge(roof, depth: 5)
        box(roof.x, roof.y, roof.z + 2, roof.w, roof.d, 3, slate, .slate) } }
    mutating func risingShell(height: Int) {
      let h = max(plinth, height), top = slab + h, core = slab + plinth + (h - plinth) * 55 / 100, span = RoofSpan(x: 0, y: 0, w: w, d: d, z: core), sheeting = mix(wall, 0xbc9c6f, 58)
      box(0, 0, slab + plinth, w, d, core - slab - plinth, sheeting)
      for side in [false, true] { let length = side ? d : w
        for u in pitches(6, length, 15) { face(span, side, u, slab + plinth, 2, core - slab - plinth, depth: 2, mix(sheeting, paper, 31), .wood) } }
      for a in [4, w / 2, w - 9] { for b in [5, d - 9] { box(a, b, core, 5, 5, top - core, timber, .wood) } }
      for z in stride(from: top - 3, through: core, by: -40) { for b in [5, d - 9] { box(4, b, z, w - 8, 5, 4, 0xa58051, .wood) }
        for a in [4, w / 2, w - 9] { box(a, 5, z, 5, d - 9, 4, 0xa58051, .wood) } }
      barrier() }
    mutating func scaffold(_ site: Scaffold) { let z0 = slab + site.footingHeight, h = site.span, color: UInt32 = 0x8b8c82, deck: UInt32 = 0xb49b74, a = site.left, b = site.right, outer = site.outer
      func member(_ u: Int, _ v: Int, _ z: Int, _ width: Int, _ depth: Int, _ height: Int, _ color: UInt32, _ material: CityVoxelMaterial) -> Voxels.Block {
        let r = site.localRect(u, v, width, depth)
        return .init(r.x, r.y, z, r.w, r.d, height, color, material) }
      for x in [a, site.middle, b] { let towerTop = site.hasLift && x != a ? site.hoistBeamBottom + 4 : site.footingHeight + h + 10, column = towerTop - site.footingHeight
        stack.joint(member(x - 2, outer - 2, slab, 6, 6, site.footingHeight, stone, .stone), member(x, outer, z0, 3, 3, column, color, .metal), member(x, 0, z0, 3, 2, column, mix(color, ink, 24), .metal)) }
      if site.hasLift { let cap = slab + site.hoistBeamBottom
        for v in [0, outer] { stack.placeBlock(member(site.middle, v, cap, b - site.middle + 3, 3, 4, color, .metal)) }
        for u in [site.liftX, site.liftX + site.liftWidth - 2] {
          stack.joint(member(u - 1, 0, cap, 4, outer + 3, 4, color, .metal), member(u - 1, site.deckY + site.liftDepth / 2 - 2, cap - 2, 4, 4, 3, 0x4C5359, .metal)) } }
      for level in 1...site.levels { let top = slab + site.deckTop(level), deckZ = top - 3, below = z0 + h * (level - 1) / site.levels
        stack.joint(member(site.deckX, site.deckY, deckZ, site.deckWidth, site.deckFront - site.deckY, 3, deck, .wood), member(site.deckX, outer, top, site.deckWidth, 1, 1, timber, .wood),
              member(a, outer, top + 10, site.deckWidth - 3, 3, 3, color, .metal))
        let (lo, hi) = site.hasLift || level % 2 == 0 ? (a, site.middle) : (site.middle, b)
        for step in 0..<max(1, (hi - lo) / 5) { let x = lo + step * 5, z = below + max(0, deckZ - below) * (x - lo) / max(1, hi - lo)
          stack.placeBlock(member(x, outer + 1, z, 6, 2, 3, color, .metal)) } }
      for x in [a, a + 11] { stack.placeBlock(member(x, outer, slab, 2, 3, h + 6, deck, .wood)) }
      for z in pitches(z0 + 6, z0 + h, 8) { stack.placeBlock(member(a, outer, z, 13, 3, 2, deck, .wood)) } }
    mutating func barrier() { let width = min(62, max(18, w / 2)), x = design.doorX - width / 2, y = d + 2
      let rail = Scale.tapeHeightTexels
      for dx in [2, width - 5] { stack.joint(.init(x + dx - 2, y - 2, slab, 6, 6, 2, 0x68616b, .stone), .init(x + dx, y, slab + 2, 2, 2, rail, timber, .wood)) }
      box(x, y, slab + rail - 4, width, 2, 5, 0xe5ad50, .wood)
      for row in 0..<5 { for strip in pitches(row + 3, width, 11) { box(x + strip, y + 2, slab + rail - 4 + row, min(4, width - strip), 1, 1, ink, .matte) } } } } }
struct BuildingID: Hashable, Comparable, Sendable { let plotID: String, slot: Int
  static func < (lhs: Self, rhs: Self) -> Bool { (lhs.plotID, lhs.slot) < (rhs.plotID, rhs.slot) } }
struct RoomID: Hashable, Comparable, Sendable { let building: BuildingID, index: Int
  static func < (lhs: Self, rhs: Self) -> Bool { (lhs.building, lhs.index) < (rhs.building, rhs.index) } }
struct Room: Equatable, Sendable { let id: RoomID, floor, mass: Int, bay: SIMD2<Int>
  struct Windows: RandomAccessCollection, Equatable, Sendable { let firstIndex: Int
    var secondIndex: Int?
    var startIndex: Int { 0 }
    var endIndex: Int { secondIndex == nil ? 1 : 2 }
    subscript(index: Int) -> Int { precondition(indices.contains(index))
      return index == 0 ? firstIndex : secondIndex! } }
  var windows: Windows }
struct WindowSocket: Equatable, Sendable { let room: RoomID, side: Bool, position: Texel, width, height: Int, anchor: CityWorldAnchor }
struct RoofSocket: Equatable, Sendable { let anchor: CityWorldAnchor }
// Count bays in from the visible corner. Its two windows share a single room and emission group.
struct MasonryInventory: Sendable {
  struct Opening: Sendable { let mass, floor: Int, bay: SIMD2<Int>, side: Bool, position: Texel, width, height: Int, group: UInt16
    var sill: Int { position.z - height / 2 } }
  private(set) var openings: [Opening] = [], count = 0
  mutating func add(mass: Int, floor: Int, side: Bool, distanceFromCorner: Int, position: Texel, width: Int, height: Int) { let bay = side ? SIMD2(0, distanceFromCorner) : SIMD2(distanceFromCorner, 0)
    let corner = side && distanceFromCorner == 0 ? openings.last { $0.mass == mass && $0.floor == floor && !$0.side && $0.bay == .zero }?.group : nil
    if corner == nil { count += 1 }
    openings.append(.init(mass: mass, floor: floor, bay: bay, side: side, position: position, width: width, height: height, group: corner ?? UInt16(count))) } }
struct BuildingPlan: Sendable {
  struct PavilionIndex: Sendable { let slots: [SIMD2<Double>: Int]
    private let bounds: CGRect, district: CityDistrict, buildings: [BuildingSpec]
    func matches(_ plot: CityPlot) -> Bool { bounds == CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d) && district == CityAtlasLayout.kind(for: plot.node) && buildings == plot.buildings }
    let eraHost: Int?
    init(plot: CityPlot) {
      (bounds, district, buildings) = (plot.footprint, CityAtlasLayout.kind(for: plot.node), plot.buildings)
      var slots = Dictionary<SIMD2<Double>, Int>(minimumCapacity: plot.buildings.count), tallest: Int?
      for (slot, building) in plot.buildings.enumerated() {
        slots[.init(Double(building.ox), Double(building.oy))] = slot
        if tallest.map({ plot.buildings[$0].h < building.h }) ?? true { tallest = slot } }
      (self.slots, eraHost) = (slots, tallest) }
    func slot(for building: BuildingSpec) -> Int? { slots[SIMD2(Double(building.ox), Double(building.oy))] } }
  private(set) var index: PavilionIndex?
  let id: BuildingID, rooms: [Room]
  enum Form: Equatable, Sendable { case intact(Int), scaffold(Int), shell(RuinTier, Int), rubble }
  struct Look: Sendable { let state: SiteState.BuildingUse
    var ruin: RuinTier?, decay: Wear = 0, remodel = false
    func matchesGeometry(of other: Self) -> Bool {
      ruin == other.ruin && decay == other.decay && remodel == other.remodel
        && (state == other.state || state.acceptsOccupants && other.state.acceptsOccupants) } }
  struct Condition: Equatable, Sendable {
    var ruin: RuinTier? = nil, decay: Wear = 0, collapsed = Set<Int>(), progress: Int? = nil, course: UInt8 = 0, remodel = false
    var deckZ: CGFloat? = nil, crashed = false, court: CGRect? = nil
    func razed(_ footprint: CGRect) -> Bool { court?.intersects(footprint) == true }
    func tier(_ slot: Int) -> RuinTier? { collapsed.contains(slot) ? .collapsed : ruin }
    func damagedMass(_ rect: CGRect, z: CGFloat, bottom: Int = 0, height: @autoclosure () -> Int,
                     entrance: @autoclosure () -> CGFloat, tier: RuinTier?, part: CivicPart? = nil) -> Mass? {
      if razed(rect) { return .init(form: .rubble, footprint: .null, solids: [], civicPart: part) }
      if decay.footingsOnly { return .init(form: .rubble, footprint: rect, solids: [], civicPart: part) }
      guard StructuralDamage.collapsed(tier, decay, crashed: crashed) else { return nil }
      let top = Ruins.shellTop(bottom: bottom, eave: bottom + height(), wear: decay) - bottom
      return .init(form: .shell(tier ?? .collapsed, top), footprint: rect,
                   solids: BuildingPlan.walls(rect, z: z, top: top, entrance: entrance()), civicPart: part) } }
  enum CivicPart: Equatable, Sendable { case hall(Int), silo, landmark(CivicLandform.Group) }
  struct CivicTopology: Equatable, Sendable { let archetype: CivicArchetype, landform: CivicLandform.Identity }
  struct Mass: Equatable, Sendable { let form: Form, footprint: CGRect, solids: [CityWorldBox], civicPart: CivicPart?
    init(form: Form, footprint: CGRect, solids: [CityWorldBox], civicPart: CivicPart? = nil) {
      (self.form, self.footprint, self.solids, self.civicPart) = (form, footprint, solids, civicPart) }
    var bounds: CityWorldBox? { BuildingPlan.envelope(solids) } }
  static func envelope(_ solids: [CityWorldBox]) -> CityWorldBox? {
    guard let first = solids.first else { return nil }
    return solids.dropFirst().reduce(first) { $0.union($1) } }
  // Four edge walls, with the front wall split around the walk-in opening.
  static func walls(_ r: CGRect, z: CGFloat, top: Int, entrance x: CGFloat) -> [CityWorldBox] {
    let t: CGFloat = 0.35, gap = min(0.6, r.width * 0.42), offset = max(0, r.width / 2 - gap - 0.1)
    let center = r.midX + (x - r.midX).clamped(to: -offset...offset), left = center - gap, right = center + gap
    // The weather sides fail first: tall rear walls stay visible behind a low, uneven street front.
    let h = z + Scale.world(top), east = z + Scale.world(top * 3 / 5), west = z + Scale.world(top / 2), low = z + Scale.world(top / 4)
    return [.init(x: r.minX, y: r.minY, w: r.width, d: t, z0: z, z1: h),
            .init(x: r.minX, y: r.minY + t, w: t, d: r.height - 2 * t, z0: z, z1: h),
            .init(x: r.maxX - t, y: r.minY + t, w: t, d: r.height - 2 * t, z0: z, z1: east),
            .init(x: r.minX, y: r.maxY - t, w: left - r.minX, d: t, z0: z, z1: west),
            .init(x: right, y: r.maxY - t, w: r.maxX - right, d: t, z0: z, z1: low)] }
  private(set) var apertures: [WindowSocket], roofSockets: [RoofSocket]
  private(set) var physicalBounds: CityWorldBox, form: Form, solids: [CityWorldBox], masses: [Mass]
  let pavilion: Pavilion.Masonry?, civicTopology: CivicTopology?
  func matches(civicPlot plot: CityPlot) -> Bool {
    guard let civicTopology else { return false }
    return plot.isCivic && civicTopology == .init(archetype: plot.civicArchetype, landform: plot.civicLandform.identity) }
  // Keep the immutable inventory and local heights. Only the installed
  // sockets and collision envelopes belong in the camera's world space.
  func onDeck(_ plane: DeckPlane) -> Self {
    let base = physicalBounds.minZ, dz = plane.z - base
    func translate(_ b: CityWorldBox) -> CityWorldBox { b.offsetBy(dx: 0, dy: 0, dz: dz) }
    func socket(_ p: CityWorldAnchor) -> CityWorldAnchor {
      .init(x: p.x, y: p.y, z: plane.height(p.cityFoot) + (p.z - base))
    }
    var moved = self
    moved.physicalBounds = translate(physicalBounds)
    moved.masses = masses.map { .init(form: $0.form, footprint: $0.footprint, solids: $0.solids.map(translate), civicPart: $0.civicPart) }
    moved.solids = moved.masses.flatMap(\.solids)
    moved.roofSockets = roofSockets.map { .init(anchor: socket($0.anchor)) }
    moved.apertures = apertures.map { .init(room: $0.room, side: $0.side, position: $0.position, width: $0.width,
                                     height: $0.height, anchor: socket($0.anchor)) }
    return moved
  }
  private(set) var look: Look, era: SiteState.Era, roof: Pavilion.RoofLayout?, telemetryRoof: Bool
  mutating func update(form: Form, bounds: CityWorldBox, solids: [CityWorldBox], look: Look, era: SiteState.Era, roof: Pavilion.RoofLayout?, telemetryRoof: Bool) {
    (self.form, physicalBounds, self.solids, self.look, self.era, self.roof, self.telemetryRoof) = (form, bounds, solids, look, era, roof, telemetryRoof) }
  var operational: Bool { if case .intact = form { look.ruin == nil && look.state == .allocated } else { false } }
  var roomCapacity: Int { operational ? rooms.count : 0 }
  var scaffold: Pavilion.Scaffold? { guard case .scaffold = form, let pavilion else { return nil }
    return Pavilion.scaffold(for: pavilion.design, state: look.state, height: pavilion.height, complete: pavilion.complete, era: era, remodel: look.remodel) }
  init(id: BuildingID, inventory: MasonryInventory, origin: CityWorldAnchor, roofSockets: [RoofSocket],
       physicalBounds: CityWorldBox, pavilion: Pavilion.Masonry? = nil, form: Form? = nil, solids: [CityWorldBox]? = nil, masses: [Mass] = [],
       civicTopology: CivicTopology? = nil, look: Look, era: SiteState.Era = .idle, roof: Pavilion.RoofLayout? = nil, telemetryRoof: Bool = false) {
    (self.id, self.pavilion, self.roofSockets, self.physicalBounds) = (id, pavilion, roofSockets, physicalBounds)
    self.civicTopology = civicTopology
    self.form = form ?? .intact(Scale.texels(physicalBounds.maxZ - physicalBounds.minZ))
    (self.solids, self.masses, self.look, self.era, self.roof, self.telemetryRoof) = (solids ?? [physicalBounds], masses, look, era, roof, telemetryRoof)
    var rooms = [Room]()
    rooms.reserveCapacity(inventory.count)
    let apertures = inventory.openings.enumerated().map { i, opening in let index = Int(opening.group) - 1, room = RoomID(building: id, index: index)
      if index == rooms.count { rooms.append(.init(id: room, floor: opening.floor, mass: opening.mass, bay: opening.bay, windows: .init(firstIndex: i))) } else { rooms[index].windows.secondIndex = i }
      return WindowSocket(room: room, side: opening.side, position: opening.position, width: opening.width, height: opening.height, anchor: origin.offset(texels: opening.position)) }
    (self.rooms, self.apertures) = (rooms, apertures) }
  static func completedRoomCount(for plot: CityPlot, visible: [BuildingPlan]) -> Int { if plot.isCivic { return CityVoxelCivic.inventory(plot.civicArchetype).count }
    var next = 0
    return plot.buildings.enumerated().reduce(0) { count, pair in let (slot, building) = pair, current = next < visible.count && visible[next].id.slot == slot ? visible[next] : nil
      if current != nil { next += 1 }
      if let current, current.pavilion?.complete == true { return count + current.rooms.count }
      let design = current?.pavilion?.design ?? Pavilion.Design(plot: plot, building: building, slot: slot)
      return count + Pavilion.Masonry.completedRoomCount(design: design, building: building) } }
  static func plans(for plot: CityPlot, ruin: RuinTier?, reusing previous: [BuildingPlan] = [],
                    condition: Condition? = nil, era: SiteState.Era = .idle) -> [BuildingPlan] {
    let condition = condition ?? .init(ruin: ruin)
    if plot.isCivic { return [CityVoxelCivic.plan(for: plot, condition: condition)] }
    let old = previous.first.flatMap { $0.id.plotID == plot.id && $0.index?.matches(plot) == true ? $0.index : nil }
    let index = old ?? PavilionIndex(plot: plot)
    var plans: [BuildingPlan] = []
    plans.reserveCapacity(plot.buildings.count)
    var next = 0
    for (slot, building) in plot.buildings.enumerated() {
      while old != nil && next < previous.count && previous[next].id.slot < slot { next += 1 }
      guard condition.court?.intersects(building.footprint(at: plot.footprint.origin)) != true else { continue }
      let existing = old != nil && next < previous.count && previous[next].id.slot == slot ? previous[next] : nil
      var plan = Pavilion.plan(for: plot, building: building, slot: slot, condition: condition, era: era, host: index.eraHost == slot, previous: existing)
      plan.index = index
      plans.append(plan) }
    return plans }
  func appendLights(to lights: inout [CityPixelLight], emission: RoomEmissionMask) { guard emission.hasRooms, emission.light.isOn else { return }
    let power = Float(emission.light.amount) * 0.32
    var faces = 0
    for socket in apertures where emission.contains(socket.room.index + 1) { let face = socket.side ? 2 : 1
      guard faces & face == 0 else { continue }
      let p = XYZ(socket.position) + (socket.side ? XYZ(18, 0, 0) : XYZ(0, 18, 0))
      lights.append(.init(position: p, color: emission.roomTint, radius: p.z < 72 ? 94 : 70, intensity: power))
      faces |= face; if faces == 3 { break } } } }
extension CityWorldAnchor { func offset(texels p: Texel) -> Self { .init(x: x + Scale.world(p.x), y: y + Scale.world(p.y), z: z + Scale.world(p.z)) } }
// Group zero passes through. Rooms are one-based and hardware counts down from UInt16.max.
struct RoomEmissionMask: Hashable, Sendable {
  struct Material: Hashable, Sendable { var heat = 0, stalled = false, owner = false, running = false, warning = 0
    fileprivate var heatLight: CityWindowLight { .init(darkness: Double(heat) / 4) }
    var warm: UInt32 { stalled ? 0xa3bac4 : heatLight.color(reflective: 0xffcf8a, warm: 0xffa851) } }
  static let lantern = UInt16.max, ownerLamp = lantern - 1, indicator = lantern - 2, fins = lantern - 3, door = lantern - 4, beacon = lantern - 5, transom = lantern - 6
  static let empty = Self(plan: nil, powered: false, light: .init(darkness: 0))
  let light: CityWindowLight, roomTint: UInt32
  private(set) var material: Material
  private let words: [UInt64], roomBoost: Int
  var hasRooms: Bool { !words.isEmpty }
  var litCount: Int { words.reduce(0) { $0 + $1.nonzeroBitCount } }
  var hardwareOnly: Self { .init(plan: nil, powered: true, light: light, material: material) }
  // Changes to roof hardware must not invalidate facade stamps.
  var glazingOnly: Self { guard hasRooms else { return .empty }
    var mask = self
    mask.material = Material()
    return mask }
  init(plan: BuildingPlan?, occupied: Set<RoomID> = [], powered: Bool, light: CityWindowLight, material: Material = Material(), busy: Float = 0) {
    (self.light, self.material) = powered ? (light, material) : (CityWindowLight(darkness: 0), Material())
    var bits: [UInt64] = [], tint = material.warm, boost = 0
    if powered, let plan, plan.operational || (plan.look.remodel && plan.scaffold != nil), !plan.rooms.isEmpty {
      let count = plan.rooms.count
      if plan.pavilion != nil {
        let fill = min(1, max(0, busy)), lit = Int((Float(count) * fill).rounded(.up))
        if lit > 0 {
          bits = Array(repeating: UInt64.max, count: lit / 64)
          if lit % 64 != 0 { bits.append((UInt64(1) << (lit % 64)) - 1) }
          tint = CityWindowLight.roomTint(busy: fill)
          boost = 51 + Int((48 * fill).rounded()) }
      } else { for room in plan.rooms where occupied.contains(room.id) {
        if bits.isEmpty { bits = Array(repeating: 0, count: (count + 63) / 64) }
        bits[room.id.index >> 6] |= 1 << (room.id.index & 63) } } }
    (words, roomTint, roomBoost) = (bits, bits.isEmpty ? 0 : tint, boost) }
  func contains(_ group: Int) -> Bool { let i = group - 1
    return i >= 0 && i >> 6 < words.count && words[i >> 6] & (1 << (i & 63)) != 0 }
  func color(_ group: Int, reflective: UInt32) -> UInt32 {
    typealias Enamel = SiteState.Enamel
    func tint(_ pigment: UInt32) -> UInt32 { light.color(reflective: reflective, warm: pigment) }
    switch UInt16(group) {
    case Self.fins: return material.heatLight.color(reflective: reflective, warm: Enamel.heat)
    case Self.indicator: return material.running && !material.stalled ? Enamel.fan : reflective
    case Self.door: return material.running ? Enamel.door : reflective
    case Self.ownerLamp: return material.owner ? tint(Enamel.owner) : reflective
    case Self.lantern, Self.beacon: return tint(material.stalled ? Enamel.stalled : Enamel.fan)
    case Self.transom: return material.running ? tint(Enamel.fan) : reflective
    default: return contains(group) ? light.floored(2).color(reflective: reflective, warm: roomTint) : reflective } }
  func emission(_ group: Int, maximum: UInt8) -> UInt8 { let intensity: Int
    switch UInt16(group) {
    case 0: return maximum
    case Self.fins, Self.door: return 0
    case Self.indicator: return material.running && !material.stalled ? maximum : 0
    case Self.ownerLamp: intensity = material.owner ? Int(maximum) : 0
    case Self.transom: intensity = material.running ? Int(maximum) : 0
    case Self.beacon, Self.lantern: intensity = material.stalled ? 35 : Int(maximum)
    default: guard contains(group) else { return 0 }
      intensity = min(255, Int(maximum) + roomBoost) }
    return (contains(group) ? light.floored(1) : light).emission(material.warning > 0 ? intensity * material.warning / 8 : intensity) } }
