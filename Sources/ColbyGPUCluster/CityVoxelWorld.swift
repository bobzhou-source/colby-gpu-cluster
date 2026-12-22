import SwiftUI
typealias Voxels = CityVoxelStack
typealias VoxelKit = [Voxels.Block]
typealias XYZ = SIMD3<Float>
typealias Texel = SIMD3<Int>
private typealias Props = CityVoxelProps
private typealias Scale = CityScale
private typealias Model = CityScale.Prop
private typealias Ink = Voxels.Paint
private typealias Iso = IsoProjection
private typealias River = CityScape
private typealias Boat = CityVoxelWatercraft
private typealias Port = CityVoxelWaterfront
private typealias Field = CityTerrainField
private typealias Bridge = CityBridge
private typealias Water = CityWaterline
func pitches(_ start: Int, _ end: Int, _ pitch: Int) -> StrideTo<Int> { stride(from: start, to: end, by: pitch) }
extension Voxels {
  struct Paint: Sendable, Equatable, ExpressibleByIntegerLiteral { let color: UInt32, material: CityVoxelMaterial, glow: UInt8, group: UInt16
    init(_ color: UInt32, _ material: CityVoxelMaterial = .matte, _ glow: UInt8 = 0, _ group: UInt16 = 0) { (self.color, self.material, self.glow, self.group) = (color, material, glow, group) }
    init(integerLiteral value: UInt32) { self.init(value) }
    static func metal(_ c: UInt32) -> Self { Self(c, .metal) }
    static func timber(_ c: UInt32) -> Self { Self(c, .wood) }
    static func glass(_ c: UInt32, _ e: UInt8 = 0) -> Self { Self(c, .glass, e) }
    static func stone(_ c: UInt32) -> Self { Self(c, .stone) }
    static func leaf(_ c: UInt32) -> Self { Self(c, .foliage) } }
  mutating func paint(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ p: Paint) { box(x, y, z, w, d, h, p.color, material: p.material, emission: p.glow, emissionGroup: p.group) }
  mutating func lay(_ p: Paint, _ boxes: (Int, Int, Int, Int, Int, Int)...) { for (x, y, z, w, d, h) in boxes { paint(x, y, z, w, d, h, p) } }
  /// Ordered relative box recipes. A socket translation applies to the entire kit, not its extents.
  typealias Piece = (Int, Int, Int, Int, Int, Int, Paint)
  mutating func place(_ parts: Piece..., x: Int = 0, y: Int = 0, z: Int = 0) { place(parts, x: x, y: y, z: z) }
  private mutating func place(_ parts: [Piece], x: Int, y: Int, z: Int) { for (u, v, t, w, d, h, p) in parts { paint(x + u, y + v, z + t, w, d, h, p) } }
  typealias Facet = (Int, Int, Int, Int, Int, Int, Paint, XYZ?)
  mutating func facets(_ first: Facet, _ second: Facet) {
    func emit(_ face: Facet) { let (x, y, z, w, d, h, p, normal) = face
      box(x, y, z, w, d, h, p.color, material: p.material, emission: p.glow, emissionGroup: p.group, normal: normal) }
    emit(first)
    emit(second) }
  static func kit(_ parts: Piece...) -> Self { sculpt { $0.place(parts, x: 0, y: 0, z: 0) } }
  mutating func layers(_ x: Int, _ y: Int, _ w: Int, _ d: Int, _ bands: (Int, Int, Paint)...) { for (z, h, p) in bands { paint(x, y, z, w, d, h, p) } }
  struct Block: Sendable { let x, y, z, w, d, h: Int, color: UInt32, material: CityVoxelMaterial, glow: UInt8, group: UInt16
    init(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32, _ material: CityVoxelMaterial = .matte, glow: UInt8 = 0, group: UInt16 = 0) {
      (self.x, self.y, self.z, self.w, self.d, self.h, self.color, self.material, self.glow, self.group) = (x, y, z, w, d, h, color, material, glow, group) } }
  mutating func placeBlock(_ p: Block, x: Int = 0, y: Int = 0, z: Int = 0, mirror: Bool = false) {
    box(x + p.x, y + (mirror ? -p.y - p.d : p.y), z + p.z, p.w, p.d, p.h, p.color, material: p.material, emission: p.glow, emissionGroup: p.group) }
  // Fixed arity keeps moving parts off the heap; draw order breaks depth ties.
  mutating func joint(_ a: Block, _ b: Block, _ c: Block? = nil) {
    placeBlock(a)
    placeBlock(b)
    if let c { placeBlock(c) } }
  mutating func stamp(_ parts: [Block], x: Int = 0, y: Int = 0, z: Int = 0, mirror: Bool = false) {
    for p in parts { placeBlock(p, x: x, y: y, z: z, mirror: mirror) } }
  mutating func posts(x: Int = 0, y: Int = 0, z: Int, rx: Int, ry: Int, size: Int, height: Int, _ color: UInt32, _ material: CityVoxelMaterial = .metal) {
    Self.corners(x: (-ry, ry - size), y: (-rx, rx - size)) { v, u in box(x + u, y + v, z, size, size, height, color, material: material) } }
  static func roundRows(_ radius: Int, step: Int, _ visit: (Int, Int) -> Void) { for y in pitches(-radius, radius, step) {
      let mid = Double(y) + Double(min(step, radius - y)) * 0.5
      let half = Int((Double(radius * radius) - mid * mid).squareRoot().rounded())
      if half > 0 { visit(y, half) } } }
  fileprivate mutating func roundCourse(_ radius: Int, z: Int, height: Int, _ paint: Paint) {
    Self.roundRows(radius, step: 2) { y, half in self.paint(-half, y, z, 2 * half, min(2, radius - y), height, paint) } }
  static func bevelRows(_ radius: Int, cut: Int, step: Int, _ visit: (Int, Int, Int, Int) -> Void) {
    for y in pitches(-radius, radius, step) { let depth = min(step, radius - y), edge = max(abs(y), abs(y + depth))
      visit(y, depth, min(radius, cut - edge), edge) } }
  static func sculpt(_ s: consuming Self = .init(), _ draw: (inout Self) -> Void) -> Self { draw(&s)
    return s }
  fileprivate static func prop(_ size: CityScale.Extent, _ draw: (inout Self, Int, Int, Int, Int, Int) -> Void) -> Self { let w = size.lengthTexels, d = size.widthTexels
    return sculpt { draw(&$0, -w / 2, -d / 2, w, d, size.heightTexels) } } }
func scanTiles(_ columns: Int, _ rows: Int, from start: (x: Int, y: Int) = (0, 0), step: Int = 1, _ visit: (Int, Int) -> Void) {
  for y in pitches(start.y, rows, step) { for x in pitches(start.x, columns, step) { visit(x, y) } } }
enum CityVoxelProps {
  private static let steel = Ink.metal(iron), edge = Ink.metal(ironEdge), bronze = Ink.metal(brass), plank = Ink.timber(wood), oak = Ink.timber(woodEdge), grain = Ink.timber(endGrain)
  static let iron: UInt32 = 0x34363D, ironEdge: UInt32 = 0x53545C, brass: UInt32 = 0xA47849, wood: UInt32 = 0xB47B4D, woodEdge: UInt32 = 0xC6945D, endGrain: UInt32 = 0x825137
  static let barricadeLength = Scale.humanShoulderTexels * 4, barricadeDepth = Scale.humanShoulderTexels + 4
  static let barricadeHeight = Scale.tapeHeightTexels + 6, barricadeConeX = barricadeLength / 2 + 5, barricadeConeY = 4
  static func hazardBarricade(beaconOn: Bool) -> Voxels { .sculpt { s in let r = barricadeLength / 2, top = barricadeHeight - 6
    for x in [-r + 6, r - 9] { for i in 0..<4 { let d = barricadeDepth / 2 - i
        let z = top * i / 4, h = top * (i + 1) / 4 - z
        s.place((x, -d, z, 3, 3, h, grain), (x, d - 3, z, 3, 3, h, plank)) }
      s.paint(x, -4, 8, 3, 8, 2, oak) }
    s.paint(-r, -2, top - 6, barricadeLength, 4, 6, plank)
    for row in 0..<6 { for (i, x) in pitches(-r - 8 + row, r, 4).enumerated() { let a = max(-r, x)
        s.paint(a, 1, top - 6 + row, min(r, x + 4) - a, 2, 1, .timber(i % 2 == 0 ? 0xD86531 : 0xEEE2C4)) } }
    s.place((-3, -3, 0, 6, 6, 2, steel), (-2, -2, 2, 4, 4, 3, .glass(0xFFAA39, beaconOn ? 245 : 70)), (-1, -1, 5, 2, 2, 1, .glass(0xF9C35C, beaconOn ? 255 : 96)), x: r - 7, z: top)
    s.place((-6, -6, 0, 12, 12, 2, steel), (-4, -4, 2, 8, 8, 3, 0xE97831), (-3, -3, 5, 6, 6, 3, 0xE97831), (-2, -2, 8, 4, 4, 2, 0xEEE2C4), (-1, -1, 10, 2, 2, 3, 0xE97831), x: barricadeConeX, y: barricadeConeY) } }
  static let constructionCraneFoot = Scale.humanShoulderTexels * 2, constructionCraneHeight = Scale.humanHeightTexels * 4
  static func constructionCrane() -> Voxels { .sculpt { s in let r = constructionCraneFoot / 2, boom = constructionCraneHeight - 12, gold = Ink.metal(0xBC8C44), dark = Ink.metal(0x715E4B)
    s.place((-r, -r, 0, r * 2, r * 2, 3, steel), (-7, -7, 3, 14, 14, 3, dark))
    s.posts(z: 6, rx: 5, ry: 5, size: 2, height: boom - 5, gold.color)
    for z in pitches(8, boom - 8, 12) { for y in [-5, 3] { s.paint(-5, y, z, 10, 2, 2, dark)
        for k in [0, 2, 4, 6] { s.paint(k - 5, y, z + k + 2, 3, 2, 3, gold) } } }
    s.place((-8, -6, -9, 13, 12, 4, steel), (-6, 0, -5, 12, 7, 8, .glass(0x54747D)), (-7, -1, 3, 14, 9, 2, dark), z: boom)
    for y in [-4, 2] { s.lay(gold, (-17, y, boom + 4, 59, 2, 2), (-17, y, boom + 10, 59, 2, 2))
      for x in pitches(-16, 42, 8) { s.place((x, y, 5, 2, 2, 5, dark), (x + 2, y, 7, 4, 2, 2, gold), z: boom) } }
    s.place((-17, -5, -2, 9, 10, 6, .stone(0x676671)), (32, -2, 1, 6, 4, 3, dark), (34, -1, -24, 2, 2, 25, edge), (33, -2, -28, 5, 4, 4, gold), z: boom) } }
  static let hoistHeadroom = Scale.humanHeightTexels + 5
  static func scaffoldCradle(width w: Int, depth d: Int, rider: Voxels? = nil) -> Voxels { .sculpt { s in let a = -w / 2, b = -d / 2, ends = [a, a + w - 2]
    s.paint(a, b, -4, w, d, 2, steel)
    for x in pitches(0, w, 4) { s.paint(a + x, b + 1, -2, min(4, w - x), d - 2, 2, x % 8 == 0 ? plank : oak) }
    if let rider { s.add(rider, at: .zero, reversed: false) }
    for y in [b, b + d - 1] { s.lay(edge, (a, y, -2, w, 1, 2), (a, y, 10, w, 1, 2))
      for x in ends { s.place((x, y, 0, 2, 1, 10, edge), (x, y, 7, 2, 1, 2, .metal(0xB88A4B))) } }
    for x in ends { s.place((x, -2, 0, 2, 4, 3, steel), (x, b, 10, 2, d, 2, edge), (x, -1, 3, 2, 2, hoistHeadroom - 3, .metal(0x81919B))) } } }
  static func scaffoldCables(width w: Int, height h: Int) -> Voxels { .kit((-w / 2, -1, -1, 2, 2, h + 1, .metal(0x81919B)), (w / 2 - 2, -1, -1, 2, 2, h + 1, .metal(0x81919B))) }
  private static let lanternGlassZ = Model.streetLamp.heightTexels - 20, lanternGlassHeight = 10
  static let lanternLightHeight = Float(Scale.world(lanternGlassZ + lanternGlassHeight / 2)), lanternLightColor: UInt32 = 0xFFC779, campTentSites = [(-88, -32), (90, -22), (34, 87), (112, 58), (-88, 90), (7, -126)]
  static let abyssLampColor: UInt32 = 0x76EEC0
  private static let tentColors: [UInt32] = [0xD68765, 0x77A7A3, 0xC6A267]
  static let campBackpackPivot = (20, 12), campBenchPivots = [(25, -23), (-16, 25)], campThermosPivot = (19, -14), campBedrollPivot = (44, 21)
  static func campHearth() -> Voxels { .sculpt { s in
    for (x, y) in [(5, -1), (2, 4), (-5, 4), (-8, -1), (-5, -7), (2, -7)] { s.place((0, 0, 0, 3, 3, 2, .stone(0xA39C8D)), (1, 0, 2, 2, 2, 1, .stone(0xC1B4A1)), x: x, y: y) }
    s.place((-5, -1, 0, 10, 2, 2, .timber(0x58483E)), (-1, -5, 2, 2, 10, 2, .timber(0x6B5141))) } }
  static let campfireCoalsThreshold = 0.35, campfireCoalHeight = Scale.world(5), campfireSocket = XYZ(23, 8, 5)
  static func campfireCoals() -> Voxels { .sculpt(campHearth()) { s in
    s.place((-3, -2, 2, 6, 5, 2, 0x4C302B), (-2, -2, 4, 5, 4, 1, Ink(0x8F3525, .matte, 126)), (-2, 1, 5, 2, 1, 1, Ink(0xE05B26, .matte, 206)), (1, -2, 5, 2, 1, 1, Ink(0xFFAD41, .matte, 230))) } }
  static func campTent(index: Int, occupied: Bool = false) -> Voxels { .prop(Model.campTent) { s, x, y, w, d, h in
    let canvas = tentColors[index % 3], lifts = (h - 2) / 2, cloth = Ink(canvas, .matte, occupied ? 32 : 0), flap = Ink(occupied ? 0xFFB861 : 0x424A49, .matte, occupied ? 210 : 0)
    s.place((x, y, 0, w, d, 1, 0xA69C77), (x + 2, y + 2, 1, w - 4, d - 4, 1, Ink(canvas)))
    for lift in 0..<lifts { let half = 1 + (d / 2 - 3) * (lifts - 1 - lift) / (lifts - 1), z = 2 + lift * 2, opening = half / 2
      s.paint(x + 2, -half, z, w - 4, 2 * half, 2, cloth)
      if half >= 5 { s.paint(x + w - 3, -opening, z, 1, 2 * opening, 2, flap) } }
    s.paint(x, -1, h - 2, w, 2, 2, grain)
    let pack = Model.campBackpack, (px, py) = campBackpackPivot, left = px - pack.lengthTexels / 2, back = py - pack.widthTexels / 2
    s.place((left, back, 0, pack.lengthTexels, pack.widthTexels, pack.heightTexels - 1, 0x9B5C53), (left + 1, back, pack.heightTexels - 1, pack.lengthTexels - 2, pack.widthTexels, 1, 0xBC7564)) } }
  static func campBench(index: Int) -> Voxels { .prop(Model.campLogBench) { s, x, y, w, d, seat in
    s.place((x + 1, y + 1, 0, w - 2, d - 2, seat - 1, oak), (x, y, 1, w, d, seat - 2, grain), (x, y + 1, seat - 1, w, d - 2, 1, plank))
    if index == 1 { let mug = Model.campMug
      s.lay(0xDED2B6, (x + w - 4, -1, seat, mug.lengthTexels - 1, mug.widthTexels, mug.heightTexels), (x + w - 2, 0, seat + 1, 1, 1, 1)) } } }
  static func campThermos() -> Voxels { .kit((-1, -1, 0, 2, 2, 3, .metal(0x698F83)), (-1, -1, 3, 2, 2, 1, .metal(0x94B6A2))) }
  static func campBedroll() -> Voxels { .kit((-7, -4, 0, 14, 8, 2, 0x719A8D), (-5, -4, 2, 10, 8, 1, 0x94B6A2), (-1, -5, 1, 2, 10, 2, 0x5C7469)) }
  static func lantern(emission e: UInt8, blackedOut off: Bool = false, abyssal: Bool = false, bend: Float = 0, glass: Float = 1) -> Voxels {
    let upright: Voxels = .sculpt { s in
    let g = lanternGlassZ, h = lanternGlassHeight, pane = Ink.glass(off ? 0x575759 : abyssal ? abyssLampColor : lanternLightColor, e)
    s.place((-6, -6, 0, 12, 12, 2, .stone(0x777079)), (-4, -4, 2, 8, 8, 3, steel), (-3, -3, 5, 6, 6, 7, edge), (-2, -2, 12, 4, 4, g - 21, steel), (1, -1, 16, 1, 2, g - 29, edge))
    s.place((-3, -3, -10, 6, 6, 3, bronze), (-4, -4, -7, 8, 8, 3, steel), (-5, -5, -4, 10, 10, 2, bronze), (-7, -7, -2, 14, 14, 2, steel), (-6, -6, 0, 12, 12, h, .glass(off ? 0x494950 : abyssal ? 0x458B74 : 0xD28E50, e / 2)), z: g)
    s.posts(z: g, rx: 7, ry: 7, size: 2, height: h, iron)
    let paneRise = Int(Float(h - 4) * glass)
    s.lay(pane, (-3, 6, g + 2, 6, 1, paneRise), (6, -3, g + 2, 1, 6, paneRise))
    s.place((-8, -8, 0, 16, 16, 2, edge), (-6, -6, 2, 12, 12, 2, Ink(iron, .slate)), (-4, -4, 4, 8, 8, 2, Ink(iron, .slate)), (-3, -3, 6, 6, 6, 2, edge), (-1, -1, 8, 2, 2, 2, bronze), z: g + h) }
    return upright.bent(hinge: 3, angle: bend)
  }
  static func bench() -> Voxels { .prop(Model.bench) { s, x, y, w, d, h in let z = Scale.benchSeatHeightTexels
    for end in [x + 3, x + w - 6] { s.place((0, 0, 0, 3, 3, 1, edge), (0, d - 3, 0, 3, 3, 1, edge), (0, 1, 1, 3, 2, z - 3, steel),
          (0, d - 2, 1, 3, 2, h - 2, steel), (0, 1, z - 3, 3, d - 2, 1, steel), (0, 1, z, 2, 2, 4, steel), (0, 1, z + 3, 2, d - 2, 1, edge), x: end, y: y) }
    for i in 0..<3 { s.paint(x, y + i * 3, z - 2, w, 2, 2, i == 0 ? oak : plank) }
    s.place((x, y + d - 3, h - 6, w, 2, 2, plank), (x, y + d - 2, h - 2, w, 2, 2, oak)) } }
  static func planter(variant: Int, wilted: Bool = false) -> Voxels { .prop(Model.planter) { s, x, y, w, d, height in let soil = height - 6
    s.place((x + 3, y + 3, 0, w - 6, d - 6, 2, .stone(0x774F40)), (x + 2, y + 2, 2, w - 4, d - 4, soil - 4, .stone(0xB37957)),
          (x, y, soil - 2, w, d, 1, .stone(0x875749)), (x, y, soil - 1, w, d, 1, .stone(0xCF9774)), (x + 2, y + 2, soil, w - 4, d - 4, 1, Ink(0x554537, .meadow)))
    for (i, (x, y)) in [(-4, -2), (0, 1), (3, -3), (2, 4)].enumerated() { if wilted { s.place((0, 0, 1, 2, 2, 2, .leaf(0x786849)), (i % 2 == 0 ? 1 : -3, 0, 2, 3, 2, 1, .leaf(0x967B50)), x: x, y: y, z: soil) } else {
        let h = 2 + (variant + i) % 4, bloom: UInt32 = i == variant % 4 ? 0xDB9A9E : i == (variant + 2) % 4 ? 0xE9C46A : 0xA7B96D
        s.place((0, 0, 1, 1, 1, h, .leaf(0x3C6049)), (-2, -1, 1, 3, 3, max(1, h - 2), .leaf(0x4C714C)), (0, -2, h / 2 + 1, 3, 2, 2, .leaf(0x5E844C)), (-2, 0, h / 2 + 2, 2, 3, 1, .leaf(0x78974F)),
                (-1, -1, h, 2, 2, 1, .leaf(0x93AB58)), (0, 0, h, 2, 1, 1, .leaf(bloom)), (i % 2 == 0 ? -2 : 1, 1, h - 1, 1, 1, 1, .leaf(bloom)), x: x, y: y, z: soil) } }
    if !wilted { s.lay(.leaf(0x5E844C), (x, -3, soil - 3, 1, 3, 4), (-2 + variant, y + d - 1, soil - 4, 4, 1, 5)); s.lay(.leaf(0x78974F), (x, -2, soil - 5, 1, 1, 3), (-1 + variant, y + d - 1, soil - 1, 2, 1, 1)) } } }
  static func hydrant() -> Voxels { let red = Ink.metal(0xB65B4B), cap = Ink.metal(0xD08065)
    return .kit((-5, -5, 0, 10, 10, 2, .metal(0x79473F)), (-3, -3, 2, 6, 6, 5, red), (-4, -4, 6, 8, 8, 2, cap), (-3, -3, 8, 6, 6, 1, red), (-1, -1, 9, 2, 2, 1, bronze), (2, -2, 4, 2, 4, 3, red),
          (-2, 2, 4, 4, 2, 3, red), (4, -2, 4, 1, 4, 3, cap), (-2, 4, 4, 4, 1, 3, cap)) }
  static let signalFootTexels = 6, signalMastTopTexels = 82, signalArmZTexels = 76, signalHousingWidthTexels = 7, signalHousingBottomTexels = 56
  private static let lenses: [(aspect: CityTrafficControl.Aspect, z: Int, dark: UInt32)] = [ (.red, 70, 0x4A2321), (.yellow, 64, 0x4A3A1D), (.green, 58, 0x1E3A2B)]
  static var signalLightHeight: Float { Float(Scale.world(lenses[1].z + 2)) }
  static let stopFootTexels = 4, stopSignTopTexels = 40, stopFaceTexels = 13
  static func signalColor(_ a: CityTrafficControl.Aspect) -> UInt32 { a == .green ? 0x3EE07A : a == .yellow ? 0xFFB43A : 0xFF3B30 }
  static func signalMast() -> Voxels { let r = signalFootTexels / 2, z = signalMastTopTexels
    return .kit((-r, -r, 0, 2 * r, 2 * r, 3, .stone(0x86828B)), (-2, -2, 3, 4, 4, z - 3, steel), (1, -2, 6, 1, 1, z - 9, edge), (-2, -2, z - 9, 4, 4, 1, edge), (-2, -2, z, 4, 4, 1, edge)) }
  static func signalArm(armTexels n: Int, aspect: CityTrafficControl.Aspect) -> Voxels { signal(.init(), n, aspect) }
  static func signalSilhouette(armTexels n: Int) -> Voxels { signal(signalMast(), n, .red) }
  private static func signal(_ base: Voxels, _ armTexels: Int, _ aspect: CityTrafficControl.Aspect) -> Voxels { .sculpt(base) { s in
    let armZ = signalArmZTexels, w = signalHousingWidthTexels, x0 = armTexels - w, bottom = signalHousingBottomTexels, height = armZ - bottom
    s.place((2, -1, armZ, armTexels - 2, 2, 2, steel), (2, -1, armZ + 2, armTexels - 4, 1, 1, edge))
    for step in 0..<6 { s.paint(2 + step * 2, -1, armZ - 6 + step, 2, 2, 1, steel) }
    let plateX = x0 - 2, plateW = w + 4, plateZ = bottom - 2, plateH = height + 3, rim: Ink = 0xE3C04B
    s.place((x0 + 3, -1, armZ - 1, 1, 2, 1, edge), (plateX, -1, plateZ, plateW, 1, plateH, .metal(0x1D1F23)))
    for z in [plateZ, plateZ + plateH - 1] { s.paint(plateX, -2, z, plateW, 1, 1, rim) }
    for x in [plateX, plateX + plateW - 1] { s.paint(x, -2, plateZ + 1, 1, 1, plateH - 2, rim) }
    s.paint(x0, -4, bottom, w, 5, height, .metal(0x2A2C31))
    for lens in lenses { let on = lens.aspect == aspect, z = lens.z
      s.place((x0 + 1, -5, z, w - 2, 1, 5, .glass(on ? signalColor(aspect) : lens.dark, on ? 255 : 0)), (x0 + 1, -7, z + 5, w - 2, 2, 1, .metal(0x232529))) } } }
  static func stopSign() -> Voxels { .sculpt { s in let foot = stopFootTexels, top = stopSignTopTexels, size = stopFaceTexels, x0 = -size / 2, z0 = top - size, cut = 4
    s.place((-foot / 2, -foot / 2, 0, foot, foot, 1, .metal(0x6F7177)), (-1, -1, 1, 2, 2, top - 4, .metal(0x9EA4AA)))
    let faces: [(Int, Int, Ink)] = [(-2, 0, .metal(0x8E9399)), (-3, 0, 0xF2EEE6), (-4, 1, 0xC41E2A), (-1, 0, 0xF2EEE6), (0, 1, 0xC41E2A)]
    for (y, inset, color) in faces { let span = size - 2 * inset
      for row in 0..<span { let corner = max(0, cut - inset - min(row, span - 1 - row))
        s.paint(x0 + inset + corner, y, z0 + inset + row, span - 2 * corner, 1, 1, color) } }
    let legend = ["##.##.##.##", "#....#.#.##", "##..#.##.#."], width = legend[0].count
    for (row, line) in legend.enumerated() {
      for (column, mark) in line.enumerated() where mark == "#" { s.lay(0xF2EEE6, (x0 + 1 + column, -5, z0 + 7 - row, 1, 1, 1), (x0 + width - column, 1, z0 + 7 - row, 1, 1, 1)) } } } }
  static func mailbox() -> Voxels { .kit((-1, -1, 0, 3, 3, 10, steel), (-7, -5, 10, 12, 9, 4, .metal(0x537983)), (-7, -4, 14, 12, 7, 1, .metal(0x7298A0)),
       (-7, -3, 15, 12, 5, 1, .metal(0x7298A0)), (5, -4, 10, 1, 7, 4, .metal(0x41606C)), (6, -2, 12, 1, 4, 1, .metal(0xA4BBC0)), (2, 4, 12, 1, 1, 6, .metal(0xDFA07C)), (2, 4, 17, 4, 1, 1, .metal(0xCE6E5B))) }
  static func loadingPallet() -> Voxels { .prop(Model.loadingPallet) { s, x, y, w, d, height in for runner in [y + 2, y + d - 5] { s.paint(x, runner, 0, w, 3, 2, grain) }
    for slat in pitches(x, x + w, 6) { s.paint(slat, y, 2, min(5, x + w - slat), d, 2, plank) }
    for (x, y, z, w, d, h) in [(-9, -7, 4, 18, 15, height - 11), (-4, -7, height - 7, 10, 9, 5)] { s.paint(x, y, z, w, d, h, plank)
      for seam in pitches(y + 4, y + d, 4) { s.paint(x + 1, seam, z + h, w - 2, 1, 1, grain) }
      for edge in [x, x + w - 2] { s.paint(edge, y - 1, z, 2, d + 2, h + 2, oak) }
      s.place((2, d, 0, w - 4, 1, 2, grain), (2, d, h - 2, w - 4, 1, 2, oak), (w / 2 - 2, d, 3, 4, 1, 3, 0xDECCA2), x: x, y: y, z: z) } } }
  static func serverRack() -> Voxels { .prop(Model.serverRack) { s, x, y, w, d, h in let front = y + d - 3, housing = h - 5
    s.place((x + 1, y + 2, 0, w - 2, d - 4, 3, steel), (x + 1, y + 2, 3, w - 2, d - 5, housing, .metal(0x575661)), (x, y, h - 2, w, d - 1, 2, edge), (x + 1, front, 3, w - 2, 1, housing, .metal(0x2E303A)))
    for side in [x + 1, x + w - 3] { s.paint(side, front + 1, 3, 2, 1, housing, edge) }
    for z in pitches(5, h - 4, 5) { s.place((x + 4, front + 1, z, w - 8, 1, 3, .metal(0x646570)), (-4, front + 2, z + 1, 5, 1, 1, .metal(0x333640)), (3, front + 2, z + 1, 2, 1, 1, .glass(0x556665))) }
    for y in [-6, -2] { s.paint(x + w - 1, y, 7, 1, 2, 18, .metal(0x3D3E49)) } } }
  static func plotPodium(width: Int, depth: Int, height: Int, ruined: Bool, detailed: Bool) -> Voxels { .sculpt { s in let top = height - 1
    s.place((1, 1, 0, width - 2, depth - 2, top, .stone(ruined ? 0x5E5859 : 0x847E79)), (0, 0, top, width, depth, 1, .init(ruined ? 0x7F776D : 0xC5B99F, .hardscape)))
    guard !ruined else {
      // Broken paving, soil and fallen masonry, clustered rather than evenly sown.
      for (i, x) in pitches(6, width - 26, 23).enumerated() { for (j, y) in pitches(6, depth - 22, 19).enumerated() {
        let n = Int(voxelHash(i, j, width &+ depth) >> 6), patch = n % 7
        guard patch < 4 else { continue }
        s.paint(x + n % 6, y + n / 7 % 5, top, 12 + n / 11 % 9, 9 + n / 13 % 8, 1, .stone([0x5C5752, 0x6B645B, 0x55514F, 0x746B5F][patch]))
        if n / 17 % 6 == 0 { StructuralDamage.scatterRubble(&s, x: x + 9, y: y + 8, z: top, width: 24, depth: 20, rise: 7, seed: UInt32(truncatingIfNeeded: n), hot: false) } } }
      return }
    let margin = Scale.texels(0.25), joint = Scale.texels(0.10), rim = Ink(0xB0A48D, .hardscape)
    for x in [margin, width - margin - joint] { s.paint(x, margin, top, joint, depth - 2 * margin, 1, rim) }
    for y in [margin, depth - margin - joint] { s.paint(margin, y, top, width - 2 * margin, joint, 1, rim) }
    if detailed { let spacing = Scale.texels(3.2), inset = margin + joint
      for x in pitches(spacing, width - inset, spacing) {
        s.paint(x, inset, top, joint, depth - 2 * inset, 1, .init(0xBDB199, .hardscape)) } } } }

  static func islandSpillY(depth: Int) -> Int { -(depth / 2) + depth * 42 / 100 }
  static func islandSpillHalfWidth(depth: Int) -> Int { max(4, depth / 23) }
  static let islandSpillReach: CGFloat = 1.5
  static func islandWaterfall(halfWidth: Int, drop: Int, phase: Int) -> Voxels { .sculpt { s in let tones: [UInt32] = [0x5298B5, 0x84BFD1, 0xB0E0E7], reach = Int((islandSpillReach * CityScale.density(Scale.islandScale)).rounded())
    for y in pitches(-halfWidth, halfWidth, 2) { let stream = (y + halfWidth) / 2
      for fall in pitches(0, drop, 5) {
        let height = min(5, drop - fall), x = (reach - 1) * (fall + height) / drop, foam = ((fall / 5 - phase + stream * 3) & 3) == 0, color = foam ? 0xDDF6F5 : tones[stream % tones.count]
        s.paint(x, y, -fall - height, 2, 2, height, .glass(color, foam ? 42 : 6)) }
      let spray = (stream + phase) & 3
      s.paint(reach - 2, y, -drop, 3 + spray, 2, 2 + spray, .glass(0xB7DEEC, 22)) } } }
  private static func rockDepth(_ width: Int, _ depth: Int) -> Int { max(60, min(width, depth) * 52 / 100) }
  private static let settledRockTexels = 21
  static let settledIslandDepth = CGFloat(settledRockTexels) / CityScale.density(Scale.islandScale)
  static func islandRockHeight(_ thickness: CGFloat) -> Int {
    let texels = Int((thickness * CityScale.density(Scale.islandScale) + 1e-6).rounded(.down))
    return settledRockTexels + max(0, (texels - settledRockTexels) / 6) * 6 }
  nonisolated static func floatingIslandDepth(for plot: CityPlot) -> CGFloat { let w = Int((plot.w * CityScale.density(Scale.islandScale)).rounded()), d = Int((plot.d * CityScale.density(Scale.islandScale)).rounded())
    return CGFloat(rockDepth(w, d)) / CityScale.density(Scale.islandScale) }
  struct IslandCrystal { let x, y, z: Int, blue: Bool, rank, clearance: Int
    func shardHeight(_ base: Int) -> Int { min(clearance, base * (100 + 16 * rank) / 100) }
    var glint: Texel { SIMD3(x + 1, y + 3, z - shardHeight(14) + 3) } }
  private static func tileSpan(_ index: Int, of count: Int, length: Int) -> (origin: Int, size: Int) {
    let start = length * index / count
    return (start - length / 2, length * (index + 1) / count - start) }
  private struct IslandGrid { let width, depth, variant: Int, waterfall: Bool, rockHeight: Int
    var cols: Int { max(1, width / 27) }
    var rows: Int { max(1, depth / 27) }
    func cell(col: Int, row: Int) -> (x: Int, y: Int, w: Int, d: Int, seed: Int, height: Int, inSpill: Bool) {
      let (x, w) = Props.tileSpan(col, of: cols, length: width), (y, d) = Props.tileSpan(row, of: rows, length: depth)
      let seed = ((col * 47 + row * 137 + variant * 59 + 17) * 7919) % 1009, dx = abs(100 * (2 * col + 1) / (2 * cols) - 78)
      let dy = abs(100 * (2 * row + 1) / (2 * rows) - 77), retreat = max(dx, dy) + (dx + dy) / 3, root = rockHeight
      let height = min(root - min(29, root / 2), min(92, max(39, 112 - retreat - seed % 22)) * root / 100)
      let spillY = Props.islandSpillY(depth: depth), channel = Props.islandSpillHalfWidth(depth: depth)
      return (x, y, w, d, seed, height, waterfall && col == cols - 1 && y + d > spillY - channel && y < spillY + channel) }
    func forEachCrystal(count: Int, _ visit: (IslandCrystal) -> Void) {
      let front = waterfall ? count : (count + 1) / 2, rank = min(5, max(0, count - 1))
      for i in 0..<count {
        let side = i >= front, index = side ? i - front : i, slots = side ? count - front : front
        let length = side ? depth : width, along = length * (2 * index + 1) / (2 * slots)
        let c = cell(col: side ? cols - 1 : min(cols - 1, along * cols / width),
                     row: side ? min(rows - 1, along * rows / depth) : rows - 1)
        let x = side ? c.x + 2 * c.w / 3 : along - width / 2, y = side ? along - depth / 2 : c.y + 2 * c.d / 3
        visit(.init(x: x, y: y, z: -c.height, blue: (i + variant).isMultiple(of: 2), rank: rank, clearance: rockHeight - c.height - 3)) } } }
  static func forEachIslandCrystal(width: Int, depth: Int, variant: Int, waterfall: Bool, rockHeight: Int, count: Int, _ visit: (IslandCrystal) -> Void) {
    IslandGrid(width: width, depth: depth, variant: variant, waterfall: waterfall, rockHeight: rockHeight).forEachCrystal(count: count, visit) }
  static let crashedIslandCourtRadius: CGFloat = 3.5
  static func crashedIsland(width: Int, depth: Int, variant: Int, archetype: CivicArchetype,
                            wear: Wear, waterZ: Int, landform: CivicLandform? = nil, relic: IslandRelic? = nil, fallen: Bool = false) -> Voxels { .sculpt(.init(silhouetteInk: false)) { s in
    let erosion = Curve.ss(0, 0.90, wear), age = Int((4 * erosion).rounded()), x0 = -width / 2, y0 = -depth / 2, bottom = -settledRockTexels, density = CityScale.density(Scale.islandScale)
    let cols = max(1, width / 10), rows = max(1, depth / 7), court = CGPoint.zero.citySquare(crashedIslandCourtRadius * density)
    let courtMargin = court.cityInset(-10)
    let supports = CityVoxelCivic.massFootprints(archetype).enumerated().filter { !fallen || relic?.razed.contains($0.offset) != true }.map(\.element).map {
      CGRect(x: CGFloat(x0) + $0.minX * density, y: CGFloat(y0) + $0.minY * density, width: $0.width * density, height: $0.height * density) }
      + (relic.map { [$0.rect.cityInset(-0.5)] } ?? []).map { CGRect(x: CGFloat(x0) + $0.minX * density, y: CGFloat(y0) + $0.minY * density, width: $0.width * density, height: $0.height * density) }
    let shape = relic.map { $0.order % 8 }
    let basalt = Ink(0x363B47, .slate), pitch = max(1, width / 19)
    let damage = StructuralDamage(span: .init(x: x0, y: y0, w: width, d: depth, z: 0), bottom: bottom, seed: UInt32(truncatingIfNeeded: variant))
    var bed = Voxels(silhouetteInk: false)
    func wake(_ x: Int, _ y: Int, _ run: Int) { CityGround.ripple(CGFloat(run)) { dx, dy, w in
        s.paint(x + Int(dx), y + Int(dy.rounded()), waterZ, Int(w), 1, 1, .glass(dx == 0 ? 0x79938C : 0x638482)) } }
    scanTiles(cols, rows) { col, row in
      let (x, w) = tileSpan(col, of: cols, length: width), (y, d) = tileSpan(row, of: rows, length: depth), px = x + w / 2, py = y + d / 2
      let u = 200 * px / width, v = 200 * py / depth, hash = ((col * 1777 + row * 113 + variant * 293) ^ (row * col * 157)) & 2047
      let tile = CGRect(x: x, y: y, width: w, height: d), dryCourt = tile.intersects(court)
      if let landform, landform.relief(.init(x: CGFloat(px-x0) / density, y: CGFloat(py-y0) / density)) != 0 { return }
      let shoulder = supports.contains { $0.intersects(tile) }
      // Eight ways for an island to fail: a lost corner, a split, a drowned cove, a sunken half, sea stacks,
      // slow green burial, a slip along its diagonal, or a worn core among its own offshore rocks.
      let ragged = hash % 9 - 4
      let gone = switch shape {
        case 0: u > 8 && v > 0 && u + v > 88 + 2 * ragged
        case 1: abs(u + v * 45 / 100 - 10 + ragged) < 11
        case 2: (u + 66) * (u + 66) + (v - 42) * (v - 42) < (58 + ragged) * (58 + ragged)
        case 4: abs(u - 24 + v / 4 + ragged) < 9 || abs(v - 12 - u / 5 + ragged) < 10 || abs(u + 56 + ragged) < 8
        case 6: v - u > 34 + 3 * ragged
        case 7: u * u + v * v > (76 + 2 * ragged) * (76 + 2 * ragged) && hash % 7 != 0
        default: false }
      if gone && !dryCourt && !shoulder { return }
      let edge = max(abs(u), abs(v)) + abs(u * v) / 450 + (hash / 31 % 9) - 4
      let inlet = u > 2 && v > 8 && u + v > 68 - Int(40 * erosion) + hash % 13
      let swale = v > 52 && abs(u + 32) < (v - 35) / 3 + age * 2
      let flood = !dryCourt && !shoulder && (inlet || swale)
      guard edge < 109 - Int(8 * erosion) || dryCourt || shoulder || flood && edge < 114 else { return }
      let cap = dryCourt || shoulder ? 0 : flood ? max(bottom + 1, waterZ - 3 - hash % 6 - age) : min(0, (74 - edge) / 3 - max(0, age - 1), shape == 3 ? (6 - v) / 5 : 0)
      let flooded = cap < waterZ
      let moss = !dryCourt && !flooded && (hash % 17 < (shape == 5 ? 13 : 3) + age || edge > 80 && hash % 9 < 5 + age)
      let face = moss ? Ink.leaf(hash & 1 == 0 ? 0x737B4D : CityGround.greens[0]) : .stone(landform.map { CityVoxelCivic.mix(stonework($0.kind).deck, 0x4A4B50, 0.52) } ?? (hash % 5 == 0 ? 0x807C6B : hash % 3 == 0 ? 0x65665C : 0x717168))
      let cladding = min(2, cap - bottom)
      bed.layers(x, y, w, d, (bottom, cap - bottom, basalt), (cap - cladding, cladding, face))
      if !dryCourt && !flooded && edge > 85 && hash % 4 == 0 { CityGround.rim(hash >> 2, drop: cap - bottom, green: moss) { low, h, ink in
          bed.paint(x, y + d - 1, cap - low, w, 1, h, ink) } }
      if flooded { let water = Ink.glass(hash % 9 < 2 ? 0x537573 : hash % 3 == 0 ? 0x496C69 : 0x426561)
        s.paint(x, y, waterZ - 1, w, d, 1, water)
        if hash % 9 == 0 { wake(x + 1, y + 1, w - 3) }
      } else if !tile.intersects(courtMargin) && !shoulder {
        if moss && hash % 5 < (shape == 5 ? 4 : 2) { CityGround.clump(&bed, px - 3, py - 2, cap - 1, 6, 4, CityGround.greens[1], tuft: 4 + hash % 5 + age) }
        if edge > 57 && hash % 37 < 3 + age { wreckBoulder(&bed, x: px, y: py, z: cap, size: 4 + hash % 6, seed: hash) }
      }
      if col == cols / 5 && row == rows * 9 / 10 || shape == 5 && (col, row) == (cols * 3 / 5, rows * 9 / 10) || shape == 5 && (col, row) == (cols * 9 / 10, rows / 3) {
        CityVoxelTree.windthrow(&s, x: px, y: py, z: cap, age: age) } }
    // Fault the rock, not the water plane or the reserved dry court.
    for row in 0..<rows {
      let (y, d) = tileSpan(row, of: rows, length: depth), gap = 4 + Int(8 * erosion) + damage.noise(row) % 3
      for fork in [false, true] where !fork || y < -depth / 7 {
        let u = fork ? 84 - row * 50 / rows : 12 + row * 74 / rows, x = x0 + width * u / 100 + damage.noise(row * 3) % 11 - 5
        if !courtMargin.intersects(CGRect(x: x, y: y, width: gap, height: d)) { damage.carve(&bed, x, y, bottom, gap, d, 20 - bottom, soot: 2) } } }
    bed.add(s, at: .zero, reversed: false); s = bed
    // Offset fault seams meet a level, dry inlay where the central blocks are still supported.
    for ray in 0..<6 { let angle = Double(ray) * 2.39996 + Double(variant), dx = cos(angle), dy = sin(angle)
      for i in 0..<Int(crashedIslandCourtRadius * density / 2) {
        let r = Double(i * 2), shift = 3 * sin(Double(i + ray) * 0.78) + 2 * cos(Double(i / 3 + ray))
        let x = Int(r * dx - shift * dy), y = Int(r * dy + shift * dx)
        guard court.contains(CGRect(x: x - 3, y: y, width: 8, height: 3)) else { continue }
        s.paint(x, y, -1, 3 + i % 3, 3, 1, .stone(0x302F32))
        if i % 5 == 2 { s.paint(x - 3, y, -1, 3, 2, 1, .stone(0x998879)) } }
    }
    for i in 0..<19 { let h = ((i * 93 + variant * 11) ^ (i * i * 61)) & 1023, side = i.isMultiple(of: 2)
      let x = side ? -width / 2 + (i + 1) * pitch * 4 / 5 + h % 11 : width / 2 + 3 + h % 23
      let y = side ? depth / 2 + 1 + h % 22 : -depth / 2 + (i + 2) * depth / 23 + h % 9
      wreckBoulder(&s, x: x, y: y, z: waterZ - 3, size: 4 + h % 17, seed: h)
      if i % 3 != 0 { wake(x - 6, y + 4, 5 + h % 6) } }
    for i in 0..<5 {
      let x = x0 + width * (68 + i * 5) / 100, y = y0 + depth * (78 + i * 3) / 100, z = waterZ - 3, h = 3 + (i * 7 + variant) % 10
      s.place((x, y, z, 7, 5, h, .glass(0x4A475A)), (x + 2, y, z + h, 4, 4, 4, .glass(0x645F73)),
              (x + 6, y + 2, z, 5, 3, 3, .glass(0x3F4757))) }
    for upper in [true, false] {
      let x = x0 + width * (upper ? 64 : 57) / 100, y = y0 + depth + (upper ? -4 : 14), z = upper ? -6 : bottom + 1
      s.paint(x - 3, y - 2, z - 1, 7, 6, 4, .metal(0x41414A))
      for i in 0..<(upper ? 3 : 2) { let u = x + i, v = y + 3 * i, t = z + (upper ? -2 : 2) * i
        s.lay(.metal(i == 0 ? 0x615957 : 0x50494A), (u - 2, v, t, 1, 4, 4), (u + 2, v, t, 1, 4, 4), (u - 1, v, t, 3, 4, 1), (u - 1, v, t + 3, 3, 4, 1)) } }
  } }
  private static func wreckBoulder(_ s: inout Voxels, x: Int, y: Int, z: Int, size r: Int, seed: Int) {
    let h = max(3, r * 2 / 3), stone = Ink(seed % 2 == 0 ? 0x575B66 : 0x454B58, .slate)
    s.place((x - r / 2, y - r / 3, z, r, r * 2 / 3, h, stone),
            (x - r / 3, y - r / 2, z + 1, r * 2 / 3, r, h - 2, stone),
            (x - r / 3 + seed % 3, y - r / 4, z + h, r / 2, r / 2, 2, seed % 3 == 0 ? .leaf(0x67744F) : Ink(0x6B6E79, .slate)))
  }
  static func brokenIslandFountain(wear: Wear) -> Voxels { .sculpt { s in
    let erosion = Curve.ss(0, 0.90, wear), age = Int((4 * erosion).rounded()), radius = 42, dust = Ink.stone(0x7B7061), rim = Ink.stone(0xAEA089), cut = Ink.stone(0x4D443E)
    Voxels.roundRows(38, step: 2) { y, half in
      let cleft = y * 3 / 5 + (y + 38) % 7, left = max(-half, cleft - 2), right = min(half, cleft + 2)
      s.paint(-half, y, 0, min(half, left) + half, 3, 2, dust)
      s.paint(max(-half, right), y, 0, half - max(-half, right), 3, 2, dust) }
    for i in 0..<32 {
      let angle = Double(i) * .pi / 16, x = Int((cos(angle) * Double(radius - 5)).rounded()), y = Int((sin(angle) * Double(radius - 5)).rounded())
      let missing = (3...8).contains(i) || (18...20).contains(i) || Float(i % 7) < 4 * erosion && i < 17
      if missing { let u = x + x / 5, v = y + y / 5
        if i % 2 == 0 { s.place((u - 4, v - 2, 0, 9, 6, 4, cut), (u - 2, v - 1, 4, 6, 4, 2, rim)) }
      } else { let h = max(3, 11 + i * 7 % 5 - Int(8 * erosion))
        s.place((x - 6, y - 6, 0, 12, 12, h, dust), (x - 5, y - 5, h, 10, 10, 2, rim)) } }
    let crown = max(3, 10 - age)
    s.place((-9, -8, 1, 16, 16, 4, cut), (-6, -5, 5, 9, 10, crown, dust), (-6, -4, crown + 5, 5, 8, 2, rim),
            (10, 6, 2, 8, 5, 4, cut), (15, 10, 2, 5, 5, 2, rim))
    Ruins.tuft(&s, x: 25, y: 27, z: 1, size: 5 + age)
  } }
  /// One island model for every lift state (W41 §7.3): `wreck` 0…8 adds 3·wreck crack lines and 4·wreck rubble chips;
  /// the canyon-grounded silhouette is `crashedIsland`, chosen by the renderer only once wreck passes half.
  private static func stonework(_ kind: CivicLandform.Kind) -> (deck: UInt32, side: UInt32, band: UInt32) {
    switch kind {
    case .atoll: (0xEDF2EC, 0xC9D3CC, 0xA9B6AE)
    case .cascade: (0xE0DACA, 0xBDB8A8, 0x9C9789)
    case .bastion: (0xEEB083, 0xB86A45, 0x6E5548)
    case .survey: (0x8E908C, 0x5E6470, 0x494F5A)
    case .pier: (0x86BCA6, 0x3B5A52, 0x2F4A44)
    case .mesa: (0x6B4535, 0x7A4A35, 0x4E3428)
    case .crag: (0x7B6C7E, 0x786880, 0x564A60)
    } }
  /// Merge equal spans horizontally. The fine plate and the coarser keel share the same
  /// profile; neither is a texture stretched over the old rectangular lawn.
  private static func plate(_ s: inout Voxels, _ form: CivicLandform, _ grid: IslandGrid, _ fill: Int, _ heat: Int, _ water: Int) {
    let kind = form.kind, w = form.w, d = form.d, palette = stonework(kind), u = CityScale.density(Scale.islandScale)
    let x0 = -grid.width / 2, y0 = -grid.depth / 2, root = grid.rockHeight
    // Palette entries are noon display colours; undo the hardscape sun gain on albedo input.
    let albedo = CityVoxelCivic.mix(palette.deck, 0, 0.08)
    func t(_ x: CGFloat) -> Int { Int((x * u).rounded()) }
    let rim = kind == .pier && root > settledRockTexels ? 0 : t(kind.skirt)
    let vertices = form.outline.points
    func edge(_ p: CGPoint) -> CGFloat {
      if kind == .survey || kind == .mesa { return min(p.x, p.y, w - p.x, d - p.y) }
      var distance = CGFloat.infinity
      for i in vertices.indices { distance = min(distance, cityPointSegmentDistance(p, vertices[i], vertices[(i + 1) % vertices.count])) }
      return distance }
    func profile(_ p: CGPoint, _ e: CGFloat) -> Int {
      let h = CGFloat(root), base = CGFloat(settledRockTexels)
      switch kind {
      case .pier: return t(0.6)
      case .atoll:
        let r = hypot(p.x * 2 / w - 1, p.y * 2 / d - 1)
        return max(settledRockTexels, Int(h * sqrt(max(0, 1 - r*r))))
      case .mesa: return min(root, t(2) + max(0, root - t(2)) * min(3, Int(e / 0.8)) / 3)
      case .crag:
        let spike = max(0, 1 - hypot(w - 4 - p.x, d - 3.5 - p.y) / 5)
        let tooth = 0.55 + 0.45 * abs(sin(0.9*p.x + 1.7*p.y)) + 0.9*spike
        return max(settledRockTexels, Int(h * min(1, e) * min(1, tooth)))
      default: return Int(base + (h - base) * min(1, e / 1.5))
      } }
    struct Course: Equatable { let bottom, top: Int, ink: Ink, skirt: Bool }
    func course(_ x: Int, _ y: Int) -> Course? {
      let p = CGPoint(x: CGFloat(x)/u, y: CGFloat(y)/u), a = w - p.x, b = d - p.y
      guard let level = form.relief(p) else {
        guard rim > 0, form.outline.isWithin(kind.skirt, of: p) else { return nil }
        let ink: UInt32 = switch kind {
        case .atoll: edge(p) > 0.85 ? 0xDDF6F5 : 0x5FC7B0
        case .pier: 0xB7DEEC
        case .cascade: 0xCFE6DC
        default: 0xC9A46E }
        let z = max(water + 1, -t(kind == .atoll ? 1.4 : kind == .mesa ? 2.2 : 2))
        return Course(bottom: z-1, top: z, ink: .stone(ink), skirt: true) }
      let e = edge(p), raw = profile(p, e), bottom = raw == root || kind == .pier ? raw : max(settledRockTexels, raw / 6 * 6)
      var ink = Ink(albedo, .hardscape), top = max(1 - root, t(level))
      switch kind {
      case .atoll:
        if abs(a - 7.5) < 0.2 && p.y > 12.6 && b > 1.6 || abs(p.y - 12.6) < 0.2 && p.x >= 24 && a >= 7.5 || abs(b - 1.6) < 0.2 && a >= 7.5 && p.x > w/2 + 3.5 { ink = .stone(0x2E8C6E) }
      case .cascade:
        if level < 0 {
          let k = 4 + level, lip = min(a - 3.2*(k-1), b - 2.5*(k-1)) < 0.3
          ink = .glass(lip ? 0xF2F7F5 : 0x6FC3D3)
          if lip && (a > 9.2 || b > 7.1) { ink = .glass(0xFFB547, 220) } }
      case .bastion:
        if e < 0.3 { ink = .stone(0xF2DDC2) }
        else if x % 36 < 2 || y % 36 < 2 { ink = .stone(0xEFD3B4) }
      case .pier:
        if e < 0.4 { ink = .timber(0xEEF3EE) }
        else {
          // Weather whole planks, not a single dark row every sixth texel.
          let row = y / 13, board = (x + (row % 3) * 17) / 54
          let tone = (row &* 31 ^ board &* 73) & 7
          if tone < 3 { ink = .init(CityVoxelCivic.mix(albedo, SiteState.board, 0.08), .hardscape) }
        }
      case .survey: if e < 0.35 && (x + y) / 7 % 2 == 0 { ink = .stone(0xF4ECDB) }
      case .mesa:
        if level < 0 { let off = a < 4.4 ? abs(p.y - d/2) : abs(p.x - 5.9)
          ink = abs(off - 0.92) < 0.115 ? .metal(0x9A8A78) : .stone(0x3A2E2A) }
        else if abs(p.y - d*0.75) < 0.2 && x / 36 % 2 == 0 { ink = .stone(0x7E5442) }
      case .crag:
        if level < 0 {
          let depth = CGFloat(fill) / 7
          let salt = hypot(a - 5.6, (b - 5) / 0.78) > form.lakeRadius - 0.46 * (1-depth)
          top = t(-0.75 + 0.6*depth)
          ink = salt ? .stone(0xD8D2C4) : .glass(0x8FD3E8)
        } else if e < 0.3 { ink = .glass(0xD9622B, UInt8(76 + 59 * heat)) }
        else if abs(sin(p.x * 0.62 + 1.5 * sin(p.y * 0.47))) < 0.03 + 0.03 * CGFloat(heat) || abs(sin(p.y * 0.55 - 1.2 * sin(p.x * 0.38))) < 0.012 + 0.014 * CGFloat(heat) {
          // Lava opens along the cracks as the cores fill.
          ink = .glass(heat > 1 ? 0xD8772F : 0xA84E28, UInt8(34 + 24 * heat))
        }
        else if (x * 173 ^ y * 391 ^ x * y * 79) % 33 == 0 { ink = .stone(0x8C6A3C) }
      }
      return Course(bottom: -min(root, max(bottom, 1 - top)), top: top, ink: ink, skirt: false) }
    let stride = 2
    for y in pitches(-rim, grid.depth + rim, stride) {
      let rows = min(stride, grid.depth + rim - y), end = grid.width + rim
      var start = -rim, last: Course?
      func emit(_ c: Course, _ x: Int, _ count: Int, _ s: inout Voxels) {
        let px = x0 + x, py = y0 + y
        if !c.skirt {
          let base = kind == .bastion ? max(c.bottom, -24) : c.bottom
          if base > c.bottom { s.paint(px, py, c.bottom, count, rows, base-c.bottom, .stone(palette.band)) }
          s.paint(px, py, base, count, rows, c.top-base, .stone(palette.side))
          if kind != .pier && kind != .bastion && (x + count >= grid.width || y + rows >= grid.depth || base > -root || c.top < 0) {
            let spacing = kind == .mesa ? 9 : kind == .atoll ? 18 : 12
            for z in pitches(spacing, -base, spacing) where -z < c.top - 1 {
              s.paint(px, py, -z, count, rows, kind == .mesa ? 3 : 1, .stone(palette.band)) } }
        }
        s.paint(px, py, c.top-1, count, rows, 1, c.ink) }
      for x in pitches(-rim, end, stride) {
        let next = course(x+1, y+1)
        if next != last { if let last { emit(last, start, x-start, &s) }; last = next; start = x } }
      if let last { emit(last, start, end-start, &s) }
    }
    // The guard follows the actual chamfered boundary and steps down with
    // relief. Every upright starts in a supporting course, never in the air.
    let height = max(3, t(Scale.humanHeight * 0.64)), bay = t(1.6)
    for i in vertices.indices {
      let a = vertices[i], b = vertices[(i+1) % vertices.count], length = a.cityDistance(b)
      let nx = (a.y - b.y) / length, ny = (b.x - a.x) / length
      guard nx < -0.01 || ny < -0.01 else { continue }
      let steps = max(1, t(length))
      var prior: Int?
      for j in 0...steps {
        let f = CGFloat(j) / CGFloat(steps)
        let x = t(a.x + f*(b.x-a.x) + 0.18*nx), y = t(a.y + f*(b.y-a.y) + 0.18*ny)
        guard let c = course((x / 2) * 2 + 1, (y / 2) * 2 + 1), !c.skirt else { prior = nil; continue }
        let foot = c.top, post = prior != foot || j % bay == 0 || j == steps
        if post {
          s.paint(x0 + x - 1, y0 + y - 1, foot - 1, 2, 2, height + 1, .metal(SiteState.railBase))
          s.paint(x0 + x - 1, y0 + y - 1, foot, 2, 2, 1, .metal(SiteState.railShoe))
        }
        s.paint(x0 + x - 1, y0 + y - 1, foot + height, 2, 2, 1, .metal(SiteState.rail))
        s.paint(x0 + x, y0 + y, foot + height / 2, 1, 1, 1, .metal(SiteState.stringer))
        prior = foot
      }
    }
    if kind == .pier {
      let n = 2 + form.modules
      for i in 0..<n { for side in [false,true] {
        let x = x0 + t(2 + (w-4)*CGFloat(i)/CGFloat(n-1)), y = y0 + t(side ? d-3 : 3)
        s.paint(x-3, y-3, -root, 6, 6, root-6, .timber(0x2E3B3A))
        // Broken water around the foot, and a brace to the next pile.
        for (r, tone, alpha) in [(9, 0x8FD0CE, 30), (6, 0xDDF6F5, 90)] as [(Int, UInt32, UInt8)] { Voxels.roundRows(r, step: 2) { v, a in s.paint(x-a, y+v, -root, 2*a, 2, r == 9 ? 2 : 4, .glass(tone, alpha)) } }
        if i + 1 < n { let next = x0 + t(2 + (w-4)*CGFloat(i+1)/CGFloat(n-1)), rise = root - 14
          for k in pitches(0, next - x, 3) { let z = rise * k / max(1, next - x)
            s.paint(x+k, y-1, -root + 5 + z, 3, 2, 3, .timber(0x465653)); s.paint(x+k, y-1, -9 - z, 3, 2, 3, .timber(0x3A4947)) } }
        s.paint(x-4, y-4, -11, 8, 8, 4, .metal(0x4E6964))
        // An end cap belongs to the pile, not the old rectangular shoreline:
        // the two chamfers remove that shoreline entirely at the corners.
        s.paint(x-3, y-6, -10, 6, 12, 3, .timber(0x5F6755)) } }
    } else if kind == .cascade {
      for (i,p) in [(0.0,6.5),(0,4),(0,1.5),(8,0),(4.8,0)].enumerated() where i < form.banks {
        let ink = i*7 < form.banks*fill ? Ink.glass(0xEAF6F4, 45) : .stone(0xBDB7A6)
        s.paint(x0 + grid.width - t(p.0) - 2, y0 + grid.depth - t(p.1) - 2, -root, 4, 4, max(1, root-36), ink) }
    } else if kind == .bastion {
      for a in [2,5,8] { for b in [2,5] { s.paint(x0+grid.width-a*12, y0+grid.depth-b*12, 0, 4, 4, 2, .glass(0xFFB547, 210)) } }
    }
  }
  static func floatingIsland(width: Int, depth: Int, variant: Int, waterfall: Bool, era: SiteState.Era, crystalCount: Int, rockHeight: Int,
                             wreck: Int = 0, charge: Int = 16, landform: CivicLandform, fill: Int, heat: Int, water: Int, freight: Int = 0) -> Voxels { .sculpt(.init(silhouetteInk: false)) { s in
    let rank = era.rawValue, x0 = -width / 2, y0 = -depth / 2, x1 = x0 + width
    let grid = IslandGrid(width: width, depth: depth, variant: variant, waterfall: waterfall, rockHeight: rockHeight)
    let spillY = islandSpillY(depth: depth), channel = islandSpillHalfWidth(depth: depth)
    plate(&s, landform, grid, fill, heat, water)
    if freight > 0 {
      let unit = CityScale.density(Scale.islandScale), long = Int(1.75 * unit), deep = Int(0.85 * unit), high = Int(0.9 * unit), pitch = Int(2.2 * unit)
      let slots = max(1, (width - Int(5 * unit)) / pitch), paints: [UInt32] = [0xD8653A, 0x2F7F96, 0xE4B245, 0xC9D2D0, 0x9A3F4B, 0x4E8A5A]
      for i in 0..<freight { let x = x0 + Int(2 * unit) + i % slots * pitch + (i / slots) * 3, z = i / slots * high, y = y0 + depth - Int(3 * unit), tone = paints[(i * 5 + variant) % paints.count]
        s.paint(x, y, z, long, deep, high - 1, .metal(tone))
        s.paint(x, y, z + high - 1, long, deep, 1, .metal(CityVoxelCivic.mix(tone, 0xFFFFFF, 0.22)))
        for rib in stride(from: 2, to: long - 1, by: 3) { s.paint(x + rib, y + deep, z + 1, 1, 1, high - 3, .metal(CityVoxelCivic.mix(tone, 0, 0.22))) } } }
    if landform.kind.crystals { grid.forEachCrystal(count: crystalCount) { crystal(&s, $0, charge) } }
    if waterfall { let run = max(10, width / 9)
      for bank in [-1, 1] { let y = spillY + bank * (channel + 2)
        s.place((x1 - run, y - 2, 0, run - 1, 4, 2, .leaf(0x717F58)), (x1 - 8, y - 2, 1, 5, 4, 3, .leaf(0x8E956D))) }
      s.paint(x1 - run, spillY - channel, 0, run, 2 * channel, 1, .glass(0x5A93AD))
      for dy in pitches(-channel, channel, 3) { let reach = 2 + (dy + channel) % 7, color: UInt32 = reach < 5 ? 0xD0EFF0 : 0x91CBD7
        s.paint(x1 - reach, spillY + dy, -2, reach + 1, 3, 3, .glass(color)) }
      // A flush catwalk carries the same perimeter route as the nav graph.
      // Keep the outlet exposed beyond the outer stringer and beneath the slats.
      let walk = x1 - Int((CivicLandform.walkwayInset * CityScale.density(Scale.islandScale)).rounded())
      let half = Int((CGFloat(Scale.humanShoulderTexels) / Scale.islandScale).rounded()) + 1
      let first = spillY - channel - 4, last = spillY + channel + 4
      for y in first..<last {
        let slat: UInt32 = (y - first).isMultiple(of: 3) ? 0x515D64 : 0xADAF9D
        s.paint(walk - half, y, 0, 2 * half, 1, 1, Ink(slat, .hardscape))
      }
      for edge in [walk - half, walk + half - 1] {
        s.paint(edge, first, 0, 1, last - first, 2, Ink(0x435360, .hardscape))
        for y in stride(from: first, to: last, by: 4) { s.paint(edge, y, 1, 1, 1, 1, Ink(0xD5AE61, .hardscape)) }
      }
      for puff in 0..<min(1 + rank * 2, (rockHeight - 7) / 5) {
        let y = spillY - channel + (puff * 7 + variant * 3) % max(1, 2 * channel), fall = 6 + puff * 5, size = 3 + puff % 3 + rank / 2, color: UInt32 = puff % 2 == 0 ? 0xE4F5F6 : 0xC6E6EC
        s.paint(x1 + 1 + puff % 4, y - size / 2, -fall - size, size, size, size, .glass(color, UInt8(min(90, 18 + rank * 12)))) } }
    if rank > 0, let pad = landform.vents.first { machinery(&s, x0 + Int(pad.x * CityScale.density(Scale.islandScale)), y0 + Int(pad.y * CityScale.density(Scale.islandScale)) - 18, rank) }
    func onDeck(_ x: Int, _ y: Int) -> Bool {
      landform.relief(CGPoint(x: CGFloat(x-x0)/CityScale.density(Scale.islandScale), y: CGFloat(y-y0)/CityScale.density(Scale.islandScale))) == 0 }
    for k in 0..<(3 * wreck) { let h = cityStableByteHash("crack\(variant).\(k)"), cx = x0 + 3 + abs(h % max(1, width - 12)), cy = y0 + 3 + abs((h >> 3) % max(1, depth - 8))
      let w = k & 1 == 0 ? 6 + Int(h & 3) : 1, d = k & 1 == 0 ? 1 : 5 + Int(h & 3)
      if onDeck(cx,cy) && onDeck(cx+w,cy+d) { s.paint(cx, cy, -1, w, d, 1, Ink(0x3A2F28, .slate)) } }
    for k in 0..<(4 * wreck) { let h = cityStableByteHash("chip\(variant).\(k)")
      let x = x0 + 2 + abs(h % max(1, width - 4)), y = y0 + 2 + abs((h >> 2) % max(1, depth - 4))
      if onDeck(x,y) { s.paint(x, y, 0, 1, 1, 1, Ink(0x8C8274, .slate)) } } } }
  private static func machinery(_ s: inout Voxels, _ x: Int, _ y: Int, _ rank: Int) {
    let w = 10 + rank * 2, d = 8 + rank, housing = 4 + rank * 2, x0 = x - w / 2, y0 = y - d / 2, lamp: UInt32 = rank >= 4 ? 0x9FE7FF : 0xFFB45E
    s.place((x0 - 1, y0 - 1, 0, w + 2, d + 2, 1, .stone(0x4A4F5E)), (x0, y0, 1, w, d, housing, .metal(0x5D6272)))
    for louvre in pitches(2, w - 2, 3) { s.paint(x0 + louvre, y0 + d, 2, 1, 1, housing - 3, .metal(0x9AA1AF)) }
    for led in 0..<rank { s.paint(x0 + w, y0 + 2 + led * 2, housing - 2, 1, 1, 1, .glass(lamp, 170)) }
    s.paint(x0 - 1, y0 - 1, housing + 1, w + 2, d + 2, 1, .metal(0x7B8191))
    for i in 0..<max(1, min(3, (rank + 1) / 2)) {
      s.place((-2, -2, 0, 5, 5, 1, .metal(0x3D4150)), (-1, 0, 1, 3, 1, 1, .metal(0xA9B0BD)), (0, -1, 1, 1, 3, 1, .metal(0xA9B0BD)), x: x0 + 4 + i * 6, y: y0 + d / 2, z: housing + 2) }
    let mast = 3 + rank * 4, mx = x0 + w - 3, my = y0 + 2
    s.paint(mx, my, housing + 2, 2, 2, mast, .metal(0x3D4150))
    if rank >= 3 { s.paint(mx - 3, my, housing + 2 + mast * 2 / 3, 8, 1, 1, .metal(0x8C93A3)) }
    s.paint(mx - 1, my - 1, housing + 2 + mast, 4, 4, 2, .glass(lamp, UInt8(min(255, 120 + rank * 26)))) }
  private static func crystal(_ s: inout Voxels, _ cluster: IslandCrystal, _ charge: Int) {
    let x = cluster.x, y = cluster.y, z = cluster.z, rank = cluster.rank
    let body: UInt32 = charge == 0 ? 0x384057 : cluster.blue ? 0x67A7BE : 0x968ACD
    let glint: UInt32 = charge == 0 ? 0x57657B : cluster.blue ? 0xACDFE3 : 0xD4C5F7
    let glow = UInt8(min(160, 64 + rank * 18) * charge / 16), shine = UInt8(min(220, 98 + rank * 24) * charge / 16)
    for (dx, dy, base) in [(0, 0, 14), (-4, 3, 7), (3, -3, 9), (5, 3, 6), (-3, -4, 8)].prefix(rank >= 3 ? 5 : 3) { let h = cluster.shardHeight(base)
      s.place((-2, -2, 0, 5, 5, h + 4, .glass(body, glow)), (0, 2, 0, 2, 1, h, .glass(glint, shine)), (-1, -1, -3, 3, 3, 3, .glass(body, glow + UInt8(10 * charge / 16))), x: x + dx, y: y + dy, z: z - h) } }
  static func ownJobPennant(phase: Int) -> Voxels { .sculpt { s in s.place((-6, -5, -8, 12, 10, 11, .metal(0x454451)), (-2, -2, 2, 4, 4, 50, .metal(0xBD9560)), (-3, -3, 50, 6, 6, 5, .metal(0xF0CA72)))
    for i in 0..<10 { let wave = sin(Double(phase - i) * .pi / 4), x = 1 + i * 4, y = Int((wave * Double(min(10, i * 2))).rounded()), z = 44 - i / 2 + Int((wave * 2).rounded())
      let height = 20 - i, fabric = Ink(i % 3 == 0 ? SiteState.Pigment.gold.inks.paper : SiteState.Enamel.owner), badge = 8 - abs(4 - i) * 3
      s.place((x, y, z - height, 5, 3, height, fabric), (x, y, z - 3, 5, 4, 3, 0xFFDB7C))
      if badge > 0 { s.paint(x, y + 3, z - 9 - badge / 2, 5, 1, badge, 0xFFF3C5) } } } }
  private static let releaseBeaconStand: [Voxels.Course] = [.init(-8, 16, 16, 10, 0x4A4E53, .metal), .init(2, 8, 8, 17, 0x71797B, .metal), .init(18, 18, 18, 5, 0x52433D, .metal)]
  static func releaseBeacon(emission: UInt8) -> Voxels { .sculpt { s in s.courses(releaseBeaconStand)
    s.place((-7, -7, 23, 14, 14, 11, .glass(0xFFAA43, emission)), (-5, 7, 26, 10, 1, 4, .glass(0xFFDE83, emission)), (7, -5, 26, 1, 10, 4, .glass(0xFFDE83, emission)))
    s.posts(z: 22, rx: 8, ry: 8, size: 2, height: 13, 0x725751)
    s.paint(-9, -9, 34, 18, 18, 3, .metal(0x4A4E53)) } }
  static func storefront(_ economy: SiteState.Economy, width w: Int, height h: Int) -> Voxels { .sculpt { s in
    guard let share = economy.aperture else { return }
    typealias Paint = SiteState.Mill
    let base = Float(-w / 2), end = base + Float(w), open = base + Float(share) * Float(w)
    s.strip(base, open, 0, 0, 1, h, Paint.amber, .glass, emission: Paint.shopGlow)
    s.strip(base, open, 1, 0, 2, h / 3, SiteState.hardwood, .wood)
    guard open < end else { return }
    s.strip(open, end, 0, 0, 2, h, Tone.mastSteel, .metal)
    for z in stride(from: 1, to: h, by: CityScale.Block.shutterPitch) {
      s.strip(open, end, 2, z, 1, 1, Paint.unlit, .metal)
    }
    if let fraction = economy.boards {
      s.strip(open, open + Float(fraction) * (end - open), 3, 0, 1, h, Paint.ply, .wood)
    }
  } }
  // Walk a single measured portion of the actual curb, including chamfered
  // island corners. Every root is inside the outline and on its own terrace.
  static func verge(width w: Int, depth d: Int, form: CivicLandform?, fraction: Double) -> Voxels {
    .sculpt(.init(silhouetteInk: false)) { s in
      let unit = Scale.density(Scale.successionScale)
      let height = max(1, Int(CGFloat(CityScale.Block.grass) / Scale.successionScale))
      let points: [CGPoint] = form?.outline.points.map { CGPoint(x: $0.x * unit, y: $0.y * unit) } ?? [
        .zero, CGPoint(x: w, y: 0), CGPoint(x: w, y: d), CGPoint(x: 0, y: d)]
      var remaining = CGFloat(fraction) * points.indices.reduce(CGFloat.zero) { sum, i in
        sum + points[i].cityDistance(points[(i + 1) % points.count])
      }
      for i in points.indices where remaining > 0 {
        let a = points[i], b = points[(i + 1) % points.count], length = a.cityDistance(b)
        guard length > 0 else { continue }
        for k in 0..<Int(min(length, remaining).rounded()) {
          let t = (CGFloat(k) + 0.5) / length
          let x = Int(a.x + (b.x - a.x) * t).clamped(to: 0...(w - 1))
          let y = Int(a.y + (b.y - a.y) * t).clamped(to: 0...(d - 1))
          let p = CGPoint(x: (CGFloat(x) + 0.5) / unit, y: (CGFloat(y) + 0.5) / unit)
          guard form?.outline.contains(p) != false else { continue }
          let z = Int(((form?.level(p) ?? 0) * unit).rounded())
          s.box(x, y, z, 1, 1, height, SiteState.Mill.thicket, material: .foliage)
          s.box(x, y, z + height, 1, 1, 1, SiteState.Mill.reed, material: .foliage)
        }
        remaining -= length
      }
    }
  }
  static func dispatchCrates() -> Voxels { .sculpt { s in for y in [-12, 0, 10] { s.paint(-16, y, 0, 32, 4, 3, .timber(0x6A5140)) }
    for x in pitches(-16, 16, 5) { s.paint(x, -13, 3, 4, 27, 3, .timber(0xB18559)) }
    for (x, y, z, size) in [(-14, -11, 6, 17), (4, 0, 6, 11), (-12, -7, 23, 10)] { packedCrate(&s, x: x, y: y, z: z, size: size) } } }
  static func cargoPallet(_ count: Int) -> Voxels { .sculpt { s in
    let r = Scale.texels(CivicLandform.palletRadius)
    for x in [-r + 1, -2, r - 5] { s.paint(x, -r, 0, 4, 2*r, 3, .timber(SiteState.hardwood)) }
    for y in pitches(-r, r-3, 6) { s.paint(-r, y, 3, 2*r, 5, 2, .timber(SiteState.wood)) }
    // Stack an uneven skyline rather than a 3×3 field of identical stamps.
    let bays = [0, 1, 4, 0, 3, 7, 1, 5, 2, 3, 8, 6]
    var heights = [Int](repeating: 5, count: 9)
    for i in 0..<count {
      let cell = bays[i % bays.count], size = 12 + (cell * 7 % 3)
      packedCrate(&s, x: -24 + cell % 3 * 17, y: -24 + cell / 3 * 17, z: heights[cell], size: size)
      heights[cell] += size + 1
    }
  } }
  static func liftLantern(health: Int, flashing: Bool) -> Voxels { .sculpt { s in
    let copper: Ink = .metal(SiteState.brass), lamp = CityVoxelCivic.mix(SiteState.docked, SiteState.airborne, Double(health)/8)
    s.paint(-3, -3, 0, 6, 6, 3, copper)
    s.paint(-2, -2, 3, 4, 4, 5, .glass(lamp, flashing ? 240 : 88))
    for x in [-3, 2] { for y in [-3, 2] { s.paint(x, y, 3, 1, 1, 5, copper) } }
    s.paint(-3, -3, 8, 6, 6, 1, copper); s.paint(-2, -2, 9, 4, 4, 1, .metal(SiteState.cap))
  } }
  static func packedCrate(_ s: inout Voxels, x: Int, y: Int, z: Int, size: Int) { s.paint(x, y, z, size, size, size, .timber(0xAE784A))
    for n in [1, size - 3] { s.lay(.timber(0x714C39), (x, y + size, z + n, size, 1, 2), (x + size, y, z + n, 1, size, 2)) }
    s.place((x + size / 2 - 1, y, z + size, 3, size, 1, .metal(0x3B8279)), (x + size / 2 - 1, y + size, z, 3, 1, size, .metal(0x3B8279)), (x + 2, y + size + 1, z + size / 2 - 2, 4, 1, 4, 0xE9DBAE)) }
  /// The socket and ground hull are common. Only a safety barrier wears hazard stripes.
  static func reservationStanchions(_ gate: SiteState.Gate, lit: Bool = false) -> Voxels { .sculpt { s in
    let r = Scale.gateHalfSpan, rail = Scale.tapeHeightTexels, stripe = Scale.tapeStripeTexels
    let ink = gate.pigment.enamel, shaft = Ink.metal(Tone.mastSteel)
    for x in [-r, r] {
      s.place((-2, -2, 0, 4, 4, 1, steel), (-1, -1, 1, 2, 2, rail, shaft), (-2, -1, rail - 1, 4, 2, 2, edge), x: x)
      if gate != .caution { s.paint(x - 1, -1, rail - 6, 2, 2, 2, .metal(ink)) }
      if gate.lamp {
        let lens = Ink.glass(ink, lit || gate.double ? 244 : 0)
        s.place((-2, -2, rail + 1, 4, 4, 1, steel), (-1, -1, rail + 2, 2, 2, 2, lens), x: x)
      }
    }
    for (i, x) in pitches(-r, r, stripe).enumerated() {
      let w = min(stripe, r - x)
      let tone = gate.dashed && !i.isMultiple(of: 2) ? Tone.stripeDark : gate == .caution ? Tone.hazardTape : ink
      s.paint(x, -1, rail, w, 1, 1, Ink(tone))
    }
    if gate.double { s.paint(-r, -1, rail - 5, 2 * r, 2, 3, .metal(ink)) }
    switch gate {
    case .reserved, .fortified, .reservationDue:
      for x in [-stripe, stripe] { s.paint(x, -1, rail - 2, 1, 2, 5, .metal(ink)) }
    case .held, .paused:
      for x in [-2, 1] { s.paint(x, -1, rail - 4, 1, 2, 4, .metal(ink)) }
    case .boarding:
      for j in 0..<stripe { s.paint(j, -1, rail-j, 1, 2, 1, .metal(ink)) }
    default: break
    }
  } }
  static func chasmBounce(width: Int, depth: Int, night: Double) -> [CityPixelLight] { let w = Float(width), d = Float(depth), drop = Float(rockDepth(width, depth)), intensity = 0.15 + 0.39 * Float(night)
    return [.init(position: .init(w * 0.61, d * 0.17, -drop * 0.77), color: 0x8ACDE9, radius: drop * 0.88, intensity: intensity),
        .init(position: .init(-w * 0.15, d * 0.62, -drop * 0.61), color: 0xB9A6F5, radius: drop * 0.84, intensity: intensity * 0.8)] }
  static func picnicBlanket() -> Voxels { .prop(Model.picnicBlanket) { s, x0, y0, w, d, _ in let check = 5, tones: [UInt32] = [0xC4474A, 0xE59A92, 0xF4E6D2]
    scanTiles(d / check, w / check) { j, i in s.paint(x0 + i * check, y0 + j * check, 0, check, check, 1, Ink(tones[(i & 1) + (j & 1)])) }
    s.lay(0xA9393D, (x0, y0 + d - 1, 0, w, 1, 1), (x0 + w - 1, y0, 0, 1, d, 1))
    for (px, py, snack) in [(-12, 6, UInt32(0xD7A04A)), (8, -10, UInt32(0x7FAF5A))] {
      s.place((px - 3, py - 3, 1, 6, 6, 1, .stone(0xF7F2E6)), (px - 3, py + 2, 1, 6, 1, 1, .stone(0xD9D2C2)), (px - 1, py - 1, 1, 2, 2, 1, Ink(snack))) } } }
  static func picnicBasket() -> Voxels { .prop(Model.picnicBasket) { s, x0, y0, w, d, h in let body = h - 3
    for z in 0..<body { s.paint(x0, y0, z, w, d, 1, .timber(z & 1 == 0 ? 0xB98A4E : 0x9A6B3A)) }
    s.place((x0, y0, body, w, d, 1, .timber(0xC79A5C)), (x0 + 2, y0 + 1, body, 4, d - 2, 1, 0xC4474A),
          (x0 + 1, -1, body + 1, 1, 2, 2, .timber(0x7C5530)), (x0 + w - 2, -1, body + 1, 1, 2, 2, .timber(0x7C5530)), (x0 + 1, -1, h - 1, w - 2, 2, 1, .timber(0x8E6338))) } }
  static let kiteTailTexels = 16
  static func kite(frame: Int) -> Voxels { .sculpt { s in let size = Model.kite, half = size.lengthTexels / 2, rows = size.heightTexels, base = kiteTailTexels, spar = rows - 5, frameWood = Ink.timber(0x5B3A28)
    for row in 0..<rows { let reach = min(half, row < rows / 2 ? row + 1 : rows - row), z = base + row, upper = row >= rows / 2
      if row == spar { s.paint(-reach, -1, z, 2 * reach, 2, 1, frameWood) }
      else { s.place((-reach, -1, z, reach, 2, 1, Ink(upper ? 0xD84A3F : 0xF2C14E)), (1, -1, z, reach - 1, 2, 1, Ink(upper ? 0xF2C14E : 0xD84A3F)), (0, -1, z, 1, 2, 1, frameWood)) } }
    let phase = Double(frame & 3) * .pi / 2
    for row in 0..<base { let sway = Int((2.2 * sin(Double(base - row) * 0.42 + phase) * Double(base - row) / Double(base)).rounded())
      s.paint(sway, 0, row, 1, 1, 1, 0x3E3A45)
      if row % 5 == 3 { s.lay(Ink(row == 8 ? 0x5E9FD6 : 0xE0605A), (sway - 2, 0, row, 2, 1, 1), (sway + 1, 0, row, 2, 1, 1)) } } } }
  private static let ballProfile: [Voxels.Course] = { let span = 2 * (Model.playBall.lengthTexels / 2), core = span - 2
    return [.init(0, core, core, 1, 0xC23B37), .init(1, span, core, core, 0xE2544A),
      .init(1, core, span, core, 0xE2544A), .init(2, core, span, 1, 0xF6F0E2), .init(2, span, core, 1, 0xF6F0E2), .init(span - 1, core, core, 1, 0xF6E06A)] }()
  static func playBall() -> Voxels { .sculpt { s in s.courses(ballProfile) } }
  static func gardenBed() -> Voxels { .prop(Model.gardenBed) { s, x, y, w, d, h in let wood = Ink.timber(0x8A5A38), lit = Ink.timber(0xA9744A), wall = h - 3, soil = wall - 1
    s.place((x + 2, y + 2, 0, w - 4, d - 4, soil, Ink(0x4A3326, .meadow)), (x, y, 0, w, 2, wall, wood), (x, y + 2, 0, 2, d - 4, wall, wood), (x + w - 2, y + 2, 0, 2, d - 4, wall, lit),
          (x, y + d - 2, 0, w, 2, wall, lit), (x, y + d - 2, wall / 2, w, 2, 1, wood), (x + w - 2, y + 2, wall / 2, 2, d - 4, 1, wood))
    for (u, v) in [(-10, -3), (-5, 1), (0, -3), (5, 1)] { s.place((-1, -1, 0, 3, 3, 1, .leaf(0x5C8C3E)), (-1, 0, 1, 3, 2, 1, .leaf(0x86B450)), x: u, y: v, z: soil) }
    s.place((9, -4, 0, 2, 2, 3, .leaf(0x4F7A34)), (8, -5, 2, 4, 3, 1, .leaf(0x63913F)), (11, -3, 1, 1, 1, 1, .leaf(0xD9402F)), (8, -4, 3, 2, 1, 1, .leaf(0xE0472F)), z: soil)
    for mx in [3, 8] { s.layers(mx, 3, 2, 2, (soil, 1, .leaf(0x5A8A3A)), (soil + 1, 1, .leaf(0xF2A13A))) } } }
  static func wateringCan() -> Voxels { .prop(Model.wateringCan) { s, x, y, _, _, h in let zinc = Ink.metal(0x8C9BA4), rim = Ink.metal(0xB3C0C7), handle = Ink.metal(0x6F7C85)
    s.place((x + 1, y, 0, 5, -2 * y, h - 2, zinc), (x + 1, y, h - 3, 5, -2 * y, 1, rim), (x, -1, 1, 1, 2, h - 2, handle), (x, -1, h - 1, 4, 2, 1, handle))
    for i in 0...1 { s.paint(i - x - 2, 0, i + 2, 1, 1, 2, zinc) }
    s.paint(-x - 1, -1, h - 1, 1, 2, 1, rim) } }
  static func bistroTable(candle: UInt8 = 0) -> Voxels { .sculpt { s in let size = Model.bistroTable, r = size.lengthTexels / 2, h = size.heightTexels, top = h - 1
    s.cross(z: 0, span: 8, thickness: 2, height: 1, color: iron, material: .metal)
    s.paint(-1, -1, 1, 2, 2, top - 2, edge)
    Voxels.roundRows(r, step: 1) { row, reach in s.layers(-reach, row, 2 * reach, 1, (top - 2, 1, grain), (top - 1, 1, row & 1 == 0 ? plank : oak)) }
    for (cx, cy) in [(-4, 1), (3, -3)] { s.place((cx, cy, top, 2, 2, 1, .stone(0xF3EEE4)), (cx, cy, top, 1, 1, 1, 0x6B4630)) }
    if candle > 0 { s.paint(0, 2, top, 1, 1, 1, .glass(0xFFD27A, candle)) } } }
  static func bistroChairSeat() -> Voxels { .sculpt { s in let half = Model.bistroChair.widthTexels / 2, seat = Scale.bistroChairSeatHeightTexels
    Voxels.corners(x: (-3, 1), y: (-half, half - 1)) { s.paint($0, $1, 0, 1, 1, seat - 1, steel) }
    s.paint(-3, -half, seat - 1, 5, 2 * half, 1, .timber(0xB65B4B)) } }
  static func bistroChairBack() -> Voxels { .prop(Model.bistroChair) { s, x, y, _, _, h in for side in [y, -y - 1] { s.paint(x, side, 0, 1, 1, h, steel) }
    s.layers(x, y, 1, -2 * y, (h - 4, 3, .timber(0xB65B4B)), (h - 1, 1, .timber(0xCF7A63))) } }
  static let fountainFrames = 4
  static func fountain(frame: Int, glow: UInt8 = 0, pressure: Int = 2, waterOn: Bool = true) -> Voxels { .sculpt { s in
    let size = Model.fountain, a = size.lengthTexels / 2, h = size.heightTexels, stone = Ink.stone(0xBFB29C), lit = Ink.stone(0xD8CCB5), deep = Ink.stone(0x9C907E), pool = Ink.glass(0x6DB7D6, glow / 3)
    func bowl(_ outer: Int, _ inner: Int, _ z: Int, _ h: Int, _ pigment: (Int) -> Ink) { let diagonal = CGFloat(2).squareRoot(), outerCut = Int(CGFloat(outer) * diagonal), innerCut = Int(CGFloat(inner) * diagonal)
      Voxels.bevelRows(outer, cut: outerCut, step: 2) { y, d, r, edge in
        guard r > 0 else { return }
        let hole = edge < inner ? min(inner, innerCut - edge) : 0
        s.paint(-r, y, z, hole > 0 ? r - hole : 2 * r, d, h, pigment(y))
        if hole > 0 { s.paint(hole, y, z, r - hole, d, h, pigment(y + 1)) } } }
    bowl(a, 0, 0, 2) { _ in deep }
    bowl(a - 2, a - 8, 2, 5) { ($0 / 6) & 1 == 0 ? stone : .stone(0xB0A38D) }
    bowl(a - 1, a - 8, 7, 1) { _ in lit }
    bowl(a - 8, 0, 2, 4) { ($0 / 4) & 1 == 0 ? .glass(0x5FA9CC, glow / 3) : pool }
    bowl(7, 0, 6, 10) { $0 < 0 ? deep : stone }
    for (r, inner, z, height, paint) in [(17, 13, 16, 3, stone), (17, 13, 19, 1, lit), (13, 0, 16, 2, pool), (4, 0, 18, 4, stone), (2, 0, 22, 3, bronze)] { bowl(r, inner, z, height) { _ in paint } }
    let lamp = Int(CGFloat(a - 4) * 0.70)
    Voxels.corners(x: (-1, 1), y: (-1, 1)) { sx, sy in s.layers(sx * lamp - 1, sy * lamp - 1, 2, 2, (8, 2, bronze), (10, 2, .glass(0xFFD38A, glow))) }
    guard waterOn else { return }
    let jetHeight = h - (2 - pressure) * (h - 26) / 3
    s.paint(-1, -1, 25, pressure > 0 ? 2 : 1, pressure > 0 ? 2 : 1, jetHeight - 25, .glass(0xD6EEF8, 24))
    let f = frame % fountainFrames, drops = 2 + pressure * 2
    for k in 0..<drops { let angle = (Double(k) + Double(f) * 0.25) * 2 * .pi / Double(drops), (c, sine) = (cos(angle), sin(angle))
      let drops: [(Double, Int, Ink)] = [(9, min(jetHeight - 1, 24 + (k + f) % 3), .glass(0xF2FBFF, 36)), (19, 12 + (k + f) % 4, .glass(0xE4F5FD, 30)), (30, 6, .glass(0xF6FCFF, 20))]
      for (r, z, tint) in drops { s.paint(Int((c * r).rounded()), Int((sine * r).rounded()), z, 1, 1, 1, tint) } } } }
  static let fountainLightHeight: CGFloat = 0.45, fountainLightColor: UInt32 = 0xFFC27A
  private static let awningZ = Scale.voxels(metres: 2.25)
  static func vendorCart(frame: Int, lantern: UInt8 = 0, bounce: Int = 0) -> Voxels { .sculpt { s in
    let size = Model.cart, half = size.lengthTexels / 2, side = size.widthTexels / 2, h = size.heightTexels
    let counter = Scale.counterHeight + 2
    for wy in [-13, 11] { let face = wy > 0 ? wy + 1 : wy
      Voxels.roundRows(7, step: 1) { row, reach in let z = row + 7, dz = Double(row) + 0.5, inner = Int(max(0, 25 - dz * dz).squareRoot().rounded())
        s.paint(-6 - reach, wy, z, 2 * reach, 2, 1, .metal(0x3A3230))
        for x in -inner..<inner { let dx = Double(x) + 0.5, spoke = abs(dx) < 1 || abs(dz) < 1 || abs(abs(dx) - abs(dz)) < 0.8
          s.paint(-6 + x, face, z, 1, 1, 1, spoke ? oak : .timber(0x4A3A30)) } }
      s.paint(-7, face, 6, 2, 1, 2, bronze) }
    s.place((-18, -11, 5, 36, 22, counter - 7, .timber(0x4F8C88)), (-18, -11, 5, 36, 22, 1, .timber(0x3E6C69)),
            (-11, 11, 7, 22, 1, 5, Ink(0xEADBC2)), (-3, 11, 8, 5, 1, 3, Ink(0x6B4630)), (2, 11, 9, 1, 1, 1, Ink(0x6B4630)))
    s.place((-19, -12, -2, 38, 24, 2, plank), (-19, 11, -2, 38, 1, 2, oak), (8, -6, 0, 5, 5, 6, .metal(0xB9BEC2)), (9, -5, 6, 3, 3, 1, bronze), z: counter)
    for cx in [-10, -6, -2] { s.paint(cx, 4, counter, 2, 2, 2, .stone(0xF3EEE4)) }
    s.place((18, -8, -2, 4, 2, 2, steel), (18, 6, -2, 4, 2, 2, steel), (21, -8, -2, 1, 16, 2, grain), z: counter)
    Voxels.corners(x: (-17, 15), y: (-11, 9)) { s.paint($0, $1, counter, 2, 2, awningZ - counter, steel) }
    for (stripe, x) in pitches(-half, half, 4).enumerated() { let width = min(4, half - x), red = stripe % 2 == 0, color: UInt32 = red ? 0xD9534A : 0xF6EBDD
      s.lay(Ink(color), (x, -15, awningZ, width, 30, 3), (x, 14, awningZ - (red ? 3 : 2), width, 1, 3)) }
    s.place((-half, -15, awningZ + 3, 2 * half, 30, 1, 0xC2463E), (0, 12, awningZ - 3, 1, 1, 3, steel), (-1, 11, awningZ - 7, 3, 3, 4, .glass(0xFFC779, lantern)))
    let balloons: [(Int, Int, UInt32)] = [(-16, -18, 0xE85D5D), (-11, -side + 2, 0xF2C14E), (-20, -14, 0x5EA4D8), (-9, -14, 0x7CC07A), (-15, -side + 3, 0xC77DD0)], knot = (x: -16, y: -10, z: awningZ + 4)
    for (index, (bx, by, colour)) in balloons.enumerated() { let bob = Int((sin(Double(frame & 3) * .pi / 2 + Double(index) * 1.3) * 1.2).rounded()), rest = h - (index % 2) * 3 - (index == 4 ? 2 : 0)
      let top = index == 0 ? h : max(knot.z + 6, min(h, rest + min(0, bob) + (index % 2 == 0 ? -bounce : bounce))), rise = top - 4 - knot.z
      for step in 0..<rise { let t = Double(step) / Double(max(1, rise)), sx = knot.x + Int((Double(bx - knot.x) * t).rounded()), sy = knot.y + Int((Double(by - knot.y) * t).rounded())
        s.paint(sx, sy, knot.z + step, 1, 1, 1, 0xE9E3D8) }
      s.lay(Ink(colour), (bx - 1, by - 1, top - 4, 3, 3, 4), (bx - 2, by - 1, top - 3, 5, 3, 2), (bx - 1, by - 2, top - 3, 3, 5, 2)) } } }
  static var cartLanternHeight: CGFloat { Scale.world(awningZ - 5) } }
private func voxelHash(_ x: Int, _ y: Int, _ seed: Int = 0) -> UInt32 { let bits = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663 ^ seed &* 83_492_791)
  return (bits ^ (bits >> 13)) &* 0x5BD1E995 }
func equalRuns<Value: Equatable>(in range: Range<Int>, maximum: Int = .max, value: (Int) -> Value, emit: (Int, Int, Value) -> Void) { var start = range.lowerBound
  while start < range.upperBound { let current = value(start)
    var end = start + 1
    while end < range.upperBound, end - start < maximum, value(end) == current { end += 1 }
    emit(start, end - start, current)
    start = end } }
struct CityTerrainField {
  static let scale = CityScale.terrainScale, pitch: CGFloat = 0.5, chunkSide: CGFloat = 12
  private static let cellTexels = Int(pitch * CityScale.density(CityScale.terrainScale)), chunkCells = Int(chunkSide / pitch)
  struct Chunk { let key: String, origin: CGPoint, box: CityWorldBox, screenBounds: CGRect, stack: Voxels }
  static let cutDepth: CGFloat = 32
  /// The land floats. Its underside hangs lowest beneath the near corner, under the bay, and breaks into stalactites.
  private static func hang(_ along: CGFloat, of span: CGFloat) -> CGFloat {
    let t = Curve.unit(along / max(1, span)), keel = 6 + 17 * Curve.ss(0, 0.75, t)
    let mass = 0.5 + 0.5 * sin(along * 0.052 + 1.4 * sin(along * 0.023)), notch = 0.5 + 0.5 * sin(along * 0.21 + 1.3 * sin(along * 0.09))
    return min(cutDepth, keel * (0.55 + 0.45 * mass) + 7 * mass * mass * notch) }
  // Exposed south and east faces meet precisely at the plate corner. Keep a
  // continuous back wall behind the fractured courses. The protrusions have
  // real top and return faces, and do not expand the walkable boundary.
  private static func cutFaces(_ land: CGRect) -> [Chunk] {
    let density = CityScale.density(CityScale.terrainScale), depth = Int((cutDepth * density).rounded())
    var result = [Chunk]()
    for east in [false, true] {
      let span = east ? land.height : land.width, length = Int((span * density).rounded())
      for offset in stride(from: 0, to: length, by: chunkCells * cellTexels) {
        let run = min(chunkCells * cellTexels, length - offset), start = CGFloat(offset) / density
        let origin = CGPoint(x: east ? land.maxX : land.minX + start, y: east ? land.minY + start : land.maxY)
        var stack = Voxels(silhouetteInk: false)
        func block(_ x: Int, _ low: Int, _ high: Int, _ w: Int, _ out: Int, _ paint: Voxels.Paint) {
          if east { stack.paint(-1, x, -high, out + 1, w, high - low, paint) }
          else { stack.paint(x, -1, -high, w, out + 1, high - low, paint) }
        }
        let seed = east ? 74 : 23
        var top = 0, row = 0
        while top < depth {
          let base = min(depth, top + (row == 0 ? 10 : 19 + hash(row, seed, 8) % 10))
          var x = 0
          while x < run {
            let h = hash(offset + x, row, seed), w = min(run - x, 16 + h % 37)
            let base = min(base, Int((hang((CGFloat(offset + x) + CGFloat(w) / 2) / density, of: span) * density).rounded()))
            guard base > top else { x += w; continue }
            let out = row == 0 ? 2 : 1 + (h >> 4) % 10
            let tone: Voxels.Paint
            switch row {
            case 0: tone = .init(h & 1 == 0 ? 0x629047 : 0x69894B, .meadow)
            case 1: tone = .stone(h & 1 == 0 ? 0x936440 : 0xB08354)
            case 2...4: tone = .stone([0x796D64, 0x646474, 0x777680, 0x606379][h & 3])
            default: tone = .init([0x494B5D, 0x444756, 0x3A4053, 0x363B4F][h & 3], .slate)
            }
            block(x, top, base, w, out, tone)
            if w >= 12 && base - top > 7 {
              let lip = min(w - 1, 5 + (h >> 5) % 17), u = x + h % (w - lip)
              if row == 0 { block(u, base - 3, base + 2 + h % 9, lip, 4, .leaf(0x648144)) }
              else {
                block(u, top + 2, top + 4 + h % 4, lip, out + 2, .stone(row == 1 ? 0xB88754 : row > 4 ? 0x515468 : 0x89878B))
                if h % 3 == 0 { block(x, top + 1, base - 1, 2, out + 1, .init(0x383947, .slate)) }
              }
            }
            x += w
          }
          top = base; row += 1
        }
        let width = CGFloat(run) / density, lip = 12 / density
        let box = CityWorldBox(x: origin.x - (east ? 1 / density : 0), y: origin.y - (east ? 0 : 1 / density),
          w: east ? lip : width, d: east ? width : lip, z0: -cutDepth, z1: 0)
        result.append(.init(key: "terrain.cut.\(seed).\(offset).\(run)", origin: origin, box: box,
                            screenBounds: box.projectedBounds.cityInset(-2), stack: stack))
      }
    }
    return result
  }
  var bounds: CGRect { grid.bounds }
  let chunks: [Chunk], projectedBounds: CGRect, canyon: CanyonTerrain?
  private let index: CitySceneStaticPaths.ProjectedCullIndex, grid: Grid, river, island: WorldSpace.Statics.Polygon?
  init(bounds: CGRect, roads: CityRoadNetwork, walks: CityPathGraph, occupancy: WorldSpace.Statics, reserves: [CGRect], hills: [CitySceneStaticPaths.Hill], island: [(CGFloat, CGFloat)], canyon: CanyonTerrain? = nil) {
    var grid = Grid(bounds: bounds), urban = CGRect.null
    for r in roads.segments { let pad = r.hasSidewalks ? CityRoadNetwork.sidewalkWidth(forHalf: r.half) : 0
      if r.layer == .city { urban = urban.union(CGRect.citySpan(r.a, r.b).cityInset(-r.half - pad)) }
      if r.isGrid { grid.flatten(roads.asphaltRect(for: r).cityInset(-pad), skirt: r.layer == .country ? 2.1 : 1.5) }
      else { grid.flatten(from: r.a, to: r.b, reach: r.half + pad, skirt: 2.1) } }
    for f in occupancy.footprints { switch f.tag {
      case .plot, .hospital, .triageLawn, .parkingLot, .parkingDriveway:
        if f.tag != .plot || f.mainland > 0 { urban = urban.union(f.rect) }
        grid.flatten(f.rect, skirt: 2.2)
      case .campClearing, .bridge: grid.flatten(f.rect, skirt: 2.2)
      case .activity, .fixture, .prop, .lamp, .intersection, .parkedCar: grid.flatten(f.rect, skirt: 1.5)
      default: break } }
    // A clearing alone can leave its entrance sealed by a full-height bank.
    // Grade every mainland foot link before generating either voxels or solids.
    let edges = walks.neighbors, width = max(CityScale.sidewalkWidth / 2, 2 * CGFloat(Locomotion.Kind.civilian.trait.radius))
    for a in walks.nodes where a.deckOrd == 0 {
      for j in edges[a.id] where j > a.id && walks.nodes[j].deckOrd == 0 {
        grid.flatten(from: a.point, to: walks.nodes[j].point, reach: width, skirt: CityScale.sidewalkWidth)
      }
    }
    for r in reserves { grid.flatten(r, skirt: 2.5) }
    if let canyon { for rect in canyon.bay.rects { grid.flatten(rect, skirt: 2.5) } }
    (self.canyon, river, self.island) = (canyon, occupancy.polygons.first { $0.tag == .river }, island.isEmpty ? nil : .init(points: island.map(CGPoint.init(city:)), tag: .terrain))
    if let river { grid.flatten(river, skirt: 2.5) }
    grid.shape(hills: hills, urban: urban)
    (self.grid, openings, chunks) = (grid, Self.openings(grid), grid.makeChunks() + Self.cutFaces(bounds))
    let screens = chunks.map(\.screenBounds)
    (projectedBounds, index) = (screens.reduce(CGRect.null) { $0.union($1) }, .init(bounds: screens, cellSize: 85)) }
  /// What the lowest course of a hill is turfed with.
  static let turf: UInt32 = 0x6E994D
  private static let apron: CGFloat = 14, apronCells = 4
  /// Distance to the nearest hill, sampled every two units, with a margin so that the edge of the land is not taken for one.
  private let openings: (columns: Int, rows: Int, far: [CGFloat])
  private static func openings(_ grid: Grid) -> (columns: Int, rows: Int, far: [CGFloat]) { let n = apronCells, margin = 5
    let columns = (grid.columns + n - 1) / n + 2 * margin, rows = (grid.rows + n - 1) / n + 2 * margin
    var far = [CGFloat](repeating: .greatestFiniteMagnitude, count: columns * rows)
    for j in 0..<grid.rows { for i in 0..<grid.columns where grid.heights[j * grid.columns + i] > 0 { far[(j / n + margin) * columns + i / n + margin] = 0 } }
    cityChamfer(&far, columns, rows)
    return (columns, rows, far) }
  /// 0 at the foot of a hill, 1 out on the open meadow. Paint fades by it, so the two never meet in a line.
  func openness(_ x: CGFloat, _ y: CGFloat) -> CGFloat { let side = Self.pitch * CGFloat(Self.apronCells), u = (x - grid.bounds.minX) / side + 4.5, v = (y - grid.bounds.minY) / side + 4.5
    let i = Int(u.rounded(.down)), j = Int(v.rounded(.down)), (columns, rows, far) = openings
    guard i >= 0, j >= 0, i + 1 < columns, j + 1 < rows else { return 1 }
    let a = u - CGFloat(i), b = v - CGFloat(j), k = j * columns + i
    let distance = (far[k] * (1 - a) + far[k + 1] * a) * (1 - b) + (far[k + columns] * (1 - a) + far[k + columns + 1] * a) * b
    return Curve.ease(min(1, max(0, distance) * side / Self.apron)) }
  func elevation(_ x: CGFloat, _ y: CGFloat) -> CGFloat { let point = CGPoint(x: x, y: y)
    if let canyon, let bed = canyon.bedrockZ(at: point) { return max(bed, canyon.level(at: point)) }
    if river?.contains(point) == true, island?.contains(point) != true { return Water.surfaceZ }
    return grid.cellIndex(x, y).map { CGFloat(grid.heights[$0]) / CityScale.density(CityScale.terrainScale) } ?? 0 }
  // The rendered banks have vertical risers. Use the exact occupied cells,
  // not the chunk bounds (which include the paths between two banks).
  func registerBanks(in solids: inout WorldSpace.Statics) {
    var runs: [Range<Int>: Int] = [:]
    for row in 0...grid.rows {
      var next: [Range<Int>: Int] = [:]
      if row < grid.rows {
        let base = row * grid.columns
        var col = 0
        while col < grid.columns {
          guard grid.heights[base + col] > 0 else { col += 1; continue }
          let start = col
          repeat { col += 1 } while col < grid.columns && grid.heights[base + col] > 0
          let span = start..<col
          next[span] = runs.removeValue(forKey: span) ?? row
        }
      }
      for span in runs.keys.sorted(by: { $0.lowerBound < $1.lowerBound }) {
        let start = runs[span]!, pitch = Self.pitch
        solids.register(rect: CGRect(x: bounds.minX + CGFloat(span.lowerBound) * pitch,
          y: bounds.minY + CGFloat(start) * pitch, width: CGFloat(span.count) * pitch,
          height: CGFloat(row - start) * pitch), tag: .terrain)
      }
      runs = next
    }
  }
  func visibleChunks(intersecting rect: CGRect) -> [Int] { index.indices(intersecting: rect) }
  func foothillPines(avoiding forest: [Tree], occupancy: WorldSpace.Statics) -> [Tree] { var pines: [Tree] = []
    let (rows, columns) = (grid.rows, grid.columns), site = 7
    let blocked: Set<WorldSpace.Statics.Tag> = [.road, .avenue, .river, .bridge, .parkingLot, .parkingDriveway, .plot, .lamp, .campground, .campClearing, .woodland, .prop, .parkedCar, .activity, .fixture, .tree]
    scanTiles(columns - 1, rows - 1, from: (1, 1), step: site) { col, row in let grove = Self.noise(CGFloat(col) / 19, CGFloat(row) / 19, 53)
      if grove < -0.34 || (grove < 0.12 && Self.hash(col, row, 43) % 3 == 0) { return }
      var best: (rank: Int, i: Int, j: Int, roll: Int)?
      scanTiles(min(col + site, columns - 1), min(row + site, rows - 1), from: (col, row)) { i, j in let k = j * columns + i, h = grid.heights[k]
        guard (36...108).contains(h), grid.mask[k] == 255 else { return }
        let w = grid.heights[k - 1], e = grid.heights[k + 1], n = grid.heights[k - columns], s = grid.heights[k + columns], step = Int(max(h, w, e, n, s) - min(h, w, e, n, s))
        guard step <= 12 else { return }
        let roll = Self.hash(i, j, 47), rank = roll % 64 - step * 5
        if rank > (best?.rank ?? .min) { best = (rank, i, j, roll) } }
      guard let (_, i, j, roll) = best else { return }
      let p = grid.center(i, j), x = p.x + CGFloat(roll % 13 - 6) * 0.004, y = p.y + CGFloat(roll / 13 % 13 - 6) * 0.004
      func clear(_ trees: [Tree], _ gap: CGFloat) -> Bool { !trees.contains { abs($0.x - x) < gap && abs($0.y - y) < gap } }
      guard clear(forest, 2.4), clear(pines, 2), occupancy.isClear(rect: CGPoint(x: x, y: y).citySquare(0.7), blockedBy: blocked) else { return }
      pines.append(.init(x: x, y: y, size: 2.7 + CGFloat(roll % 8) * 0.1, prefersPine: true)) }
    return pines }
  func contactSurface(x: CGFloat, y: CGFloat, radius: CGFloat, z: CGFloat) -> Path { var path = Path()
    guard let center = grid.cellIndex(x, y) else { return path }
    let pitch = Self.pitch, r = Int(ceil(radius / pitch)), i = center % grid.columns, j = center / grid.columns, h = Int16((z * CityScale.density(CityScale.terrainScale)).rounded())
    scanTiles(min(grid.columns, i + r + 1), min(grid.rows, j + r + 1), from: (max(0, i - r), max(0, j - r))) { col, row in guard grid.heights[row * grid.columns + col] == h else { return }
      let x = bounds.minX + CGFloat(col) * pitch, y = bounds.minY + CGFloat(row) * pitch
      path.cityQuad(Iso.project(x, y, z), Iso.project(x + pitch, y, z),
                    Iso.project(x + pitch, y + pitch, z), Iso.project(x, y + pitch, z)) }
    return path }
  private struct Grid { let bounds: CGRect, columns, rows: Int
    var heights: [Int16], mask: [UInt8]
    init(bounds: CGRect) { (self.bounds, columns, rows) = (bounds, Int(bounds.width / pitch), Int(bounds.height / pitch))
      (heights, mask) = (.init(repeating: 0, count: columns * rows), .init(repeating: 255, count: columns * rows)) }
    func cellIndex(_ x: CGFloat, _ y: CGFloat) -> Int? { let u = (x - bounds.minX) / pitch, v = (y - bounds.minY) / pitch
      return u >= 0 && v >= 0 && u < CGFloat(columns) && v < CGFloat(rows) ? Int(v) * columns + Int(u) : nil }
    func center(_ i: Int, _ j: Int) -> CGPoint { .init(x: bounds.minX + (CGFloat(i) + 0.5) * pitch, y: bounds.minY + (CGFloat(j) + 0.5) * pitch) }
    private static let cellMargin = pitch * 2.squareRoot() / 2
    private mutating func cells(_ rect: CGRect, _ visit: (inout Self, Int, CGPoint) -> Void) {
      let left = max(0, Int(((rect.minX - bounds.minX) / pitch).rounded(.down))), top = max(0, Int(((rect.minY - bounds.minY) / pitch).rounded(.down)))
      let right = min(columns, Int(ceil((rect.maxX - bounds.minX) / pitch))), bottom = min(rows, Int(ceil((rect.maxY - bounds.minY) / pitch)))
      scanTiles(right, bottom, from: (left, top)) { i, j in let k = j * columns + i
        if mask[k] != 0 { visit(&self, k, center(i, j)) } } }
    private mutating func grade(_ rect: CGRect, skirt: CGFloat, distance: (CGPoint) -> CGFloat) { cells(rect.cityInset(-skirt - Self.cellMargin)) { grid, k, p in let d = max(0, distance(p) - Self.cellMargin)
        if d < skirt { grid.mask[k] = min(grid.mask[k], UInt8((Curve.ease(d / skirt) * 255).rounded())) } } }
    mutating func flatten(_ rect: CGRect, skirt: CGFloat) { grade(rect, skirt: skirt, distance: rect.cityDistance(to:)) }
    mutating func flatten(from a: CGPoint, to b: CGPoint, reach: CGFloat, skirt: CGFloat) { grade(CGRect.citySpan(a, b).cityInset(-reach), skirt: skirt) { cityPointSegmentDistance($0, a, b) - reach } }
    mutating func flatten(_ polygon: WorldSpace.Statics.Polygon, skirt: CGFloat) { cells(polygon.bounds) { grid, k, p in if polygon.contains(p) { grid.mask[k] = 0 } }
      for i in polygon.points.indices { flatten(from: polygon.points[i], to: polygon.points[(i + 1) % polygon.points.count], reach: 0, skirt: skirt) } }
    private static let turfStep = 18, turfLimit = 72
    // A rise needs a 2:1 landing plus an exposed sod edge on both sides.
    // Otherwise a four-cell roadside remnant reads as a freestanding wall.
    // Each square supports all its cells, so this opening is safe in place.
    private static func landingSide(_ course: Int) -> Int { 2 * (course / cellTexels + 1) }
    private func hasLanding(_ i: Int, _ j: Int, at course: Int) -> Bool {
      let side = Self.landingSide(course), level = Int16(course)
      func spans(_ x: Int, _ y: Int) -> Bool {
        let start = y * columns + x
        for k in start..<(start + side) where heights[k] < level { return false }
        return true
      }
      // Try each horizontal span containing this cell; count consecutive rows
      // on both sides of its row, stopping as soon as a square fits.
      var left = max(0, i - side + 1)
      while left <= min(i, columns - side) {
        if spans(left, j) {
          var first = j
          while first > max(0, j - side + 1), spans(left, first - 1) { first -= 1 }
          var end = j + 1
          while end < min(rows, first + side), spans(left, end) { end += 1 }
          if end - first == side { return true }
        }
        left += 1
      }
      return false
    }
    mutating func shape(hills: [CitySceneStaticPaths.Hill], urban: CGRect) { func offset(_ n: Int) -> CGFloat { (CGFloat(n) + 0.5) * pitch }
      let north = (0..<columns).map { Ridge(along: offset($0), length: bounds.width, phase: 0.7) }, west = (0..<rows).map { Ridge(along: offset($0), length: bounds.height, phase: 1.5) }
      scanTiles(columns, rows) { i, j in let k = j * columns + i
        guard mask[k] != 0 else { return }
        let height = Field.highland(offset(i), offset(j), width: bounds.width, depth: bounds.height, north: north[i], west: west[j])
        heights[k] = Self.quantize(height, mask: mask[k]) }
      if !urban.isNull {
        // Include one landing beyond the last lot, across its graded skirt.
        let reach = CGFloat(Self.landingSide(Self.turfLimit - Self.turfStep)) * pitch
        cells(urban.cityInset(-reach)) { grid, k, _ in
          var top = Int(grid.heights[k])
          guard top > 0, top < Self.turfLimit else { return }
          let i = k % grid.columns, j = k / grid.columns
          while top > 0, !grid.hasLanding(i, j, at: top) { top -= Self.turfStep }
          grid.heights[k] = Int16(top)
        }
      }
      for hill in hills { cells(CityVoxelTerrain.hillFootprint(hill)) { grid, k, p in let x = (p.x - hill.x) / hill.radius, y = (p.y - hill.y) / hill.radius, radius = hypot(x, y)
          guard radius < 1 else { return }
          let lobes = 0.91 + 0.09 * Field.noise(x * 2.8, y * 2.8, 18), t = (radius - 0.12) / (lobes - 0.12)
          grid.heights[k] = max(grid.heights[k], Self.quantize(hill.height * (1 - Curve.ease(t)), mask: grid.mask[k])) } } }
    /// Landings are full courses, not fine height contours painted on the meadow.
    private static func quantize(_ height: CGFloat, mask: UInt8) -> Int16 { let grade = CGFloat(mask) / 255, z = height * grade * (height < 1 ? grade : 1), pitch = z < 6 ? turfStep : 27
      return Int16(Int((z * CityScale.density(CityScale.terrainScale) / CGFloat(pitch)).rounded(.down)) * pitch) }
    private func height(_ i: Int, _ j: Int) -> Int { i >= 0 && i < columns && j >= 0 && j < rows ? Int(heights[j * columns + i]) : 0 }
    private func floor(_ i: Int, _ j: Int, top: Int) -> Int { min(top, height(i + 1, j), height(i, j + 1)) }
    private typealias Cap = Voxels.Paint
    private static let meadow = Ink(Field.turf, .meadow), grass = Ink(0x65904B, .meadow)
    private static let alpine: [Cap] = [Ink(0x778772, .slate), Ink(0x81907D, .slate), .leaf(0x648246)], granite: [Cap] = [.stone(0x9DA7AB), .stone(0xA5AFAB), Ink(0x949DA5, .slate)]
    private static let snow: [Cap] = [0xD8E5E6, 0xEDF1E9, 0xDEE6E7], sediment: [Cap] = [.stone(0x9B7250), .stone(0x815A40), .stone(0xA47754)]
    private static let claySeam = Cap.stone(0x665038)
    private static let rock: [Cap] = [Ink(0x727B80, .slate), .stone(0x83898A), .stone(0x84847D)]
    private func cap(_ i: Int, _ j: Int, top: Int) -> Cap { let z = CGFloat(top) / CityScale.density(CityScale.terrainScale)
      if z <= 3.7 { return z < 1.35 ? Self.meadow : Self.grass }
      let tone = Field.hash(i / 3, j / 3, 31), t = tone % 3, rise = CGFloat(tone % 4)
      if z > 10.8 && z > 12 + 1.2 * Field.noise(CGFloat(i) / 11, CGFloat(j) / 11, 39) { return Self.snow[t] }
      return z > 6.2 + rise * 0.24 ? Self.granite[t] : Self.alpine[t] }
    func makeChunks() -> [Chunk] { var chunks = [Chunk]()
      scanTiles(columns, rows, step: chunkCells) { i, j in if let cell = makeChunk(i, j) { chunks.append(cell) } }
      return chunks }
    private func makeChunk(_ col: Int, _ row: Int) -> Chunk? {
      let endX = min(col + chunkCells, columns), endY = min(row + chunkCells, rows), origin = CGPoint(x: bounds.minX + CGFloat(col) * pitch, y: bounds.minY + CGFloat(row) * pitch)
      var stack = Voxels(silhouetteInk: false), digest: UInt64 = 14_695_981_039_346_656_037, lo = (x: endX, y: endY, z: Int.max), hi = (x: col, y: row, z: 0)
      func emit(_ x: Int, _ y: Int, _ z: Int, _ width: Int, _ height: Int, _ color: Cap, depth: Int = Field.cellTexels) { stack.paint(x, y, z, width, depth, height, color)
        let shape = UInt64(x) << 40 | UInt64(y) << 16 | UInt64(z), paint = UInt64(width) << 48 | UInt64(depth) << 40 | UInt64(height) << 32 | UInt64(color.material.rawValue) << 24 | UInt64(color.color)
        digest = ((digest ^ shape) &* 1_099_511_628_211 ^ paint) &* 1_099_511_628_211 }
      for j in row..<endY { var i = col
        while i < endX { let top = height(i, j), start = i
          i += 1
          guard top > 0 else { continue }
          let surface = cap(start, j, top: top)
          var bottom = floor(start, j, top: top)
          while i < endX, height(i, j) == top, cap(i, j, top: top) == surface { (bottom, i) = (min(bottom, floor(i, j, top: top)), i + 1) }
          let x = (start - col) * cellTexels, y = (j - row) * cellTexels, width = (i - start) * cellTexels
          let turfed = top < Self.turfLimit, capBase = top - (turfed ? 4 : 3)
          var z = min(bottom, capBase)
          lo = (min(lo.x, start), min(lo.y, j), min(lo.z, z))
          hi = (max(hi.x, i), max(hi.y, j + 1), max(hi.z, top))
          let roll = Field.hash(start, j, 73)
          let wallTop = turfed && capBase - z >= 8 ? capBase - 3 : capBase
          while z < wallTop { let band = z / 9, upper = min(wallTop, (band + 1) * 9), strata = turfed ? Self.sediment : Self.rock
            emit(x, y, z, width, upper - z, strata[(band + roll / 4) % strata.count])
            z = upper }
          if wallTop < capBase { emit(x, y, wallTop, width, capBase - wallTop, Self.claySeam) }
          emit(x, y, capBase, width, top - capBase, surface)
          if turfed, top > bottom { let ledge = start + roll % (i - start), lx = (ledge - col) * cellTexels
            if roll & 3 != 0 { CityGround.rim(roll, drop: top - height(ledge, j + 1), green: true) { low, h, ink in
                emit(lx + roll % 4, y + cellTexels, top - low, 4 + (ink.material == .foliage ? roll % 2 : 0), h, ink, depth: 1) } }
            if roll & 3 != 1 { CityGround.rim(roll, drop: top - height(i, j), green: true) { low, h, ink in
                emit(x + width, y + (roll >> 4) % 4, top - low, 1, h, ink, depth: 4) } } }
          if surface.material == .meadow { for cell in pitches(start, i, 3) {
              let seed = Field.hash(cell, j, 89)
              guard seed % 5 == 0 else { continue }
              let gx = (cell - col + seed % min(3, i - cell)) * cellTexels + 2, gy = y + 2 + (seed >> 6) % 4
              // A tussock: a dark heart, blades of three heights and one in flower or seed.
              emit(gx, gy, top, 4, 1, .leaf(0x4F773F), depth: 2)
              emit(gx, gy + 1, top + 1, 1, 1 + seed / 5 % 2, .leaf(0x658E4A), depth: 1)
              emit(gx + 2, gy, top + 1, 1, 3, .leaf(0x658E4A), depth: 1)
              emit(gx + 4, gy + 1, top, 1, 2 + seed / 10 % 2, .leaf(0x8CA85F), depth: 1)
              emit(gx + 2, gy, top + 4, 1, 1, .leaf(seed % 4 == 0 ? 0xCDC18C : 0x8CA85F), depth: 1)
              hi.z = max(hi.z, top + 5) } } } }
      guard hi.z > 0 else { return nil }
      let box = CityWorldBox(x: bounds.minX + CGFloat(lo.x) * pitch, y: bounds.minY + CGFloat(lo.y) * pitch,
                   w: CGFloat(hi.x - lo.x) * pitch, d: CGFloat(hi.y - lo.y) * pitch, z0: CGFloat(lo.z) / CityScale.density(CityScale.terrainScale), z1: CGFloat(hi.z) / CityScale.density(CityScale.terrainScale))
      return .init(key: "terrain.chunk.\(digest)", origin: origin, box: box, screenBounds: box.projectedBounds.cityInset(-2), stack: stack) } }
  private struct Ridge { let spine, rise, shoulderRise, shoulderRun, fade: CGFloat
    init(along: CGFloat, length: CGFloat, phase: CGFloat) { let bend = noise(along / 14, phase * 5, 57), folds = noise(along / 8.5, phase * 5, 61), mass = noise(along / 25, phase * 5, 67)
      spine = 8.6 + 2.3 * sin(along * 0.12 + phase) + 1.6 * bend
      rise = 10.5 + 2.1 * sin(along * 0.23 + phase + 1.3 * mass) + 1.7 * folds + 0.9 * mass
      (shoulderRise, shoulderRun, fade) = (2.5 + 1.1 * bend + 0.55 * folds, 13.4 + 2.3 * mass - 1.1 * bend, 1 - Curve.ease((along / length - 0.74) / 0.23)) }
    func height(cross: CGFloat, broad: CGFloat, cut: CGFloat, scree: CGFloat) -> CGFloat { let inner = cross - spine, crest = 1 - Curve.ease(abs(inner) / (inner > 0 ? shoulderRun + 4.6 + 1.4 * broad : 9.8))
      let buttress = 1 - Curve.ease(abs(inner - 10.6 - 2.2 * cut) / shoulderRun), shoulder = buttress * (shoulderRise + 1.05 * broad)
      return max(0, crest * (rise + broad * 1.9 + cut * 0.8 + scree * 0.35) + shoulder) * fade } }
  private static func highland(_ u: CGFloat, _ v: CGFloat, width: CGFloat, depth: CGFloat, north: Ridge, west: Ridge) -> CGFloat {
    let broad = noise(u / 12, v / 12, 7), cut = noise(u / 5.2, v / 5.2, 13), inRim = (north.fade > 0 && v < 39) || (west.fade > 0 && u < 39), scree = inRim ? noise(u / 2.1, v / 2.1, 19) : 0
    let north = north.height(cross: v, broad: broad, cut: cut, scree: scree), west = west.height(cross: u, broad: broad, cut: cut, scree: scree)
    let rim = max(north, west) + 0.12 * min(north, west), meadow = max(0, 0.18 + 3.55 * broad + 0.42 * cut), plateLip = Curve.ease(min(u, v, width - u, depth - v) / 4.7)
    return max(meadow, rim) * plateLip }

  private static func noise(_ u: CGFloat, _ v: CGFloat, _ seed: Int) -> CGFloat { let x = Int(floor(u)), y = Int(floor(v)), s = Curve.ease(u - CGFloat(x)), t = Curve.ease(v - CGFloat(y))
    func at(_ i: Int, _ j: Int) -> CGFloat { CGFloat(hash(i, j, seed)) / 32_767.5 - 1 }
    func row(_ j: Int) -> CGFloat { let a = at(x, j)
      return a + (at(x + 1, j) - a) * s }
    let top = row(y), bottom = row(y + 1)
    return top + (bottom - top) * t }
  private static func hash(_ a: Int, _ b: Int, _ c: Int) -> Int { let h = voxelHash(a, b, c)
    return Int((h ^ (h >> 15)) & 0xFFFF) } }
struct CityGrassForce { let center: CGPoint, radius, strength, spin: CGFloat
  func velocity(at root: CGPoint, time: CGFloat) -> CGVector {
    let x = root.x - center.x, y = root.y - center.y, d = hypot(x, y)
    guard d > 0.01, d < radius else { return .zero }
    let u = d / radius, a = (1 - u) * strength / d
    let pulse = 0.38 + 0.62 * CGFloat(max(0, Motion.wave(Double(time), hz: -5.4 / (2 * .pi), phase: Double(u * 13 + spin * 2))))
    return .init(dx: (x - spin * y) * a * pulse, dy: (y + spin * x) * a * pulse) }
}
extension CityRenderer {
  func drawCourtWind(_ context: inout CityInk, center: CGPoint, ufo: CityWorldDirector.UFOEvent, time: Double, sample: CityPalette.Sample) {
    let field = CityGrassForce(center: ufo.worldCenter, radius: 6, strength: ufo.beam * 2.3, spin: 1.9)
    let grid = CityPixelGrid.detail, clock = reduceMotion ? 0 : CGFloat(time)
    var lawn = Path(), grass = Path(), gold = Path()
    let tuftW = grid.snap(5), tuftH = grid.snap(3.8)
    for i in -10...10 {
      for j in -10...10 { let hash = voxelHash(i, j, 41)
        guard i*i + j*j <= 90 + (hash & 15) else { continue }
        let x = center.x + CGFloat(i) * 0.42, y = center.y + CGFloat(j) * 0.42, z = CityScale.plotSlabHeight
        let p = Iso.project(x, y, z)
        lawn.addRect(grid.rect(p.x - tuftW / 2, p.y - tuftH / 2, tuftW, tuftH))
        let v = field.velocity(at: CGPoint(x: x, y: y), time: clock)
        let tip = Iso.project(x + v.dx * 0.54, y + v.dy * 0.54, z + 0.24 + CGFloat(hash & 3) * 0.07)
        if hash & 3 == 0 || abs(v.dx) + abs(v.dy) > 1.6 { grid.addLine(&gold, from: p, to: tip, cells: 2) }
        else { grid.addLine(&grass, from: p, to: tip) } }
    }
    for (path, color) in [(lawn, 0x477E42), (grass, 0x97CC48), (gold, 0xFADB58)] {
      let tint = atmosphere.grade.vegetation(cityRGB(color), top: true)
      context.fill(path, with: .color(nightified(tint, sample: sample)), style: FillStyle(antialiased: false)) }
  }
  func drawMeadowWind(_ context: inout CityInk, frame: CityFrameState, detail: CityDetail, visible: CGRect, sample: CityPalette.Sample) {
    guard !reduceMotion else { return }
    let storm = frame.mood.tier == .storm, fantasy = frame.fantasy, ufo = frame.ufo, kaiju = frame.kaiju
    guard storm || ufo.beam > 0.023 || fantasy.dragon != nil || fantasy.kaiju.skyBeam > 0 || kaiju.state == .heatPatrol || kaiju.roar > 0.03 else { return }
    let viewport = Iso.groundWindow(visible.cityInset(-12)).intersection(staticPaths.groundWorldBounds)
    guard !viewport.isEmpty else { return }
    var forces: [CityGrassForce] = [], reach = CGRect.null
    func source(_ center: CGPoint, _ radius: CGFloat, _ strength: CGFloat, _ spin: CGFloat) {
      let footprint = center.citySquare(radius)
      guard strength > 0.04, viewport.intersects(footprint) else { return }
      forces.append(.init(center: center, radius: radius, strength: strength, spin: spin))
      reach = reach.union(footprint) }
    source(ufo.worldCenter, 15, ufo.beam * 1.8, 1.65)
    if let dragon = fantasy.dragon, dragon.z < 34 {
      let beat = CGFloat(0.63 + 0.37 * sin(dragon.wing * 2 * .pi))
      let downwash = CGFloat(dragon.opacity) * (34 - dragon.z) / 12
      source(.init(x: dragon.x - 2 * cos(dragon.heading), y: dragon.y - 2 * sin(dragon.heading)), 13, beat * downwash, -0.67)
    }
    if kaiju.state == .heatPatrol || kaiju.roar > 0.03 {
      let footfall = max(kaiju.roar, (1 - abs(2 * kaiju.step - 1)) * 0.48)
      source(.init(x: kaiju.x, y: kaiju.y), 13, footfall, 0.55) }
    if let target = fantasy.kaiju.target { source(target, 20, fantasy.kaiju.skyBeam * 2, 0.74) }
    let area = storm ? viewport : viewport.intersection(reach)
    guard !area.isEmpty else { return }
    let step: CGFloat = storm ? (detail.overview ? 4.1 : 2.5) : (detail.overview ? 2.2 : 1.28)
    let grid = CityPixelGrid.detail, clock = CGFloat(frame.beat)
    let columns = Int(floor(area.minX / step))...Int(floor(area.maxX / step))
    let rows = Int(floor(area.minY / step))...Int(floor(area.maxY / step))
    var roots = Path(), mids = Path(), gold = Path()
    for row in rows { for col in columns { let hash = voxelHash(col, row, 81)
      if hash & 7 == 0 { continue }
      let x = (CGFloat(col) + 0.16 + CGFloat((hash >> 4) & 15) * 0.048) * step
      let y = (CGFloat(row) + 0.16 + CGFloat((hash >> 8) & 15) * 0.048) * step
      let p = Iso.project(x, y), world = CGPoint(x: x, y: y)
      guard visible.contains(p) else { continue }
      let gust = storm ? (0.21 + 0.45 * CGFloat(max(0, Motion.wave(frame.beat, hz: 3.2 / (2 * .pi), phase: Double(-x * 0.20 + y * 0.16))))) * CGFloat(frame.mood.wind) : 0
      var dx = gust, dy = -gust * 0.41
      for force in forces { let v = force.velocity(at: world, time: clock)
        dx += v.dx
        dy += v.dy }
      let power = dx * dx + dy * dy
      guard power > 0.014, staticPaths.terrain.elevation(x, y) == 0,
            !staticPaths.groundCover.parcels.intersectsAny(world.citySquare(0.28)) else { continue }
      let speed = sqrt(power), length = min(1.0, speed), h = 0.41 + CGFloat((hash >> 15) & 3) * 0.085
      let bend = min(1.1, 1 / speed), rise = h * (1 - 0.57 * length)
      let knee = Iso.project(x + dx * bend * 0.17, y + dy * bend * 0.17, rise * 0.6)
      let tip = Iso.project(x + dx * bend * 0.69, y + dy * bend * 0.69, rise)
      grid.addLine(&roots, from: p, to: knee)
      let lit = length > 0.56 || (!storm && hash & 3 == 1)
      if lit { grid.addLine(&gold, from: knee, to: tip, cells: !storm && !detail.overview && length > 0.65 ? 2 : 1) }
      else { grid.addLine(&mids, from: knee, to: tip) }
    } }
    let crisp = FillStyle(antialiased: false)
    func blade(_ color: Int, top: Bool) -> Color {
      nightified(atmosphere.grade.vegetation(cityRGB(color), top: top), sample: sample)
    }
    if !roots.isEmpty { context.fill(roots, with: .color(blade(0x376B3B, top: false).opacity(0.74)), style: crisp) }
    if !mids.isEmpty { context.fill(mids, with: .color(blade(storm ? 0x82A05C : 0xB4CD63, top: true).opacity(0.75)), style: crisp) }
    if !gold.isEmpty { context.fill(gold, with: .color(blade(storm ? 0xABB76C : 0xE4D572, top: true).opacity(0.86)), style: crisp) }
  }
}
enum CityVoxelTerrain { static func hillFootprint(_ h: CitySceneStaticPaths.Hill) -> CGRect { CGPoint(x: h.x, y: h.y).citySquare(h.radius) }
  static func hillIsClear(_ h: CitySceneStaticPaths.Hill, occupancy o: WorldSpace.Statics) -> Bool { let rect = hillFootprint(h)
    return o.isClear(rect: rect.cityInset(-0.5), blockedBy: Set(WorldSpace.Statics.Tag.allCases)) && !o.touchesWater(rect, margin: 1.5) }
  static func auditHills(staticPaths: CitySceneStaticPaths) -> Int {
    let tags: Set<WorldSpace.Statics.Tag> = [.road, .avenue, .intersection, .plot, .plotCore, .parkingLot, .parkingDriveway, .parkingStall, .bridge, .campground, .campClearing, .activity, .river]
    var violations = 0
    for hill in staticPaths.hills { let rect = hillFootprint(hill)
      for footprint in staticPaths.occupancy.footprints where tags.contains(footprint.tag) && footprint.rect.intersects(rect) { violations += 1
        print("placement-audit VIOLATION: hill@\(hill.x),\(hill.y) vs \(footprint.tag.rawValue) rect \(footprint.rect)") }
      for polygon in staticPaths.occupancy.polygons where tags.contains(polygon.tag) && polygon.intersects(rect: rect) { violations += 1
        print("placement-audit VIOLATION: hill@\(hill.x),\(hill.y) touches the \(polygon.tag.rawValue) polygon") } }
    print("placement-audit: \(staticPaths.hills.count) hills, violations=\(violations)")
    return violations } }
extension CityRenderer {
  private func place(_ queue: inout CityLiveQueue, _ item: CitySceneEntity, _ key: String,
             lights: [CityPixelLight] = [], caster: CityRenderer? = nil, build: @escaping () -> Voxels) { let a = item.anchor, p = Iso.project(a.x, a.y, a.z)
    if let caster { queue.shadows.add { caster.drawVoxel(context: &$0, key: key, at: p, surfaceZ: a.z, build: build) } }
    queue.enqueue(item) { [self] in drawVoxel(context: &$0, key: key, at: p, surfaceZ: a.z, extraLights: lights, build: build) } }
  func drawVoxelTree(context: inout CityInk, tree: Tree, lollipop: Bool = false, surfaceZ: CGFloat = 0, wind: TreeWind? = nil) {
    let model = CityVoxelTree.model(for: tree, lollipop: lollipop), anchor = Iso.project(tree.x, tree.y, surfaceZ), scale = model.scale(tree)
    var crown = context
    if let world = worldSnapshot, let i = world.fixtures.fixture(at: .init(x: tree.x, y: tree.y)),
       world.fixtures.entries[i].kind == .tree {
      let entry = world.fixtures.entries[i], x = Float(world.fixtures.x[i]), b = Float(world.field.burnt[entry.cell]) / 255
      if x != 1 || b > 0 || world.fixtures.w[i] > 0 {
        let h = Int((5 * Structure.treeHeight(x)).rounded()), f = Int((4 * Structure.foliage(x, char: b)).rounded())
        let c = Int((3 * b).rounded()), angle = Int((3 * Curve.ss(0.6, 0, x)).rounded())
        let n = world.fixtures.direction(i), azimuth = Voxels.angleStep(heading: CGFloat(atan2(n.y, n.x)))
        let length = Int((6 * Curve.psi(1.2 * Float(world.fixtures.w[i]))).rounded())
        if length > 0 {
          let texels = CityScale.texels(entry.height * 0.82 * CGFloat(length) / 6)
          drawVoxel(context: &context, key: "log.\(texels).\(c)", at: anchor, angle: azimuth, surfaceZ: surfaceZ) {
            CityVoxelTree.log(length: texels, char: c) } }
        drawVoxel(context: &crown, key: "\(model.rawValue).h\(h).f\(f).c\(c).b\(angle)", at: anchor, angle: azimuth, surfaceZ: surfaceZ, scale: scale) {
          model.build(height: Float(h) / 5, foliage: Float(f) / 4, char: Float(c) / 3, bend: Float(angle) * .pi / 18) }
        return } }
    if let wind, !reduceMotion, let field = voxelFrame { let shear = model.windShear(gust: wind.gust), threshold = field.detail.motionFloor(height: model.height(tree))
      if shear >= threshold { let phase = Double(tree.x * 0.17 + tree.y * 0.11)
        let bend = shear * CGFloat(0.56 + 0.32 * Motion.wave(wind.beat, hz: 1.24 / (2 * .pi), phase: phase) + 0.12 * Motion.wave(wind.beat, hz: 2.74 / (2 * .pi), phase: phase))
        if bend >= threshold { crown.concatenate(.init(a: 1, b: 0, c: -bend, d: 1, tx: bend * anchor.y, ty: 0)) } } }
    let snow: UInt8
    if let f = worldSnapshot?.field, let i = f.index(CGPoint(x: tree.x, y: tree.y)) { snow = UInt8(15 * f.snowCover(i)) } else { snow = 0 }
    drawVoxel(context: &crown, key: model.rawValue, at: anchor, surfaceZ: surfaceZ, scale: scale, snow: snow, build: model.build) }
  func drawVoxelTreeShadow(context: inout CityInk, tree: Tree, lollipop: Bool, z: CGFloat) { let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
    drawVoxelShadow(context: &context, key: model.rawValue, at: Iso.project(tree.x, tree.y, z), scale: model.scale(tree), build: model.build) } }
/// Every plant with a stem comes from here: the woodland, the canyon's spruces and shrubs, saplings in the ruins and felled trunks.
enum CityVoxelTree: String { case pine = "tree.voxel.pine", spruce = "tree.voxel.pine.spruce", veteran = "tree.voxel.pine.veteran"
  case poplar = "tree.voxel.poplar", birch = "tree.voxel.birch", oak = "tree.voxel.oak", cherry = "tree.voxel.cherry", giant = "tree.voxel.giant"
  static func model(for t: Tree, lollipop: Bool = false) -> Self { if t.isGiant { return .giant }
    let key = t.speciesKey(lollipop: lollipop)
    if t.isBlooming(speciesKey: key) { return .cherry }
    return (0...4).contains(key) ? [.pine, .spruce, .veteran][t.form] : (5...7).contains(key) ? .poplar : (8...10).contains(key) ? .birch : .oak }
  private var profile: (height: Int, trunk: Int, crown: Int, side: CGFloat, top: CGFloat, bottom: CGFloat) { switch self {
    case .pine, .spruce, .veteran: (178, 7, 48, 62, 186, 12); case .poplar: (183, 4, 22, 28, 187, 7)
    case .birch: (170, 4, 42, 57, 179, 7); case .cherry: (150, 7, 60, 80, 164, 12)
    case .oak: (156, 9, 70, 96, 182, 15)
    case .giant: (Scale.giantTreeHeightTexels, Scale.giantTreeTrunkRadiusTexels, 70, 96, 182 + CGFloat(giantCrownLift), 22) } }
  func windShear(gust: Double) -> CGFloat { CGFloat(0.025 + 0.14 * gust) * (self == .giant ? 0.30 : 1) }
  func scale(_ tree: Tree) -> CGFloat { self == .giant ? Scale.giantTreeScale : CGFloat(tree.standardHeightTexels) / CGFloat(profile.height) }
  /// The same species grown to `height` world units.
  func scale(height: CGFloat) -> CGFloat { height / Scale.world(profile.height) }
  static func shrubScale(half: CGFloat) -> CGFloat { half / Scale.world(shrubHalf) }
  /// The bay's ledges are narrow, so slim spruces fill them; a broad pine stands only among the tallest.
  static func canyon(height: CGFloat, seed: Int) -> Self { height > 3.6 && seed.isMultiple(of: 4) ? .pine : .spruce }
  static func quarter(_ seed: Int) -> Int { Int(UInt(bitPattern: seed) >> 3 & 3) * 4 }
  func height(_ tree: Tree) -> CGFloat { self == .giant ? Scale.giantTreeHeight : Scale.world(tree.standardHeightTexels) }
  func trunkRadius(_ tree: Tree) -> CGFloat { Scale.world(profile.trunk) * scale(tree) }
  func canopyRadius(_ tree: Tree) -> CGFloat { Scale.world(profile.crown) * scale(tree) }
  func visualBounds(_ tree: Tree, baseZ: CGFloat = 0, includeWind: Bool = false) -> CGRect { let (_, _, _, side, top, bottom) = profile, foot = Iso.project(tree.x, tree.y, baseZ)
    let pitch = scale(tree) * CityScale.projectedTexel, halfWidth = (side + (includeWind ? top * windShear(gust: 1) : 0)) * pitch
    return CGRect(x: foot.x - halfWidth, y: foot.y - top * pitch, width: 2 * halfWidth, height: (top + bottom) * pitch) }
  private var giantCrownLift: Int { Scale.giantTreeHeightTexels - Self.oak.profile.height }
  func build(height: Float, foliage: Float, char: Float, bend: Float) -> Voxels {
    build().scorched(char: char, top: .infinity, density: foliage, canopy: Float(profile.height) * 0.27)
      .bent(hinge: Float(profile.height) * 0.12, angle: bend, flatten: height) }
  /// A felled trunk: bark in long plates, a pale broken end and the stubs of its limbs.
  static func log(length: Int, char: Int) -> Voxels {
    .sculpt { s in
      let tint: UInt32 = [0x76523C, CityVoxelRuins.burntTimber, CityVoxelRuins.char, 0x1F1A1B][char]
      let ridge: UInt32 = [0xA0714C, 0x7A5342, 0x4A4042, 0x332C2D][char], seam: UInt32 = [0x503A39, 0x43302C, 0x241F21, 0x141112][char]
      s.lay(.timber(tint), (0, -8, 4, length, 16, 8), (0, -6, 1, length, 12, 14), (2, -4, 15, max(1, length - 4), 8, 2))
      for (row, x) in pitches(0, length, 9).enumerated() { let run = min(8, length - x), n = noise(row, char, 3)
        s.lay(.timber(ridge), (x, -4 + n % 7, 16, run, 2, 1), (x, 7, 5 + n % 4, run, 1, 2))
        s.lay(.timber(seam), (x, -5 + n % 3 * 4, 14, run, 1, 2), (x, 7, 9 + n % 3, run, 1, 1)) }
      for (i, x) in pitches(17, length - 6, 26).enumerated() { let side = i.isMultiple(of: 2) ? 1 : -1, reach = 2 + noise(i, char, 5) % 3
        s.paint(x, side > 0 ? 7 : -7 - reach, 8, 4, reach, 4, .timber(tint)); s.paint(x + 1, side > 0 ? 7 + reach : -8 - reach, 9, 2, 1, 2, .timber(CityVoxelRuins.splinter)) }
      s.lay(.timber(CityVoxelRuins.splinter), (length - 1, -6, 3, 2, 12, 10), (length, -3, 5, 3, 3, 5), (length, 2, 9, 2, 3, 2))
      s.paint(length + 1, -4, 6, 1, 8, 4, .timber(seam)) } }
  func build() -> Voxels { .sculpt { s in let radius = profile.trunk
    for i in 0..<6 { let a = Double(i) * .pi / 3 + 0.32, reach = Double(radius * 2 + i % 4)
      limb(&s, (0, 0, radius + 4), (Int(cos(a) * reach), Int(sin(a) * reach), 1), radius / 2 + 1) }
    if let habit { limb(&s, (0, 0, 0), (2, -2, habit.top), radius); conifer(&s, habit); return }
    limb(&s, (0, 0, 0), (2, -2, self == .poplar ? 149 : 123), radius)
    crown(&s) } }
  private typealias Point = (x: Int, y: Int, z: Int)
  struct Bark: Sendable { let face, ridge, seam: UInt32
    static let common = Bark(face: 0x79513D, ridge: 0xAB7950, seam: 0x503A39), birch = Bark(face: 0xE5D9BF, ridge: 0xFFF0D2, seam: 0x54484A), cherry = Bark(face: 0x64404A, ridge: 0x935C54, seam: 0x503A39)
    static let dead = Bark(face: 0x504438, ridge: 0x7D6A55, seam: 0x352E2B) }
  private func limb(_ s: inout Voxels, _ p: Point, _ q: Point, _ radius: Int) { Self.limb(&s, p, q, radius, self == .birch ? .birch : self == .cherry ? .cherry : .common, knots: self == .birch) }
  private static func limb(_ s: inout Voxels, _ p: Point, _ q: Point, _ radius: Int, _ bark: Bark, knots: Bool = false) { let dx = q.x - p.x, dy = q.y - p.y, dz = q.z - p.z, lateralSteps = (max(abs(dx), abs(dy)) + 1) / 2
    let steps = max(1, lateralSteps, (abs(dz) + 2) / 3)
    for i in 0...steps { let r = max(1, radius - (radius - 1) * i / steps), x = p.x + dx * i / steps + (r > 2 ? (i / 4) % 2 : 0), y = p.y + dy * i / steps
      let z = p.z + dz * i / steps, cut = r / 3, h = min(8, 3 + r), base = max(0, z - (dz < 0 ? 1 : 0))
      s.cross(x: x, y: y, z: base, span: 2 * r, thickness: 2 * (r - cut), height: h, color: bark.face, material: .wood)
      if r > 2 { s.paint(x - 1, y + r - 1, base, 2, 1, h, .timber(bark.ridge))
        let knot = knots && i % 3 == 0
        s.paint(x + r - 1, y - r / 2, base, 1, knot ? r : 1, knot ? 2 : h, .timber(bark.seam)) } } }
  /// How a conifer grows: where its lowest boughs hang, how far they reach and sag, and one bough in how many has snapped.
  private struct Habit { let whorls, boughs, reach, clear, top: Int, taper, sag: Double, snapped: Int }
  private var habit: Habit? { switch self {
    case .pine: Habit(whorls: 8, boughs: 7, reach: 47, clear: 58, top: 168, taper: 0.86, sag: 0.50, snapped: 11)
    case .spruce: Habit(whorls: 10, boughs: 6, reach: 30, clear: 34, top: 171, taper: 0.80, sag: 0.62, snapped: 17)
    case .veteran: Habit(whorls: 7, boughs: 6, reach: 46, clear: 74, top: 165, taper: 0.62, sag: 0.34, snapped: 5)
    default: nil } }
  // Blue enough that autumn and winter leave them green; see `needle` in Shade.metal.
  private static let needles: [UInt32] = [0x213B40, 0x2B4B4A, 0x376052, 0x47765C, 0x5C8F6B, 0x7FAE84]
  private func conifer(_ s: inout Voxels, _ g: Habit) { let seed = self == .pine ? 1 : self == .spruce ? 2 : 3
    for tier in 0..<g.whorls { let t = Double(tier) / Double(g.whorls - 1), spread = Double(g.reach) * pow(1 - t * 0.93, g.taper), count = max(4, g.boughs - tier / 3)
      let low = g.clear + Int(Double(g.top - 6 - g.clear) * pow(t, 0.94))
      for i in 0..<count { let n = Self.noise(tier, i, seed), a = (Double(i) + Double(n % 9) * 0.05) * 2 * .pi / Double(count) + Double(tier) * 2.4
        let length = spread * (0.74 + 0.26 * Double(n / 9 % 8) / 7), sag = length * g.sag, u = cos(a), v = sin(a)
        func along(_ k: Double) -> Point { (Int(u * length * k), Int(v * length * k), low + Int(sag * (1 - pow(k, 1.5))) + (k > 0.88 ? 2 : 0) + n / 72 % 5) }
        if tier < g.whorls - 2, n / 360 % g.snapped == 0 { limb(&s, (1, -1, along(0).z), along(0.42), 2); continue }
        limb(&s, (1, -1, along(0).z), along(0.8), tier < g.whorls / 2 ? 3 : 2)
        bough(&s, Int(length), (u, v), tone: tier * 2 / g.whorls, seed: n, at: along) } }
    let tip = Self.needles
    s.lay(.leaf(tip[3]), (-3, -5, g.top - 7, 9, 6, 6), (-1, -4, g.top - 1, 5, 4, 5)); s.lay(.leaf(tip[4]), (0, -3, g.top + 4, 3, 3, 6)) }
  /// Needles in overlapping sprays, heaviest past the middle: dark and hanging beneath, light at the outer edge.
  private func bough(_ s: inout Voxels, _ length: Int, _ way: (Double, Double), tone: Int, seed: Int, at along: (Double) -> Point) { let ink = Self.needles, normal = XYZ(Float(way.0), Float(way.1), 1.1)
    for (k, offset) in pitches(length > 18 ? length / 4 : 2, length + 1, 5).enumerated() { let t = Double(offset) / Double(length), n = Self.noise(seed, k, 9), p = along(t)
      let r = max(3, Int((2.5 + 5.5 * sin(.pi * min(1, 0.18 + t * 0.72))) * min(1, 0.45 + Double(length) / 50))), side = k.isMultiple(of: 2) ? 1.0 : -1.0
      let x = p.x - Int(way.1 * side * Double(r) * 0.45), y = p.y + Int(way.0 * side * Double(r) * 0.45), hang = 2 + n % 4, lit = min(5, 2 + tone + (t > 0.55 ? 1 : 0) + (n / 4 % 5 == 0 ? 1 : 0))
      s.box(x - r + 1, y - r + 1, p.z - hang, 2 * r - 2, 2 * r - 2, hang + 2, ink[n / 20 % 2], material: .foliage, ao: 28)
      s.facets((x - r, y - r + n / 40 % 3, p.z + 1, 2 * r, 2 * r - 2, 4, .leaf(ink[lit - 1]), normal), (x - r + 2, y - r + 1, p.z + 4, 2 * r - 3, 2 * r - 3, 3, .leaf(ink[lit]), normal))
      if t > 0.7 { s.box(x + Int(way.0 * 3) - 1, y + Int(way.1 * 3) - 1, p.z + 6, 3, 3, 2, ink[min(5, lit + 1)], material: .foliage, normal: normal) } } }
  static func noise(_ a: Int, _ b: Int, _ c: Int) -> Int { Int(voxelHash(a, b, c) >> 9) }
  private func crown(_ s: inout Voxels) { let (palette, whorls): ([UInt32], [(Int, Int, Int, Int, Int)]) = switch self {
    case .cherry: ([0x79455F, 0xA85E78, 0xCB7888, 0xE5949A, 0xF6B2AD, 0xFFD6BC, 0xFFF0D2], [(7, 88, 35, 21, 21), (4, 113, 21, 24, 20), (1, 131, 0, 26, 20)])
    case .birch: ([0x36574A, 0x476B50, 0x5C8053, 0x749451, 0x8FAB62, 0xA7B96D, 0xC2CC80], [(6, 72, 25, 14, 18), (5, 93, 23, 15, 19), (4, 116, 17, 16, 20), (1, 145, 0, 20, 24)])
    case .poplar: ([0x324D45, 0x426748, 0x537B4C, 0x72944C, 0x8AA451, 0xA3B65B, 0xB9C972], [(5, 62, 10, 9, 22), (5, 84, 11, 10, 23), (4, 107, 10, 10, 25), (3, 129, 7, 10, 27), (1, 150, 0, 11, 32)])
    default: (Self.greens, [(8, 88, 43, 23, 21), (5, 113, 28, 27, 24), (1, 132, 0, 31, 24)]) }
    let crownLift = self == .giant ? giantCrownLift : 0
    for (tier, whorl) in whorls.enumerated() { let (count, base, reach, radius, height) = whorl, z = base + crownLift
      for i in 0..<count { let a = Double(i) * 2 * .pi / Double(count) + Double(tier) * 0.55, x = Int(cos(a) * Double(reach)), y = Int(sin(a) * Double(reach))
        let lift = tier == 0 ? max(0, (x + y) / 3) : 0, center = (x, y, z + lift + (i * 7) % 11 - 4)
        if reach > 0 { let fork = (x / 2, y / 2, z - 23), r = self == .giant ? 7 : self == .oak ? 5 : 3
          limb(&s, (1, -1, z - 41), fork, r)
          limb(&s, fork, center, r - 1) }
        Self.lobe(&s, center, radius, height, palette, tier * 23 + i, blossom: self == .cherry) } } }
  static let greens: [UInt32] = [0x304C45, 0x3C6049, 0x4C714C, 0x5E844C, 0x78974F, 0x93AB58, 0xB6C36D]
  /// A ragged dome of leaves. The same one crowns an oak and leafs a knee-high sapling, there with finer steps and no hidden underside.
  private static func lobe(_ s: inout Voxels, _ center: Point, _ radius: Int, _ height: Int, _ palette: [UInt32], _ seed: Int, blossom: Bool = false) { let small = radius < 9, step = small ? 2 : radius < 18 ? 3 : 4
    for dy in stride(from: -radius, through: radius, by: step) { for dx in stride(from: -radius, through: radius, by: step) {
        let hash = (dx + 67) * 151 + (dy + 71) * 349 + seed * 281, noise = (hash * hash / 73) % 101
        let u = Float(dx) / Float(radius), v = Float(dy) / Float(radius), depth = 1 - u * u - v * v + Float(noise - 50) * (small ? 0.006 : 0.002)
        guard depth > 0 else { continue }
        let t = depth.squareRoot(), h = max(small ? 1 : 2, Int(t * Float(height))), x = center.x + dx - step / 2, y = center.y + dy - step / 2, z = center.z + noise % (small ? 3 : 5) - (small ? 1 : 2)
        let tone = min(5, (small ? 1 : 2) + Int(t * 2.5) + (noise > 65 ? 1 : 0)), normal = XYZ(u, v, t * Float(radius) / Float(height))
        if small { s.box(x, y, z - h / 2, step, step, h + 1, palette[tone], material: .foliage, normal: normal)
          if t < 0.8 && noise % 3 == 0 { s.box(x, y, z - h / 2 - 1, step, step, 1, palette[0], material: .foliage) }
          if noise > 77 { s.box(x, y, z + h - h / 2, 1, step, 1, palette[min(6, tone + 1)], material: .foliage, normal: normal) }
          continue }
        s.box(x, y, z - h, step, step, h, palette[noise % 2], material: .foliage, normal: XYZ(u, v, -0.35), ao: 20)
        s.box(x, y, z, step, step, h, palette[tone], material: .foliage, normal: normal)
        if noise > 77 || (blossom && t > 0.76 && noise > 48) { let tip = blossom ? 6 : min(6, tone + 1)
          s.facets((x - 1, y, z + h - 1, step + 1, 2, 3, .init(palette[tip], .foliage), normal), (x + 1, y - 1, z + h, 2, step + 1, 2, .init(palette[tip], .foliage), normal)) } } } }
  /// A young broadleaf of height `h`: one bent stem, two or three forks, a clump of leaves on each.
  static func sapling(_ s: inout Voxels, x: Int, y: Int, z: Int, size h: Int) { let n = noise(x, y, h), r = max(2, h / 5), lean = n % 3 - 1, thick = max(1, h / 14)
    guard h > 3 else { s.lay(.leaf(greens[3]), (x, y, z, 1, 1, h), (x - 1, y, z + h - 1, 3, 1, 1)); return }
    limb(&s, (x, y, z), (x + lean, y - lean, z + h - r), thick, .common)
    for i in 0..<(h > 14 ? 3 : 2) { let a = Double(n % 7) + Double(i) * 2.3, reach = Double(h) * 0.24, from = z + h * (3 + i) / 9
      let p = (x: x + Int((cos(a) * reach).rounded()), y: y + Int((sin(a) * reach).rounded()), z: from + max(2, h / 6))
      limb(&s, (x, y, from), p, 1, .common); lobe(&s, p, r, r + 1, greens, n % 50 + i) }
    lobe(&s, (x + lean, y - lean, z + h - r), r + 1, r + 1, greens, n % 50 + 7) }
  static let shrubs = 3, shrubHalf = 16
  /// Undergrowth: several stems from one root, leafed at the ends and open in the middle.
  static func shrub(variant: Int) -> Voxels { .sculpt { s in let count = 5 + variant % 2
    for i in 0..<count { let n = noise(i, variant, 11), a = Double(i) * 2 * .pi / Double(count) + Double(n % 10) * 0.07, reach = Double(6 + n / 10 % 5)
      let p = (x: Int(cos(a) * reach), y: Int(sin(a) * reach), z: 5 + n / 50 % 4)
      limb(&s, (0, 0, 0), p, 1, .common); lobe(&s, p, 5 + n / 200 % 3, 5, greens, variant * 9 + i) }
    limb(&s, (0, 0, 0), (1, -1, 9), 1, .common); lobe(&s, (1, -1, 10), 6 - variant % 2, 5, greens, variant * 9 + 8) } }
  /// Blown down with its roots in the air. With `age` it settles, drops its last leaves and greens over.
  static func windthrow(_ s: inout Voxels, x: Int, y: Int, z: Int, age: Int) { let bark = Bark.dead, sapwood = Ink.timber(0xAE8A5D), dry: [UInt32] = [0x414F38, 0x546545, 0x66743F, 0x788753, 0x7C8953, 0x8E9660, 0xA39D66]
    s.place((-5, -7, -2, 6, 14, 8, .stone(0x615644)), (-6, -5, 1, 5, 10, 12, .stone(0x574C3D)), (-4, -4, 9, 4, 8, 4, .stone(0x6B5F4B)), x: x, y: y, z: z)
    for i in 0..<7 { let a = Double(i) * 0.9 - 0.4, reach = Double(9 + noise(i, 3, 17) % 5)
      limb(&s, (x - 3, y, z + 6), (x - 6 - i % 3 * 2, y + Int(cos(a) * reach), max(z, z + 6 + Int(sin(a) * reach))), 2, bark) }
    let rest = max(1, 7 - age * 2), end = (x: x + 44, y: y - 9, z: z + rest)
    limb(&s, (x, y, z + 3), end, 6, bark)
    s.lay(sapwood, (end.x, end.y - 1, end.z, 4, 2, 2), (end.x, end.y + 1, end.z + 1, 2, 1, 2))
    for (i, u) in [13, 20, 27, 34, 40].enumerated() { let n = noise(i, 5, 19), side = i.isMultiple(of: 2) ? 1 : -1, root = (x: x + u, y: y - u / 5, z: z + 4 + rest * u / 44)
      let reach = 7 + n % 6 - age, tip = (x: root.x + 5 + n % 4, y: root.y + side * reach, z: max(z + 1, root.z + (side < 0 ? 9 : 4) - age))
      limb(&s, root, tip, 2, bark); s.paint(tip.x, tip.y, tip.z + 2, 1, 1, 2, sapwood)
      if i > age { lobe(&s, tip, 7 - age, 5, dry, i * 5) } }
    for i in 0..<(age * 3) { let u = 4 + i * 5; s.paint(x + u, y - u / 5 - 3 + i % 3, z + 9 + (rest - 7) * u / 44 - u / 14, 4, 3, 1, .leaf(i % 2 == 0 ? 0x737B4D : 0x657A42)) } }
}
extension CityVoxelProps {
  struct BridgeLayout: Sendable { let halfLength, halfWidth, parapet, foundation, pierCentre, pierHalf, cutwater, relief, band: Int
    var parapetEnd: Int { halfLength - 12 }  // Leave the dry abutment open at both street entries.
    private let columns: [Column]
    private struct Column: Equatable, Sendable { let deck, bottom: Int, wedge: Int? }
    static let current = BridgeLayout()
    private init() { let t = CityScale.density(CityScale.bridgeScale), deck = Bridge.deck, bridge = Bridge.shared
      func localY(_ y: CGFloat) -> Int { Int(((y - deck.midY) * t).rounded()) }
      func localZ(_ z: CGFloat) -> Int { Int(((z - Water.surfaceZ) * t).rounded()) }
      let hl = Int((deck.height * t / 2).rounded()), bedrock = localZ(Bridge.foundationZ), street = localZ(0), north = localY(Bridge.wetSpan.lowerBound), south = localY(Bridge.wetSpan.upperBound)
      func texels(_ x: CGFloat) -> Int { Int((x * t).rounded()) }
      (halfLength, halfWidth, parapet) = (hl, Int((deck.width * t / 2).rounded()), texels(Bridge.parapetDepth))
      (foundation, pierCentre, relief, band) = (bedrock, localY(Bridge.crownY), texels(Bridge.portalRelief), texels(Bridge.portalBand))
      (pierHalf, cutwater) = (texels(Bridge.arches.pier.upperBound - Bridge.crownY), texels(Bridge.cutwaterReach))
      let spandrel = Int((Bridge.spandrelDepth * t).rounded(.up))
      columns = (-hl..<hl).map { y in let worldY = deck.midY + (CGFloat(y) + 0.5) / t, top = localZ(bridge.surfaceZ(alongY: worldY))
        guard let soffit = bridge.soffitZ(alongY: worldY) else { return Column(deck: top, bottom: (north..<south).contains(y) ? bedrock : street, wedge: nil) }
        let arch = worldY < Bridge.crownY ? Bridge.arches.first : Bridge.arches.second, u = 2 * (worldY - arch.lowerBound) / (arch.upperBound - arch.lowerBound) - 1
        return Column(deck: top, bottom: min(top - spandrel, localZ(soffit)), wedge: Int((asin(u) * 21 / .pi).rounded())) } }
    func deck(atColumn y: Int) -> Int { columns[y + halfLength].deck }
    fileprivate func deckRuns(from start: Int, to end: Int, _ body: (Int, Int, Int) -> Void) { equalRuns(in: start..<end, value: deck(atColumn:), emit: body) }
    func vaultRuns(_ body: (Int, Int, Int, Int, Int?) -> Void) { equalRuns(in: -halfLength..<halfLength, value: { columns[$0 + halfLength] }) { y, depth, c in
        body(y, depth, c.deck, c.bottom, c.wedge) } }
    func prow(_ k: Int) -> (half: Int, offset: Int, top: Int) {
      let shoulder = min(deck(atColumn: pierCentre) - 4, Int((Bridge.cutwaterRise * CityScale.density(CityScale.bridgeScale)).rounded()))
      return (max(1, pierHalf * (cutwater - k) / cutwater), k / 4, shoulder - k * (shoulder - 3) / cutwater) } }
  private static let cobbles: [UInt32] = [0x92908A, 0xA19A92, 0x827E7A, 0xA9A095, 0x8C8580], ashlar: [UInt32] = [0xB2A691, 0xA79A86, 0xBDB19C, 0x9E927F]
  private static let wetAshlar: UInt32 = 0x748076, coping: UInt32 = 0xD2C6AF, portal = MasonryGrammar(stone: 0xBDA487, cap: 0xF2DFB9)
  private static func hash(_ a: Int, _ b: Int) -> Int { Int(voxelHash(a, b) >> 7) }
  static func bridgeSpan(aboveWaterOnly: Bool = false) -> Voxels { .sculpt { s in let b = BridgeLayout.current, hl = b.halfLength, hw = b.halfWidth, face = hw + b.parapet
    let t = CityScale.density(CityScale.bridgeScale)
    b.vaultRuns { y, depth, top, bed, wedge in let underside = aboveWaterOnly ? max(0, bed) : bed
      s.paint(-face, y, underside, 2 * face, depth, top - underside, .stone(0x776F63))
      for back in [true, false] { let wall = VoxelSpan(false, 0, back ? 3 - face : face - 3, back: back)
        for course in pitches(b.foundation, top, 3) { let low = max(course, underside), high = min(course + 3, top)
          guard high > low else { continue }
          MasonryGrammar.bond(y, depth, 8, phase: hl + ((course - b.foundation) / 3 & 1) * 4) { at, width, i in
            wall.lay(&s, at, low, width, high - low, 3, .stone(high <= 2 ? wetAshlar : ashlar[hash(course, i) % ashlar.count])) } }
        if let wedge { portal.voussoir(&s, wall, y, underside, depth, min(b.band, top - underside), 3 + b.relief, wedge) }
        wall.lay(&s, y, top - 2, depth, 2, 4, .stone(coping)) } }
    for (row, y) in pitches(-hl, hl, 3).enumerated() { let fade = min(12, y + hl, hl - y)
      b.deckRuns(from: y, to: min(hl, y + 2)) { startY, depth, top in let left = -hw - (row & 1) * 3
        for (stone, x) in pitches(left, hw, 6).enumerated() { let start = max(-hw, x), grain = hash(row, stone)
          if grain % 12 < fade { s.paint(start, startY, top - 1, min(hw, x + 5) - start, depth, 1, .stone(cobbles[grain % cobbles.count])) } } } }
    let walk = Int((Bridge.walkwayWidth * t).rounded())
    for y in pitches(-hl, hl, 8) { b.deckRuns(from: y, to: min(y + 8, hl)) { start, depth, top in let stone: UInt32 = ((y + hl) / 8).isMultiple(of: 2) ? 0xBBAE9D : 0xADA397
        for x in [-hw, hw - walk] { s.paint(x, start, top - 1, walk, depth, 1, .stone(stone)) }
        for x in [-hw + walk, hw - walk - 2] { s.paint(x, start, top - 1, 2, depth, 1, .stone(coping)) } } }
    let footing = aboveWaterOnly ? 0 : b.foundation
    for k in 0..<b.cutwater { let (half, offset, top) = b.prow(k)
      for side in [-1, 1] { let nose = VoxelSpan(false, b.pierCentre - side * offset, side == 1 ? face + k : -face - k - 1)
        for z in pitches(footing, top, 4) { nose.lay(&s, -half, z, 2 * half, min(4, top - z), 1, .stone(z < 3 ? wetAshlar : ashlar[(z / 4) & 3])) }
        nose.lay(&s, -half, top - 2, 2 * half, 2, 1, .stone(coping)) } } } }
  static func bridgeParapet() -> Voxels { .sculpt { s in let b = BridgeLayout.current, hl = b.parapetEnd, p = b.parapet, x = -p / 2, wall = VoxelSpan(false, 0, x)
    b.deckRuns(from: -hl, to: hl) { y, depth, z in for course in 0..<2 { MasonryGrammar.bond(y, depth, 8, phase: hl + course * 4) { at, width, i in
          wall.lay(&s, at, z + course * 2, width, 2, p, .stone(ashlar[hash(course, i) % ashlar.count])) } }
      s.place((x - 1, y, z + 4, p + 2, depth, 1, .stone(coping)), (-1, y, z + 7, 2, depth, 1, oak)) }
    for post in pitches(-hl + 9, hl - 9, 12) where abs(post - b.pierCentre) > 8 { s.paint(-1, post, b.deck(atColumn: post) + 5, 2, 2, 2, grain) }
    let top = parapetTopTexels
    for centre in [-hl + 6, b.pierCentre, hl - 6] { let z = b.deck(atColumn: centre)
      b.deckRuns(from: centre - 5, to: centre + 5) { y, depth, deckZ in s.paint(x - 1, y, deckZ, p + 2, depth, z + top - 1 - deckZ, .stone(0xBDB19C)) }
      s.paint(x - 2, centre - 6, z + top - 1, p + 4, 12, 1, .stone(0xD8CCB5)) } } }
  static func bridgeWaterCaster() -> Voxels { .sculpt(bridgeSpan()) { s in let deck = Bridge.deck, water = Water.surfaceZ, t = Float(CityScale.density(CityScale.bridgeScale)), parapet = bridgeParapet()
    for socket in Bridge.lampSockets { s.add(parapet, at: SIMD3((socket.x - Float(deck.midX)) * t, 0, 0), reversed: false) }
    s.magnify(by: Float(Bridge.modelScale))
    let lantern = lantern(emission: 0), density = Float(Scale.groundTexelsPerWorldUnit)
    for socket in Bridge.lampSockets { s.add(lantern, at: SIMD3(socket.x - Float(deck.midX), socket.y - Float(deck.midY), Float(Bridge.lampBaseZ - water)) * density, reversed: false) } } }
  static let parapetTopTexels = 10 }
/// Both ways over the channel, one bay at a time, so a bay can be bitten into, sink or fall without its neighbours.
/// Local origin: the bay's west end, middle of the deck, deck height. `drop` is how far below it the water stands, in texels.
enum CityCrossingArt {
  static let scale = CityScale.bridgeScale
  private static let ashlar: [UInt32] = [0xA39A8A, 0x978E80, 0xB0A794, 0x8D8679, 0xA79C88], cobbles: [UInt32] = [0x92908A, 0xA19A92, 0x827E7A, 0xA9A095, 0x8C8580]
  private static let planks: [UInt32] = [0x9A6B43, 0xA97950, 0x8A5E3B, 0xB4855A, 0x7F5838], moss: UInt32 = 0x6F8A4C, wet: UInt32 = 0x5F6B66, coping: UInt32 = 0xC9BEA8
  private static func hash(_ a: Int, _ b: Int) -> Int { Int(voxelHash(a, b, 41) >> 9) }
  private static func texels(_ v: CGFloat) -> Int { Int((v * CityScale.density(scale)).rounded()) }
  struct Bay: Hashable, Sendable { let stone: Bool, index, count, length, half, rail, drop: Int
    init(_ c: CityCrossing, _ i: Int) { (stone, index, count) = (c.kind == .stone, i, c.count)
      (length, half, rail, drop) = (texels(c.pitch * CGFloat(i + 1)) - texels(c.pitch * CGFloat(i)), texels(c.deck.height / 2), texels(c.kind.rail), max(8, texels(-c.water))) }
    var key: String { "crossing.\(stone ? "stone" : "timber").\(index).\(count).\(length).\(half).\(drop)" }
    /// Piers stand under every third joint; the arches spring between them.
    fileprivate var arches: Int { max(2, count / 3) }
    fileprivate func soffit(_ x: Int) -> Int? { let span = Double(length * count) / Double(arches), u = 2 * (Double(index * length + x) + 0.5).truncatingRemainder(dividingBy: span) / span - 1, open = 0.80
      guard abs(u) < open else { return nil }
      return -5 - Int((Double(drop - 5) * (1 - (1 - u * u / (open * open)).squareRoot())).rounded()) } }
  static let bed = 27
  static func deck(_ b: Bay) -> Voxels { .sculpt { s in b.stone ? stoneDeck(&s, b) : timberDeck(&s, b) } }
  static func rail(_ b: Bay) -> Voxels { .sculpt { s in b.stone ? parapet(&s, b) : ropes(&s, b) } }
  /// What is left when a bay has gone: the pier or the posts, and what fell.
  static func stub(_ b: Bay) -> Voxels { .sculpt { s in
    if b.stone { for x in pitches(0, b.length, 3) where b.soffit(x + 1) == nil { let top = -4 - hash(x, b.index) % 7
        for y in pitches(-b.half, b.half, 6) { s.paint(x, y, -b.drop - bed, 3, 6, b.drop + bed + top - hash(x, y) % 5, .stone(ashlar[hash(x, y) % 5])) } }
      for n in 0..<9 { let w = 5 + hash(n, 3) % 7; s.paint(hash(n, 5) % max(1, b.length - w), hash(n, 7) % (2 * b.half - w) - b.half, -b.drop - 4, w, w - 1, 5 + hash(n, 9) % 5, .stone(n % 3 == 0 ? wet : ashlar[n % 5])) }
    } else { posts(&s, b, top: -3); for n in 0..<3 { s.paint(hash(n, 2) % 20, n * 8 - 14, -b.drop - 1, 24, 3, 2, .timber(planks[n])) } } } }
  private static func stoneDeck(_ s: inout Voxels, _ b: Bay) { let h = b.half, floor = -b.drop - bed
    for x in pitches(0, b.length, 2) { let w = min(2, b.length - x), under = b.soffit(x) ?? floor
      s.paint(x, -h, under, w, 2 * h, -1 - under, .stone(0x7B746A)) }
    // Dressed faces in uneven courses, dark and mossy where the water reaches them.
    for side in [-h, h - 1] { for (row, z) in pitches(floor, -1, 4).enumerated() { for x in pitches(-(row & 1) * 4, b.length, 8) { let a = max(0, x), e = min(b.length, x + 7), n = hash(x + b.index * 97, row)
      guard e > a else { continue }
      for at in pitches(a, e, 2) { let low = max(z, b.soffit(at) ?? floor), high = min(z + 4, -1); if high > low { s.paint(at, side, low, min(2, e - at), 1, high - low, .stone(low < 2 - b.drop ? wet : n % 11 == 0 ? moss : ashlar[n % 5])) } } } } }
    // Voussoirs stand proud of the face and follow the arch.
    for x in pitches(0, b.length, 3) { if let z = b.soffit(x + 1) { for side in [-h - 1, h] { s.paint(x, side, z, 3, 1, 4, .stone(((x + b.index * b.length) / 3) & 1 == 0 ? 0xC8BB9F : 0xA99B82)) } } }
    // Cutwaters part the current upstream and down.
    for x in 0..<b.length where b.soffit(x) == nil { for k in 0..<7 { let inside = b.soffit(x - k / 2) == nil && b.soffit(x + k / 2) == nil && x - k / 2 >= 0 && x + k / 2 < b.length
      if inside { for y in [-h - 2 - k, h + 1 + k] { s.paint(x, y, floor, 1, 1, bed + b.drop - 6 - k * 2, .stone(k > 4 ? coping : wet)) } } } }
    s.paint(0, -h, -1, b.length, 2 * h, 1, .stone(0x6E685F))
    for (row, y) in pitches(-h + b.rail, h - b.rail, 5).enumerated() { for x in pitches(-(row & 1) * 3, b.length, 7) { let n = hash(x + b.index * 31, row + 60), a = max(0, x), e = min(b.length, x + 6)
      if e > a { s.paint(a, y, -1, e - a, 4, 1, n % 13 == 0 ? .leaf(moss) : .stone(cobbles[n % 5])) } } } }
  private static func parapet(_ s: inout Voxels, _ b: Bay) { let r = b.rail / 2, end = b.index == 0 || b.index == b.count - 1
    for course in 0..<3 { for x in pitches(-(course & 1) * 5, b.length, 10) { let a = max(0, x), e = min(b.length, x + 9), n = hash(x + b.index * 53, course + 9)
      if e > a { s.paint(a, -r, course * 4, e - a, 2 * r, 4, .stone(n % 9 == 0 ? moss : ashlar[n % 5])) } } }
    s.paint(0, -r - 1, 12, b.length, 2 * r + 2, 2, .stone(coping))
    // A pier post at every other bay, and a taller pair with ball caps where the bridge meets the meadow.
    if end || b.index % 2 == 1 { let x = b.index == 0 ? 1 : b.index == b.count - 1 ? b.length - 13 : b.length / 2 - 6, top = end ? 26 : 17
      s.paint(x, -r - 2, 0, 12, 2 * r + 4, top, .stone(0xAFA48F)); s.paint(x - 1, -r - 3, top, 14, 2 * r + 6, 3, .stone(coping))
      if end { s.paint(x + 3, -3, top + 3, 6, 6, 6, .stone(0xB9AE98)); s.paint(x + 2, -4, top + 4, 8, 8, 4, .stone(0xB9AE98)) } } }
  private static func posts(_ s: inout Voxels, _ b: Bay, top: Int) { for y in [-b.half - 1, b.half - 2] { s.paint(b.length / 2 - 2, y, -b.drop - bed, 4, 3, b.drop + bed + top, .timber(0x5F4630)) } }
  private static func timberDeck(_ s: inout Voxels, _ b: Bay) { let h = b.half
    posts(&s, b, top: 0)
    for y in [-h + 2, h - 5] { s.paint(0, y, -5, b.length, 3, 3, .timber(0x6B4C33)) }
    s.paint(b.length / 2 - 1, -h - 1, -9, 2, 2 * h + 2, 3, .timber(0x5F4630))
    for x in pitches(0, b.length, 4) { let n = hash(x + b.index * 67, 5), out = n % 3
      s.paint(x, -h - out, -2, min(n % 7 == 0 ? 2 : 3, b.length - x), 2 * h + out + n / 3 % 3, 2, .timber(planks[n % 5])) } }
  private static func ropes(_ s: inout Voxels, _ b: Bay) { let mid = b.length / 2
    s.paint(mid - 2, -1, 0, 4, 3, 19, .timber(0x6B4C33)); s.paint(mid - 2, -1, 19, 4, 3, 1, .timber(0xC6945D))
    for x in pitches(0, b.length, 2) { let u = Double((x + mid) % b.length) / Double(b.length) * 2 - 1, sag = Int((3 * (1 - u * u)).rounded())
      s.paint(x, 0, 16 - sag, 2, 1, 1, .timber(0xC9B58A)); s.paint(x, 0, 9 - sag, 2, 1, 1, .timber(0xB6A077)) } } }
extension CityRenderer {
  /// Bays and rails sort one by one against whoever is on them.
  func enqueueCrossings(queue: inout CityLiveQueue, visibleRect: CGRect, put: (inout CityLiveQueue, CitySceneEntity, CityRenderer.Model, CGPoint, CGFloat, CGFloat) -> Void) {
    guard let field = voxelFrame?.directives.world.field else { return }
    typealias Art = CityCrossingArt
    var first = 0
    for (n, c) in (staticPaths.canyon?.bay.crossings ?? []).enumerated() { defer { first += c.count }
      for i in 0..<c.count { let r = c.slice(i), bay = Art.Bay(c, i), gone = field.closedSpans.contains(WorldField.crossingSource + first + i), sink = -CGFloat(field.crossingSag[first + i])
        guard visibleRect.intersects(r.cityInset(-1).cityBox(c.water - 1.5, 2).projectedBounds) else { continue }
        func part(_ name: String, _ y: CGFloat, _ foot: CGRect, _ low: CGFloat, _ high: CGFloat, _ key: String, _ build: @escaping () -> Voxels) { let box = foot.cityBox(low, high)
          put(&queue, CitySceneEntity(id: "crossing-\(n)-\(i)-\(name)", anchor: .init(x: foot.midX, y: foot.midY, z: high), box: box, screenBounds: box.projectedBounds.cityInset(-6)), .init(key, build), Iso.project(r.minX, y, sink), sink, Art.scale) }
        if gone { part("stub", r.midY, r, c.water - 1.5, c.water + 1, bay.key + ".stub") { Art.stub(bay) }; continue }
        part("deck", r.midY, r, c.water - 1.5, sink, bay.key) { Art.deck(bay) }
        for (side, y) in [r.minY + c.kind.rail / 2, r.maxY - c.kind.rail / 2].enumerated() { part("rail-\(side)", y, CGRect(x: r.minX, y: y - c.kind.rail / 2, width: r.width, height: c.kind.rail), sink, sink + 1.2, bay.key + ".rail") { Art.rail(bay) } } } } } }
enum CityShoreline {
  static let reedHeight: CGFloat = 0.95
  struct Feature: Sendable, Equatable { enum Kind: Sendable, Equatable { case boulder, reeds, lantern }
    let kind: Kind, x, y, z: CGFloat, variant: Int
    var radius: CGFloat { kind == .boulder ? 0.38 : kind == .reeds ? 0.3 : 0.5 }
    var height: CGFloat { kind == .boulder ? 0.5 : kind == .reeds ? CityShoreline.reedHeight : 0.9 }
    var box: CityWorldBox { .around(x: x, y: y, radius: radius, z0: z, z1: z + height) } }
  static let bevelRun: CGFloat = 2, ferryDockClearance: CGFloat = 6, ferryApproach: ClosedRange<CGFloat> = 0.15...0.41
  /// Where the channel leaves the lagoon the bank is open water.
  static let outlet = CGRect(x: CityChannel.source.x - 13, y: CityChannel.source.y - 6, width: 26, height: 20)
  static func isClear(x: CGFloat, y: CGFloat, radius r: CGFloat) -> Bool { if outlet.cityInset(-r).contains(CGPoint(x: x, y: y)) { return false }
    let dock = CityVehicleSystem.ferryDock, p = CGPoint(x: x, y: y)
    return !Bridge.natureClearance.cityInset(-r - 0.6).contains(p) && p.cityDistance(dock.anchor) >= ferryDockClearance + r && p.cityDistance(dock.mooring) >= ferryDockClearance + r }
  private static func feature(_ kind: Feature.Kind, _ s: CGFloat, _ lateral: CGFloat, _ z: CGFloat, _ variant: Int) -> Feature { let p = River.riverPoint(s, lateral: lateral)
    return .init(kind: kind, x: p.x, y: p.y, z: z, variant: variant) }
  static let islandMid = (River.riverIslandRange.lowerBound + River.riverIslandRange.upperBound) / 2, islandLantern = feature(.lantern, islandMid + 0.004, River.riverIslandLateral + 0.5, 0, 0)
  static let features: [Feature] = { var result = [Feature]()
    for station in CityRiverLife.stations where station.s > 0.03 && station.s < 0.97 { let s = station.s, hash = station.hash >> 20, slot = hash % 7, i = Int((hash >> 4) % 3)
      guard slot < 4, slot < 2 || !ferryApproach.contains(s) else { continue }
      let half = River.riverHalfWidth(s), east = half + River.riverLagoonBulge(s), water = Water.surfaceZ
      let item: Feature = switch slot {
      case 0: feature(.boulder, s, 0.45 - half, water, i)
      case 1: feature(.reeds, s, 0.55 - half, water, i)
      case 2: feature(.reeds, s, east - bevelRun - 0.3, water, i)
      default: feature(.boulder, s, east - bevelRun / 2, water / 2, i) }
      if isClear(x: item.x, y: item.y, radius: item.radius) { result.append(item) } }
    let range = River.riverIslandRange, u = River.riverIslandLateral, tip = (islandSandStep + 0.5) / riverYPerS, s = islandMid - 0.02
    result += [feature(.reeds, range.lowerBound - tip, u, Water.surfaceZ, 0), feature(.reeds, range.upperBound + tip, u, Water.surfaceZ, 1),
           feature(.boulder, s, u + River.riverIslandHalfLens(s) + 0.35, islandSandTopZ, 2), islandLantern]
    return result }()
  static let islandSandStep: CGFloat = 0.9
  private static let riverYPerS: CGFloat = 112
  static let islandSoilStep: CGFloat = 0.45, islandSandTopZ: CGFloat = -0.40, islandSoilTopZ: CGFloat = -0.14
  // Deliberately irregular stones and steps over the smooth navigable channel.
  private static let rockStations: [River.RiverStation] = River.riverStations.enumerated().flatMap { index, a in
    guard index + 1 < River.riverStations.count else { return [a] }
    let b = River.riverStations[index + 1], y = (a.y + b.y) / 2, s = (a.s + b.s) / 2, x = (a.x + b.x) / 2
    func shift(_ side: Int) -> CGFloat { CGFloat(hash(index, side, 17) % 9 - 4) * 0.16 }
    let west = (a.west + b.west) / 2, east = (a.east + b.east) / 2
    let clear = isClear(x: x + east, y: y, radius: 0.7)
    return [a, .init(s: s, x: x, y: y - 0.21, west: west + shift(0), east: east + (clear ? shift(1) : 0)),
               .init(s: s, x: x, y: y + 0.21, west: west + shift(2), east: east + (clear ? shift(3) : 0))] }
  private static func snappedProjection(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGPoint { let grid = CityPixelGrid.detail, p = Iso.project(x, y, z)
    return CGPoint(x: grid.snap(p.x), y: grid.snap(p.y)) }
  static func bank(_ z: CGFloat, to end: CGFloat? = nil, _ low: (CityScape.RiverStation) -> CGFloat, _ high: (CityScape.RiverStation) -> CGFloat) -> Path {
    cityClosedPath(rockStations.cityRibbon({ snappedProjection($0.x + low($0), $0.y, z) },
                                          { snappedProjection($0.x + high($0), $0.y, end ?? z) })) }
  static let rockyOpening = bank(0, \.west, \.east)
  static let wetSurface: Path = { var water = bank(Water.surfaceZ, \.west, { $0.east - bevelRun })
    water.addPath(islandLens(expand: islandSandStep, z: islandSandTopZ))
    return water }()
  static func islandLens(expand: CGFloat, z: CGFloat) -> Path { let range = River.riverIslandRange, span = (range.upperBound - range.lowerBound) / 2 + expand / riverYPerS
    return cityClosedPath((0...49).map { i in let left = i < 25, j = left ? i : 49 - i, t = CGFloat(j) / 24
      let s = islandMid - span + 2 * span * t, roughness = CGFloat(hash(j, left ? 0 : 1, 23) % 7 - 3) * 0.11
      let w = (2.5 + expand + roughness) * sin(.pi * t), p = River.riverPoint(s, lateral: River.riverIslandLateral + (left ? -w : w))
      return snappedProjection(p.x, p.y, z) }) }
  fileprivate static func clipChannel(_ context: inout CityInk) {
    // Bank vertices sit on the detail lattice; hard clip edges keep wakes and hull shadows texel-crisp at the shore.
    context.clip(to: rockyOpening, style: FillStyle(antialiased: false))
    context.clip(to: wetSurface, style: FillStyle(eoFill: true, antialiased: false)) }
  private static func hash(_ a: Int, _ b: Int, _ c: Int) -> Int { Int(voxelHash(a, b, c) >> 9) }
  private static let granite: [UInt32] = [0x7D8088, 0x8A8C92, 0x6F727B, 0x959690], moss: [UInt32] = [0x6E8A4E, 0x7E9A57, 0x5F7B47]
  static func boulder(variant: Int) -> Voxels { .sculpt { s in let radii = [(11, 9, 16), (9, 8, 13), (12, 8, 12)][variant % 3], rx = radii.0, ry = radii.1, height = radii.2, layers = 6
    for layer in 0..<layers { let t = (CGFloat(layer) + 0.5) / CGFloat(layers), taper = (1 - t * t).squareRoot() * 0.9 + 0.1
      let hx = max(2, Int((CGFloat(rx) * taper).rounded())), hy = max(2, Int((CGFloat(ry) * taper).rounded())), z0 = height * layer / layers, z1 = height * (layer + 1) / layers, lean = layer / 3 - 1
      for column in -hx..<hx { let u = (CGFloat(column) + 0.5) / CGFloat(hx), reach = Int((CGFloat(hy) * (1 - u * u * 0.55)).rounded())
        guard reach > 0 else { continue }
        let n = hash(column, layer, variant)
        let mossy = layer == layers - 1 || (layer == layers - 2 && n % 3 == 0)
        let ink = mossy ? Ink.leaf(moss[n % moss.count]) : .stone(layer == 0 ? 0x5A5E68 : granite[n % granite.count])
        s.paint(column + lean, -reach, z0, 1, 2 * reach, z1 - z0, ink) } } } }
  private static let reedGreens: [[UInt32]] = [[0x4C6B38, 0x6F8F45, 0x98A85A], [0x55753C, 0x86A052, 0xB0B86A], [0x3F5C33, 0x5D7A3D, 0x86A052], [0x66793F, 0x98A85A, 0xC2C07C]]
  static func reeds(variant: Int) -> Voxels { .sculpt { s in s.lay(.leaf(0x3E5233), (-5, -3, 0, 9, 6, 2), (-3, -5, 0, 6, 9, 2)); s.lay(.leaf(0x4F6236), (-4, 0, 1, 5, 4, 2), (0, -4, 1, 5, 4, 2))
    let count = 12 + variant * 2
    for index in 0..<count { let n = hash(index, variant, 7), x = n % 13 - 6, y = (n >> 4) % 11 - 5
      let height = 18 + (n >> 8) % 16, green = reedGreens[(n >> 12) % reedGreens.count], bend = (n >> 14) % 3 - 1, foot = height / 3, knee = height * 3 / 4
      s.paint(x, y, 1, 1, 1, foot, .leaf(green[0])); s.paint(x, y, 1 + foot, 1, 1, knee - foot, .leaf(green[1])); s.paint(x + bend, y, 1 + knee, 1, 1, height - knee, .leaf(green[2]))
      if (n >> 16) % 3 == 0 { s.paint(x + bend, y, height, 1, 1, 4, .leaf(0x7A4E2C)); s.paint(x + bend, y, height - 2, 2, 1, 4, .leaf(0x8F6238)) }
      else if index % 3 == 0 { let way = x > 0 ? 1 : -1 // a blade that folds over
        s.lay(.leaf(green[1]), (x + way, y, foot, 1, 1, height / 3), (x + 2 * way, y, foot + height / 3 - 1, 1, 1, 3)); s.paint(x + 3 * way, y, foot + height / 3 - 1, 1, 1, 2, .leaf(green[2])) } } } }
  static let lanternGlassZ = 22, lanternLightColor = Props.lanternLightColor
  fileprivate static let lanternSocket = XYZ(5.5, -4.5, Float(lanternGlassZ) + 2.5)
  private static let picnicKit: [Voxels.Block] = [.init(-10, 1, 1, 6, 4, 4, 0xA77B46, .wood), .init(-10, 1, 5, 6, 4, 1, 0x8C6236, .wood),
    .init(-8, 2, 6, 2, 2, 2, 0x8C6236, .wood), .init(8, -6, 0, 3, 3, 1, 0x4A4650, .metal),
    .init(9, -5, 1, 1, 1, 31, 0x2F2C35, .metal), .init(5, -5, 31, 5, 1, 1, 0x2F2C35, .metal), .init(5, -5, 28, 1, 1, 3, 0x2F2C35, .metal)]
  static func picnicLantern(emission: UInt8) -> Voxels { .sculpt { s in for cx in 0..<4 { for cy in 0..<3 { let color: UInt32 = (cx + cy) % 2 == 0 ? 0xC4564A : 0xF1E6D2
        s.paint(-14 + cx * 5, -2 + cy * 5, 0, 5, 5, 1, Ink(color)) } }
    s.stamp(picnicKit)
    let glass = lanternGlassZ
    s.place((3, -7, glass - 1, 5, 5, 1, .metal(0xB98A3E)), (3, -7, glass, 5, 5, 5, .glass(0xD28E50, emission / 2)), (4, -3, glass + 1, 3, 1, 3, .glass(lanternLightColor, emission)),
          (7, -6, glass + 1, 1, 3, 3, .glass(lanternLightColor, emission)), (3, -7, glass + 5, 5, 5, 1, .metal(0xB98A3E)), (4, -6, glass + 6, 3, 3, 1, .metal(0x8C6A30))) } }
  static var islandLanternLight: XYZ { let lantern = islandLantern
    return SIMD3(Float(lantern.x), Float(lantern.y), Float(lantern.z))
      + lanternSocket / Float(Scale.groundTexelsPerWorldUnit) } }
extension CityRenderer { private func lampStep(_ field: CityVoxelFrame) -> Int { min(8, Int((field.localIntensity * 8).rounded())) }
  func gatherShoreLights(into field: CityVoxelFrame, visible: CGRect) { let lantern = CityShoreline.islandLantern
    guard field.sample.night > 0.2, visible.contains(Iso.project(lantern.x, lantern.y)) else { return }
    field.add(.world(CityShoreline.islandLanternLight, CityShoreline.lanternLightColor, 4.2, 1.35)) }
  func enqueueShoreline(queue: inout CityLiveQueue, visibleRect: CGRect, lighting: CityLighting.Sample) { guard let voxelFrame else { return }
    let caster = shadowPainter(lighting), step = lampStep(voxelFrame), radius = 2.4 * Float(Scale.groundTexelsPerWorldUnit)
    for (index, f) in CityShoreline.features.enumerated() { let box = f.box, bounds = box.projectedBounds.cityInset(-2), i = f.variant
      guard visibleRect.intersects(bounds) else { continue }
      let anchor = CityWorldAnchor(x: f.x, y: f.y, z: f.z), item = CitySceneEntity(id: "shore-\(index)", anchor: anchor, box: box, screenBounds: bounds)
      switch f.kind {
      case .boulder: place(&queue, item, "shore.boulder.\(i)", caster: caster) { CityShoreline.boulder(variant: i) }
      case .reeds: place(&queue, item, "shore.reeds.\(i)") { CityShoreline.reeds(variant: i) }
      case .lantern: let lights = step > 0 ? [CityPixelLight(position: CityShoreline.lanternSocket, color: CityShoreline.lanternLightColor, radius: radius, intensity: Float(step) / 8)] : []
        place(&queue, item, "shore.picnic.\(step)", lights: lights, caster: caster) { CityShoreline.picnicLantern(emission: UInt8(step * 30)) } } } } }
extension CityFantasyFrame.Cthulhu { var energizedRim: CGPoint? { stage == .risen ? edge : nil }
}
enum CityVoxelWatercraft {
  static let scale = CityScale.watercraftScale
  static let ferryLanternSocket = XYZ(25.5, 0.5, 11.5), ferryLanternColor: UInt32 = 0xFFC171, ferryDeckTexels = 6, rowerFrameCount = 8
  private static let rowerSeatTexels = 4
  static let rowerFloorTexels = 2
  static var rowerSeatHeightTexels: Int { Int(scale) * (rowerSeatTexels - rowerFloorTexels) }
  private static let rowingHalfSpanTexels = 18, ink: UInt32 = 0x26262B, iron: UInt32 = 0x3A3A40, brass: UInt32 = 0xCBB477
  private static let hemp: UInt32 = 0xC9B48A, glass: UInt32 = 0x3E5F6E, litGlass: UInt32 = 0xFFC66E
  static func ferryHeading(_ ferry: CityVehicle) -> CGFloat { guard case let .ferry(ahead, behind, station) = ferry.kind else { return 0 }
    let downstream = ahead.y > behind.y, yaw = atan2(ahead.y - ferry.y, ahead.x - ferry.x)
    let upper = station > 0.5, end: CGFloat = upper ? 0.94 : 0.06
    // Both legs meet broadside at the turnaround; use the same chord on either side of the seam.
    let turn = 1 - Curve.ease(abs(station - end) / 0.04)
    if turn > 0 { let tangent = atan2(ahead.y - behind.y, ahead.x - behind.x)
      let sweep: CGFloat = (downstream == upper ? 1 : -1) * .pi / 2
      return yaw + (atan2(sin(tangent - yaw), cos(tangent - yaw)) + sweep) * turn }
    let dock = CityVehicleSystem.ferryDock.station, align = 1 - Curve.ease(abs(station - dock) / 0.025)
    guard align > 0 else { return yaw }
    let berth = Voxels.heading(angleStep: Port.angle + (downstream ? 0 : 8))
    return yaw + atan2(sin(berth - yaw), cos(berth - yaw)) * align }
  static func ferryAngle(_ ferry: CityVehicle) -> Int { Voxels.angleStep(heading: ferryHeading(ferry)) }
  fileprivate static let stampAxes = (0..<16).map { angle in
    let heading = Voxels.heading(angleStep: angle)
    return CGVector(dx: cos(heading), dy: sin(heading)) }
  static func worldOffset(_ x: CGFloat, _ y: CGFloat, angle: Int) -> CGVector { worldOffset(x, y, axis: stampAxes[angle & 15]) }
  static func worldOffset(_ x: CGFloat, _ y: CGFloat, heading: CGFloat) -> CGVector { worldOffset(x, y, axis: .init(dx: cos(heading), dy: sin(heading))) }
  fileprivate static func worldOffset(_ x: CGFloat, _ y: CGFloat, axis: CGVector, density: CGFloat = CityScale.density(CityScale.watercraftScale)) -> CGVector {
    .init(dx: (x * axis.dx - y * axis.dy) / density, dy: (x * axis.dy + y * axis.dx) / density) }
  static func ferryLanternPoint(_ ferry: CityVehicle) -> (x: CGFloat, y: CGFloat, z: CGFloat) { let socket = ferryLanternSocket, offset = worldOffset(CGFloat(socket.x), CGFloat(socket.y), angle: ferryAngle(ferry))
    return (ferry.x + offset.dx, ferry.y + offset.dy, Water.surfaceZ + CGFloat(socket.z) / CityScale.density(CityScale.watercraftScale)) }
  static let poses = CityVoxelActorModel.Library(capacity: 96)
  static func ferryBox(center: CGPoint, angle: Int) -> CityWorldBox { poses.posed("ferry", angle: angle, scale: scale) { ferry(lit: false) }.worldBox(at: center, z: Water.surfaceZ) }
  private static func ferryBeam(_ x: Int) -> Int { x < -28 ? x + 38 : max(2, 10 - max(0, x - 17) * max(0, x - 17) / 16) }
  static func ferry(lit: Bool) -> Voxels { .sculpt { s in let half = Scale.Watercraft.ferry.lengthTexels / 4, deckZ = ferryDeckTexels, cabinRoof = deckZ + Scale.humanHeightTexels / 2 + 1
    let roof = Scale.Watercraft.ferry.heightTexels / 2 - 1, cabinHeight = cabinRoof - deckZ, rail = Ink.timber(0xF3EBD8), strake = Ink.timber(0x8A5A36), planks = Ink.timber(0xC99A63), sideGate = -5..<6
    equalRuns(in: -half..<half, maximum: 3, value: { ferryBeam($0) * 2 + (sideGate.contains($0) ? 1 : 0) }) { x, run, profile in let beam = profile / 2, gate = profile & 1 == 1
      s.layers(x, -beam, run, 2 * beam, (0, 1, .metal(0x7E3426)), (1, 3, .timber(0xE6D8BA)), (4, 1, .timber(0x3B7C83)))
      for side in [-beam, beam - 1] { s.paint(x, side, 5, run, 1, 1, gate ? planks : strake)
        if gate { continue }
        if (x + half).isMultiple(of: 2) { s.paint(x, side, deckZ, 1, 1, 5, strake) }
        s.paint(x, side, deckZ + 4, run, 1, 1, rail) }
      s.paint(x, 1 - beam, deckZ - 1, run, 2 * beam - 2, 1, ((x + half) / 3).isMultiple(of: 2) ? planks : .timber(0xBA8A56)) }
    s.paint(-half, -7, deckZ + 4, 1, 14, 1, rail)
    for y in [-7, 6] { s.paint(-half, y, deckZ, 1, 1, 4, strake) }
    for y in [-9, 7] { s.paint(-26, y, deckZ, 6, 2, 3, .timber(0x8A5C3B)) }
    let cream: Ink = 0xEFE3C8, pane = lit ? litGlass : glass, paneGlow: UInt8 = lit ? 220 : 0
    func cabinBay(_ x: Int, _ y: Int, _ width: Int, _ depth: Int) { s.layers(x, y, width, depth, (deckZ, 5, cream), (deckZ + 5, 5, .glass(pane, paneGlow)), (deckZ + 10, cabinHeight - 10, cream)) }
    s.paint(-15, -6, deckZ, 24, 12, cabinHeight, cream)
    for wall in [-7, 6] { for bay in pitches(-16, 8, 4) { s.paint(bay, wall, deckZ, 1, 1, cabinHeight, cream)
        cabinBay(bay + 1, wall, 3, 1) }
      s.paint(8, wall, deckZ, 2, 1, cabinHeight, cream) }
    s.place((-16, -6, deckZ, 1, 4, cabinHeight, cream), (-16, -2, deckZ, 1, 4, cabinHeight - 1, .timber(0x6B4A33)), (-16, -2, cabinRoof - 1, 1, 4, 1, cream), (-16, 2, deckZ, 1, 4, cabinHeight, cream))
    cabinBay(9, -6, 1, 12)
    for y in [-8, 7] { s.paint(-13, y, deckZ + 5, 2, 1, 2, 0xE8743B) }
    s.paint(-17, -8, cabinRoof, 28, 16, 1, Ink(0xB04A3A, .slate))
    let bridge = cabinRoof + 1, teal = Ink.timber(0x2F6B70), window = Ink.glass(pane, paneGlow / 2)
    s.paint(-2, -4, bridge, 11, 8, 4, teal)
    for y in [-4, 3] { s.paint(-1, y, bridge + 4, 9, 1, 4, window)
      for x in [-2, 8] { s.paint(x, y, bridge + 4, 1, 1, roof - bridge - 4, .metal(brass)) } }
    for x in [-2, 8] { s.paint(x, -3, bridge + 4, 1, 6, 4, window) }
    s.place((-3, -5, roof - 1, 13, 10, 1, teal), (-3, -5, roof, 13, 10, 1, Ink(0x2E5B54, .slate)), (-11, -2, bridge, 4, 4, roof - bridge, .metal(0xC0503C)), (-11, -2, roof, 4, 4, 1, .metal(ink)),
          (14, -1, deckZ, 2, 2, 2, .metal(iron)), (25, 0, deckZ, 1, 1, 4, .metal(brass)), (24, -1, 10, 3, 3, 3, .glass(lit ? 0xFFC779 : 0xD8A35A, lit ? 255 : 0)), (24, -1, 13, 3, 3, 1, .metal(brass)),
          (-29, 0, deckZ, 1, 1, 14, .metal(iron)), (-29, 1, deckZ + 11, 1, 4, 3, 0x2F6FA0)) } }
  static func boardedFerry(lit: Bool, port: CityVoxelActors?, starboard: CityVoxelActors?, trim: CGFloat) -> Voxels { .sculpt(ferry(lit: lit)) { hull in hull.magnify(by: Float(scale))
    port?.addAboard(CityPathGraph.Watercraft.port, to: &hull, trim: trim)
    starboard?.addAboard(CityPathGraph.Watercraft.starboard, to: &hull, trim: trim) } }
  static func duck(drake: Bool) -> Voxels { .sculpt { s in let brown: UInt32 = drake ? 0x736F67 : 0x8B694C, wing: UInt32 = drake ? 0xA6A299 : 0xBF9868, head: UInt32 = drake ? 0x286857 : 0xA78159
    s.place((-4, -2, 0, 7, 4, 2, Ink(brown)), (-5, -1, 1, 2, 2, 1, Ink(wing)), (-3, -2, 2, 4, 4, 1, Ink(wing)))
    for y in [-2, 1] { s.paint(-3, y, 1, 2, 1, 1, Ink(drake ? 0x516B95 : 0x765238)) }
    s.place((1, -1, 2, 2, 2, 1, Ink(drake ? 0xE9DDC4 : brown)), (2, -1, 3, 2, 2, 2, Ink(head)), (3, -1, 4, 1, 1, 1, Ink(ink)), (4, -1, 3, 1, 2, 1, 0xE0AB53)) } }
  private static func rowboatBeam(_ x: Int) -> Int { x >= 6 ? max(1, 7 - (x - 5) * (x - 5) * 6 / 81) : 7 - max(0, -7 - x) / 3 }
  static func rowboatHull() -> Voxels { .sculpt { s in let half = Scale.Watercraft.rowboat.lengthTexels / 4, paint = Ink.timber(0xE9E1CC), gunwale = Ink.timber(0x9C6A40)
    equalRuns(in: -half..<half, value: rowboatBeam) { x, run, beam in s.paint(x, -beam, 0, run, 2 * beam, 1, .timber(0x4A3E36))
      for side in [-beam, beam - 1] { s.layers(x, side, run, 1, (1, 2, paint), (3, 1, .timber(0xC75B45)), (4, 1, gunwale)) }
      s.paint(x, 1 - beam, 1, run, 2 * beam - 2, rowerFloorTexels - 1, .timber(0x7D5235)) }
    let transom = rowboatBeam(-half)
    s.layers(-half, 1 - transom, 1, 2 * transom - 2, (2, 2, paint), (4, 1, gunwale))
    for x in [-9, -1, 8] { let beam = rowboatBeam(x)
      s.paint(x, 1 - beam, rowerSeatTexels - 1, 2, 2 * beam - 2, 1, .timber(Props.wood)) }
    for side in [-7, 6] { s.paint(1, side, 5, 1, 1, 2, .metal(brass)) } } }
  static func rowerStroke(frame: Int) -> (sweep: CGFloat, bladeZ: Int) {
    let f = ((frame % rowerFrameCount) + rowerFrameCount) % rowerFrameCount, sweep = cos(CGFloat.pi * CGFloat(f) / 4), bladeZ = f == 0 || f == 4 ? 1 : f < 4 ? 0 : 3
    return (sweep, bladeZ) }
  static func rowerGripX(frame: Int) -> Int { -2 * oarHandleX(sweep: rowerStroke(frame: frame).sweep) }
  private static func oarHandleX(sweep: CGFloat) -> Int { Int((-2 * sweep).rounded()) }
  static func rowboat(frame: Int?, rower: CityVoxelActors? = nil) -> Voxels { .sculpt(rowboatHull()) { hull in if let frame { addOars(to: &hull, frame: frame)
    } else { for y in [-5, 4] { hull.place((-10, y, rowerSeatTexels, 16, 1, 1, .timber(Props.woodEdge)), (5, y - 1, rowerSeatTexels, 4, 2, 1, .timber(Props.wood))) } }
    hull.magnify(by: Float(scale))
    rower?.addAboard(CityPathGraph.Watercraft.rowing, to: &hull) } }
  private static func addOars(to s: inout Voxels, frame: Int) {
    let stroke = rowerStroke(frame: frame), handleX = oarHandleX(sweep: stroke.sweep), bladeX = Int((5 * stroke.sweep).rounded()), gripZ = rowerSeatTexels + 3, oar: UInt32 = Props.woodEdge
    for sign in [-1, 1] { for step in 0...11 { let t = step < 5 ? CGFloat(step) / 4 : CGFloat(step - 4) / 7
        let (fromX, fromZ, toX, toZ) = step < 5 ? (handleX, gripZ, 1, 6) : (1, 6, bladeX, stroke.bladeZ + 1)
        let x = fromX + Int((CGFloat(toX - fromX) * t).rounded()), z = fromZ + Int((CGFloat(toZ - fromZ) * t).rounded()), y = sign > 0 ? 2 + step : -3 - step
        s.paint(x, y, z, 1, 1, 1, .timber(oar)) }
      let bladeY = sign > 0 ? rowingHalfSpanTexels - 4 : -rowingHalfSpanTexels
      s.paint(bladeX - 1, bladeY, stroke.bladeZ, 3, 4, 1, .timber(Props.wood)) } }
  static func moorings(deckEdge: (Int) -> Int, hullSide: Int) -> Voxels { .sculpt { s in let plank: UInt32 = 0xA86F45, edge = deckEdge(Int(Port.gangwayX))
    for y in edge..<hullSide { let z = -7 + (y - edge) * 3 / max(1, hullSide - edge)
      s.paint(0, y, z, 9, 1, 1, .timber(plank))
      for rail in [0, 8] where y > edge { s.paint(rail, y, z + 2, 1, 1, 1, .timber(hemp)) } }
    for x in [-13, 14] { let start = deckEdge(x) - 3
      for y in start..<hullSide { let t = CGFloat(y - start) / CGFloat(max(1, hullSide - start)), sag = Int((4 * t * (1 - t) * 2).rounded())
        s.paint(x, y, -5 + Int((CGFloat(2) * t).rounded()) - sag, 1, 1, 1, .timber(hemp)) } } } } }
extension CityRenderer {
  func enqueueVoxelFerry(queue: inout CityLiveQueue, ferry: CityVehicle, crew: CityPathGraph.Watercraft, depth: CityBodyDepth, load: CGFloat, horn: Date?, celebration: Double, celebrationElapsed: TimeInterval?,
               beat: Double, date: Date, sample: CityPalette.Sample, lighting: CityLighting.Sample) {
    let bounds = ferryVisualBounds(for: ferry)
    guard depth.sees(bounds, padX: 24, padY: 22), let voxelFrame else { return }
    func person(_ a: CityAgentFrame) -> CityVoxelActors { CityVoxelActors(agent: a, field: voxelFrame, reduceMotion: reduceMotion) }
    let port = crew.portPassenger.map(person), starboard = crew.starboardPassenger.map(person), pos = ferry.worldPosition, lit = sample.night > 0.25
    let yaw = Boat.ferryHeading(ferry) * 8 / .pi, step = Int(yaw.rounded()), angle = step & 15
    // Quarter-angle foot offsets keep the composed riders on the deck as the hull stamp changes.
    let trim = Int((yaw * 4).rounded()) - step * 4
    let key = "vehicle.ferry.voxel.\(lit ? 1 : 0).\(port?.key ?? "-").\(starboard?.key ?? "-").\(trim)"
    let occluder = pos.x < Bridge.faceX + Scale.Watercraft.ferry.length / 2 ? CityBridgeArtwork.hull : nil, lantern = Boat.ferryLanternPoint(ferry), point = Iso.project(lantern.x, lantern.y, lantern.z)
    let effects: CityLiveDraw = { [self] context in drawFerryFX(context: &context, lantern: point, horn: horn, celebration: celebration, celebrationElapsed: celebrationElapsed, date: date) }
    enqueueWatercraft(&queue, ferry.id, pos, key, angle, lighting, depth, ferryBounds: bounds, occluder: occluder, wake: { [self] context in
      drawVoxelFerryWater(context: &context, ferry: ferry, angle: angle, load: load, beat: beat, sample: sample)
    }, effects: (point, effects)) { Boat.boardedFerry(lit: lit, port: port, starboard: starboard, trim: CGFloat(trim) * .pi / 32) } }
  private func drawVoxelFerryWater(context: inout CityInk, ferry: CityVehicle, angle: Int, load: CGFloat, beat: Double, sample: CityPalette.Sample) {
    let surfaceZ = Water.surfaceZ, texel = Iso.s * Boat.scale / Scale.groundTexelsPerWorldUnit, foam = nightified(RGB.mix(CalmCityStyle.water, CalmCityStyle.paper, 0.82), sample: sample, attenuation: 0.78)
    let grid = CityPixelGrid.detail, crisp = FillStyle(antialiased: false)
    // Foam dashes are one detail row tall and a whole number of lattice cells long.
    func dash(_ x: CGFloat, _ y: CGFloat, length: CGFloat, opacity: Double) {
      let offset = Boat.worldOffset(x, y, angle: angle), p = Iso.project(ferry.x + offset.dx, ferry.y + offset.dy, surfaceZ), w = max(grid.pitch, grid.snap(length * texel))
      context.fill(Path(grid.rect(p.x - w / 2, p.y, w, grid.pitch)), with: .color(foam.opacity(opacity)), style: crisp) }
    let clock = reduceMotion ? 0 : beat
    if ferry.isDocked || ferry.isHalted { let lap = CGFloat(Motion.wave(clock, hz: 1.7 / (2 * .pi)))
      for x in stride(from: -24, through: 20, by: 11) { for side: CGFloat in [-1, 1] { dash(CGFloat(x) + 3 * lap * side, side * 11.5, length: 6, opacity: 0.45 + 0.15 * Double(lap)) } }
      return }
    let drift = CGFloat(Motion.cycle(clock, period: 1.0 / 3) * 3), arms = (3 + Int((load * 4).rounded())) * 2
    for step in 0..<arms { let along = (CGFloat(step) + drift) * (6 + 2 * load), fade = 1 - Double(step) / Double(arms) * 0.8
      for side: CGFloat in [-1, 1] { dash(-31 - along, side * (9 + along * 0.42), length: 5 + CGFloat(step), opacity: 0.7 * fade) }
      if step < 3 { dash(-33 - along, 0, length: 4, opacity: 0.5 * fade) } } }
  func enqueueVoxelRowboat(queue: inout CityLiveQueue, pose: CityPathGraph.Watercraft.RowboatPose, rower: CityAgentFrame, depth: CityBodyDepth, lighting: CityLighting.Sample) { guard let voxelFrame else { return }
    let frame = rower.state == .sit ? pose.frame : nil, grip = frame.map(Boat.rowerGripX(frame:)), actor = CityVoxelActors(agent: rower, field: voxelFrame, reduceMotion: reduceMotion, oarGripX: grip)
    let key = "vehicle.rowboat.voxel.\(frame ?? -1).\(actor.key)"
    enqueueWatercraft(&queue, "river-rowboat", pose.position, key, pose.angle, lighting, depth, water: pose.water) { Boat.rowboat(frame: frame, rower: actor) } }
  private func enqueueWatercraft(_ queue: inout CityLiveQueue, _ id: String, _ p: CGPoint, _ key: String, _ angle: Int, _ lighting: CityLighting.Sample,
                   _ depth: CityBodyDepth, water level: CGFloat = Water.surfaceZ, ferryBounds: CGRect? = nil, occluder: Path? = nil, wake: CityLiveDraw? = nil,
                   effects: (origin: CGPoint, draw: CityLiveDraw)? = nil, model: () -> Voxels) {
    let vessel = Boat.poses.posed(key, angle: angle, model), anchor = CityWorldAnchor(x: p.x, y: p.y, z: level), inBay = staticPaths.canyon?.bay.contains(p) == true, origin = Iso.project(p.x, p.y, anchor.z)
    let ferry = ferryBounds != nil, screen = ferryBounds ?? IsoProjection.bounds(vessel.silhouette, at: origin)
    guard ferry || depth.visible.intersects(screen) else { return }
    let box = vessel.worldBox(at: p, z: anchor.z), lightCenter = ferry ? Iso.project(p.x, p.y) : nil
    let entity = depth.entity(id, anchor, box: box, bounds: screen, footOrder: ferry, hit: ferry && occluder?.contains(origin) != true ? .ferry : nil)
    func build() -> Voxels { vessel.stack }
    let visible = waterlineVisibleRegion(height: box.maxZ), caster = shadowPainter(lighting), crisp = FillStyle(antialiased: false)
    queue.shadows.add { [self] context in var water = context
      if inBay, let canyon = staticPaths.canyon { water.clip(to: canyon.opening) } else { CityShoreline.clipChannel(&water) }
      if let occluder { water.clip(to: occluder, style: crisp, options: .inverse) }
      caster.drawVoxel(context: &water, key: key, at: origin, angle: angle, surfaceZ: anchor.z, build: build) }
    queue.enqueue(entity) { [self] context in var effectsContext = context
      if let occluder { effectsContext.clip(to: occluder, style: crisp, options: .inverse) }
      var water = effectsContext
      water.clip(to: visible, style: crisp)
      if let wake { var current = water
        CityShoreline.clipChannel(&current)
        wake(&current) }
      drawVoxel(context: &water, key: key, at: origin, angle: angle, surfaceZ: anchor.z, lightCenter: lightCenter, build: build)
      if let effects, visible.contains(effects.origin) { effects.draw(&effectsContext) } } } }
enum CityVoxelWaterfront {
  static let angle = 7, scale = CityScale.waterfrontScale
  static let axisX = Boat.stampAxes[angle]
  static var axisY: CGVector { CGVector(dx: -axisX.dy, dy: axisX.dx) }
  static let pivot: CGPoint = { let mooring = CityVehicleSystem.ferryDock.mooring
    var near: CGFloat = 0, far: CGFloat = 6
    for _ in 0..<48 { let mid = (near + far) / 2, p = CGPoint(x: mooring.x - axisY.dx * mid, y: mooring.y - axisY.dy * mid)
      if p.x > eastBankX(atWorldY: p.y) { far = mid } else { near = mid } }
    return CGPoint(x: mooring.x - axisY.dx * near, y: mooring.y - axisY.dy * near) }()
  static let hullSideY: Int = {
    let mooring = CityVehicleSystem.ferryDock.mooring, standoff = (mooring.x - pivot.x) * axisY.dx + (mooring.y - pivot.y) * axisY.dy, halfBeam = CGFloat(Scale.Watercraft.ferry.widthTexels) / 2 / scale
    return Int((standoff * CityScale.density(CityScale.waterfrontScale) - halfBeam).rounded(.down)) }()
  static let quayX = -46..<30, quayLandY = -16, deckSpans: [(x: Range<Int>, edge: Int)] = [ (-46 ..< -27, 25), (-27..<0, 23), (0..<9, 21), (9..<18, 20), (18..<26, 19)]
  static let deckX = deckSpans[0].x.lowerBound..<deckSpans[deckSpans.count - 1].x.upperBound, pileXs = [-42, -33, -24, -15, -6, 3, 12, 21], lanternBase = SIMD2<Int>(-31, 20)
  static let lanternGlassZ = 6, lanternGlassHeight = 4, boothOrigin = SIMD2<Int>(-45, -15), boothHeight = 17
  private static let benchX = -20, benchY = -12, benchWidth = 8
  enum Stop: CaseIterable, Hashable, Sendable { case entrance, ticketBooth, bench, pier, waiting }
  struct WalkPoint: Sendable { let point: CGPoint, z: CGFloat, stop: Stop? }
  static let walkingPaths: [[WalkPoint]] = {
    func at(_ x: CGFloat, _ y: CGFloat, _ stop: Stop? = nil, seat: Bool = false) -> WalkPoint { let point = world(x, y)
      return WalkPoint(point: point, z: seat ? 2 / CityScale.density(CityScale.waterfrontScale) : walkingSurface(at: point) ?? 0, stop: stop) }
    let stairX = gangwayX, pierY = CGFloat(deckEdge(atX: Int(stairX))) - 1, entrance = at(-4, CGFloat(quayLandY - 13), .entrance), junction = at(-4, -18), head = at(stairX, -7), pier = at(stairX, pierY, .pier)
    let stairs = pitches(-5, Int(pierY), 2).map { at(stairX, CGFloat($0)) }
    let seatX = CGFloat(benchX + benchWidth / 2)
    return [ [entrance, junction, head] + stairs + [pier, at(-3, pierY, .waiting)],
      [junction, at(seatX, CGFloat(benchY + 3)), at(seatX, CGFloat(benchY) + 1.2, .bench, seat: true)], [junction, at(-18, -23), at(-40, -23, .ticketBooth)]] }()
  private static let deckTop = -7
  private static let deckStarts = deckX.map { toeY(atX: $0) - 4 }
  private static func deckStart(atX x: Int) -> Int { deckStarts[x - deckX.lowerBound] }
  private static func treadTop(x: Int, y: Int) -> Int? { let fraction = bevelFraction(at: world(CGFloat(x) + 1, CGFloat(y) + 1))
    guard fraction < 1 else { return nil }
    return x == quayX.lowerBound || (fraction == 0 && y == quayLandY) ? 2 : 1 - 2 * Int((fraction * 5).rounded(.up)) }
  static func walkingSurface(at point: CGPoint) -> CGFloat? {
    let dx = point.x - pivot.x, dy = point.y - pivot.y, x = (dx * axisX.dx + dy * axisX.dy) * CityScale.density(CityScale.waterfrontScale), y = (dx * axisY.dx + dy * axisY.dy) * CityScale.density(CityScale.waterfrontScale)
    guard CGFloat(quayX.lowerBound) <= x, x < CGFloat(quayX.upperBound), CGFloat(quayLandY - 14) <= y, y < CGFloat(deckSpans[0].edge) else { return nil }
    if y < CGFloat(quayLandY) { return x >= -8 && x < 2 ? 1 / CityScale.density(CityScale.waterfrontScale) : nil }
    let row = Int(floor(y / 2)) * 2, col = Int(floor(x / 2)) * 2
    if deckX.contains(col), row >= deckStart(atX: col) { return y < CGFloat(deckEdge(atX: col)) ? CGFloat(deckTop) / CityScale.density(CityScale.waterfrontScale) : nil }
    return treadTop(x: col, y: row).map { CGFloat($0) / CityScale.density(CityScale.waterfrontScale) } }
  static let gangwayX: CGFloat = 4.5, boardingPoint = world(gangwayX, CGFloat(hullSideY) + 1.5)
  static var boardingZ: CGFloat { Water.surfaceZ + CGFloat(Boat.ferryDeckTexels) / CityScale.density(CityScale.watercraftScale) }
  static func deckEdge(atX x: Int) -> Int { deckSpans.first { $0.x.contains(x) }?.edge ?? deckSpans[deckSpans.count - 1].edge }
  static func world(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pivot.cityShift(Boat.worldOffset(x, y, axis: axisX, density: CityScale.density(CityScale.waterfrontScale)), 1) }
  static func eastBankX(atWorldY y: CGFloat) -> CGFloat { let s = (y - 28) / 112
    return River.riverCenter(s).x + River.riverHalfWidth(s) + River.riverLagoonBulge(s) }
  static func bevelFraction(at p: CGPoint) -> CGFloat { min(1, max(0, (eastBankX(atWorldY: p.y) - p.x) / CityShoreline.bevelRun)) }
  static func toeY(atX x: Int) -> Int { var y = quayLandY
    while y < 40, bevelFraction(at: world(CGFloat(x) + 1, CGFloat(y) + 1)) < 1 { y += 1 }
    return y }
  static func corners(x: Range<Int>, y: Range<Int>) -> [CGPoint] { let x0 = CGFloat(x.lowerBound), x1 = CGFloat(x.upperBound), y0 = CGFloat(y.lowerBound), y1 = CGFloat(y.upperBound)
    return [world(x0, y0), world(x1, y0), world(x1, y1), world(x0, y1)] }
  static func box(around points: [CGPoint], z0: CGFloat, z1: CGFloat) -> CityWorldBox { let xs = points.map(\.x), ys = points.map(\.y)
    return CityWorldBox(minX: xs.min() ?? 0, maxX: xs.max() ?? 0, minY: ys.min() ?? 0, maxY: ys.max() ?? 0, minZ: z0, maxZ: z1) }
  static let quayBox = box(around: corners(x: quayX, y: (quayLandY - 14)..<hullSideY), z0: Water.surfaceZ, z1: 11 / CityScale.density(CityScale.waterfrontScale))
  static let boothBox = box(around: corners(x: (boothOrigin.x - 1)..<(boothOrigin.x + 11), y: (boothOrigin.y - 3)..<(boothOrigin.y + 11)), z0: 0, z1: CGFloat(boothHeight) / CityScale.density(CityScale.waterfrontScale))
  static let lanternBox = box(around: corners(x: (lanternBase.x - 1)..<(lanternBase.x + 3), y: (lanternBase.y - 1)..<(lanternBase.y + 3)),
                z0: -7 / CityScale.density(CityScale.waterfrontScale), z1: CGFloat(lanternGlassZ + lanternGlassHeight + 2) / CityScale.density(CityScale.waterfrontScale))
  static let projectedBounds = quayBox.projectedBounds.union(boothBox.projectedBounds).union(lanternBox.projectedBounds).insetBy(dx: -2, dy: -2)
  static var lanternPoint: (x: CGFloat, y: CGFloat, z: CGFloat) { let p = world(CGFloat(lanternBase.x) + 1, CGFloat(lanternBase.y) + 1)
    return (p.x, p.y, (CGFloat(lanternGlassZ) + CGFloat(lanternGlassHeight) / 2) / CityScale.density(CityScale.waterfrontScale)) }
  static let lanternLightColor: UInt32 = 0xFFC779, lanternLightRadius: CGFloat = 3.6, lanternLightPower: CGFloat = 1.3
  static let lanternLights: [CityPixelLight] = { let p = lanternPoint
    return [.world(.init(Float(p.x - pivot.x), Float(p.y - pivot.y), Float(p.z)), lanternLightColor, Float(lanternLightRadius), Float(lanternLightPower), scale: CityScale.waterfrontScale)] }()
  private static let ashlar: [UInt32] = [0xA79A86, 0x9E927F, 0xB2A691, 0x948877], paving: [UInt32] = [0xB9AC95, 0xAA9D87], coping: UInt32 = 0xD2C6AF
  private static let wetStone: UInt32 = 0x7F8574, algae: UInt32 = 0x5C6656, planks: [UInt32] = [0xB47B4D, 0xA86F45], pileWood: UInt32 = 0x6E4A2F, iron: UInt32 = 0x3A3A40
  static func quay() -> Voxels { .sculpt { s in for x in pitches(quayX.lowerBound, quayX.upperBound, 2) { let end = deckX.contains(x) ? deckStart(atX: x) : Int.max
      var y = quayLandY
      while y < end, let top = treadTop(x: x, y: y) {
        let base = top < 1 || x == quayX.lowerBound ? -11 : 0
        let ink: Ink = top >= 1 ? .stone(top == 2 ? coping : paving[((x >> 2) + (y >> 2)) & 1])
          : (top <= -9 ? .leaf(algae) : .stone(top == -7 ? wetStone : ashlar[(x / 2 + y / 2) & 3]))
        s.paint(x, y, base, 2, 2, top - base, ink)
        y += 2 } }
    for y in pitches(quayLandY - 14, quayLandY, 2) { for x in pitches(-8, 2, 2) { s.paint(x, y, 0, 2, 2, 1, .stone((x / 2 + y / 2) & 1 == 0 ? 0xBFAE8C : 0xAE9C7B)) } }
    for span in deckSpans { for x in pitches(span.x.lowerBound, span.x.upperBound, 2) { let inner = deckStart(atX: x)
        s.place((x, inner, deckTop - 1, 2, span.edge - inner - 1, 1, .timber(planks[(x / 2) & 1])), (x, span.edge - 1, -9, 2, 1, 2, .timber(Props.endGrain))) } }
    let first = deckSpans[0].x.lowerBound
    for y in pitches(toeY(atX: first) - 2, deckSpans[0].edge - 1, 4) { s.paint(first, y, -10, 2, 2, 2, .timber(pileWood)) }
    for x in pileXs { s.layers(x, deckEdge(atX: x) - 2, 2, 2, (-10, 7, .timber(pileWood)), (-3, 1, .timber(0x4A3326))) }
    for x in [-13, 14] { s.layers(x, deckEdge(atX: x) - 4, 2, 2, (-7, 2, .metal(iron)), (-5, 1, .metal(0x4A4A52))) }
    let coil = deckEdge(atX: -6) - 6
    s.lay(.timber(0xC9B48A), (-7, coil, -7, 3, 1, 1), (-7, coil + 2, -7, 3, 1, 1), (-7, coil + 1, -7, 1, 1, 1), (-5, coil + 1, -7, 1, 1, 1))
    for (cx, cy, cz) in [(8, -14, 1), (13, -13, 1), (10, -13, 6)] { s.layers(cx, cy, 5, 5, (cz, 2, .timber(Props.wood)), (cz + 2, 1, .timber(0x8A5C3B)), (cz + 3, 2, .timber(Props.woodEdge))) }
    s.layers(19, -12, 3, 3, (1, 1, .timber(0x5E4330)), (2, 2, .timber(0x8A5C3B)), (4, 1, .timber(0x5E4330)), (5, 1, .timber(0xA2724A)))
    for legX in [benchX, benchX + benchWidth - 1] { s.paint(legX, benchY, 1, 1, 2, 1, .metal(iron)) }
    s.place((benchX, benchY, 2, benchWidth, 2, 1, .timber(Props.woodEdge)), (benchX, benchY - 1, 2, benchWidth, 1, 3, .timber(Props.wood)), (-2, -4, 1, 1, 1, 8, .timber(0xEFE3C8)))
    for z in [7, 3] { s.paint(-3, -5, z, 3, 1, 1, 0xF3EBD8) }
    for x in [-4, 0] { s.paint(x, -5, 4, 1, 1, 3, 0xE8743B) } } }
  static func lantern(emission: UInt8) -> Voxels { .sculpt { s in let x = lanternBase.x, y = lanternBase.y, glass = lanternGlassZ
    s.place((x - 1, y - 1, -7, 4, 4, 1, .metal(iron)), (x, y, -6, 2, 2, glass - 1 + 6, .metal(iron)), (x - 1, y - 1, glass - 1, 4, 4, 1, .metal(Props.brass)))
    let h = lanternGlassHeight, pane: UInt32 = emission > 0 ? lanternLightColor : 0x5E6B6A
    Voxels.corners(x: (x - 1, x + 2), y: (y - 1, y + 2)) { s.paint($0, $1, glass, 1, 1, h, .metal(iron)) }
    s.cross(x: x + 1, y: y + 1, z: glass, span: 2, thickness: 4, height: h, color: pane, material: .glass, emission: emission)
    s.place((x - 1, y - 1, glass + h, 4, 4, 1, Ink(iron, .slate)), (x, y, glass + lanternGlassHeight + 1, 2, 2, 1, .metal(Props.brass))) } }
  private static let frontJambs: [Voxels.Block] = [.init(1, 0, 2, 2, 1, 9, 0x3B7C83, .wood), .init(3, 0, 2, 4, 1, 4, 0xEFE3C8, .wood)]
  private static let sideJambs: [Voxels.Block] = [.init(3, 0, 10, 4, 1, 1, 0x3B7C83, .wood), .init(7, 0, 2, 2, 1, 9, 0x3B7C83, .wood), .init(0, 1, 2, 1, 3, 9, 0x3B7C83, .wood), .init(0, 4, 2, 1, 2, 4, 0x3B7C83, .wood)]
  private static let rearWalls: [Voxels.Block] = [.init(0, 4, 8, 1, 2, 3, 0x3B7C83, .wood), .init(0, 6, 2, 1, 3, 9, 0x3B7C83, .wood),
    .init(1, 1, 2, 8, 8, 9, 0x3B7C83, .wood), .init(9, 1, 2, 1, 8, 9, 0x3B7C83, .wood), .init(1, 9, 2, 8, 1, 9, 0x3B7C83, .wood)]
  private static let ticketRoof: [Voxels.Block] = [.init(-1, -1, 11, 12, 12, 1, 0xB04A3A, .slate), .init(0, 0, 12, 10, 10, 1, 0x9A3E30, .slate),
    .init(2, 2, 13, 6, 6, 1, 0x9A3E30, .slate), .init(1, 4, 14, 8, 1, 3, 0xF3EBD8, .wood)]
  static func booth(lit: Bool) -> Voxels { .sculpt { s in let x0 = boothOrigin.x, y0 = boothOrigin.y, pane: UInt32 = lit ? 0xFFC66E : 0x3E5F6E, glow: UInt8 = lit ? 210 : 0
    s.paint(x0 - 1, y0 - 1, 0, 12, 12, 2, .stone(0x9E927F))
    Voxels.corners(x: (x0, x0 + 9), y: (y0, y0 + 9)) { s.paint($0, $1, 2, 1, 1, 9, .timber(0xEFE3C8)) }
    s.stamp(frontJambs, x: x0, y: y0)
    s.paint(x0 + 3, y0, 6, 4, 1, 4, .glass(pane, glow))
    s.stamp(sideJambs, x: x0, y: y0)
    s.paint(x0, y0 + 4, 6, 1, 2, 2, .glass(pane, glow))
    s.stamp(rearWalls, x: x0, y: y0)
    for row in 1...3 { for x in pitches(x0, x0 + 10, 2) { s.paint(x, y0 - row, 11 - row, 2, 1, 1, Ink(((x - x0) / 2).isMultiple(of: 2) ? 0xC44B3A : 0xF1E6CF)) } }
    s.stamp(ticketRoof, x: x0, y: y0)
    for x in [x0 + 2, x0 + 4, x0 + 6] { s.paint(x, y0 + 3, 15, 1, 1, 1, 0x2F4A78) } } } }
extension CityRenderer {
  func enqueueVoxelWaterfront(queue: inout CityLiveQueue, visibleRect: CGRect, lighting: CityLighting.Sample, ferryDocked: Bool) { guard let voxelFrame, visibleRect.intersects(Port.projectedBounds) else { return }
    let origin = Iso.project(Port.pivot.x, Port.pivot.y), step = lampStep(voxelFrame), lit = voxelFrame.sample.night > 0.25, caster = shadowPainter(lighting)
    let anchor = CityWorldAnchor(x: Port.pivot.x, y: Port.pivot.y, z: 0)
    queue.shadows.add { caster.drawVoxel(context: &$0, key: "prop.port.booth.0", at: origin, angle: Port.angle, scale: Port.scale) { Port.booth(lit: false) } }
    func draw(_ context: inout CityInk, _ key: String, _ build: () -> Voxels) {
      drawVoxel(context: &context, key: key, at: origin, angle: Port.angle, scale: Port.scale, extraLights: Port.lanternLights, nearbyLights: false, build: build) }
    func add(_ id: String, _ box: CityWorldBox, _ hit: CityHitTarget, _ key: String, moored: Bool = false, _ build: @escaping () -> Voxels) {
      queue.enqueue(.init(id: id, anchor: anchor, box: box, hitTarget: hit, hitsProjectedBox: true)) { ctx in draw(&ctx, key, build)
        if moored { draw(&ctx, "prop.port.moorings") { Boat.moorings(deckEdge: Port.deckEdge(atX:), hullSide: Port.hullSideY) } } } }
    add("ferry-port", Port.quayBox, .ferryPier, "prop.port.quay", moored: ferryDocked, Port.quay)
    add("ferry-port-lantern", Port.lanternBox, .ferryPier, "prop.port.lantern.\(step)") { Port.lantern(emission: UInt8(step * 30)) }
    add("ferry-ticket-booth", Port.boothBox, .ferryTicketBooth, "prop.port.booth.\(lit ? 1 : 0)") { Port.booth(lit: lit) } }
  func gatherWaterfrontLights(into field: CityVoxelFrame, visible: CGRect) { let p = Port.lanternPoint
    guard visible.contains(Iso.project(p.x, p.y, p.z)) else { return }
    field.add(.world(SIMD3(Float(p.x), Float(p.y), Float(p.z)), Port.lanternLightColor, Float(Port.lanternLightRadius), Float(Port.lanternLightPower))) }
  func drawVoxelPortRipples(context: inout CityInk, time: TimeInterval, visibleRect: CGRect) { let ink = CalmCityStyle.ink.color
    for (index, x) in Port.pileXs.enumerated() { let foot = Port.world(CGFloat(x) + 1, CGFloat(Port.deckEdge(atX: x)) - 1), center = Iso.project(foot.x, foot.y, Water.surfaceZ)
      guard visibleRect.contains(center) else { continue }
      let period = 2.6, phase = reduceMotion ? 0.4 * period : time + Double(index) * 0.37 * period
      for ring in 0..<2 { let progress = CGFloat(Motion.cycle(phase + Double(ring) * 0.5 * period, period: period) / period)
        let radius = 0.12 + 0.26 * progress, rx = radius * Iso.s * 1.414_213_562, ry = radius * Iso.fy * 1.414_213_562, grid = CityPixelGrid.detail
        var wake = Path()
        for side: CGFloat in [-1, 1] { let y = center.y + side * ry
          grid.addLine(&wake, from: CGPoint(x: center.x - rx * 0.6, y: y), to: CGPoint(x: center.x + rx * 0.6, y: y))
          grid.addCell(&wake, at: CGPoint(x: center.x + side * rx, y: center.y)) }
        context.fill(wake, with: .color(ink.opacity(0.16 * Double(1 - progress * 0.8))), style: FillStyle(antialiased: false)) } } } }

// MARK: - W43 §5.7 district clusters, W44 §5.8 triage overflow and §6 burnout/shantytown kits
private typealias Tone = CityVoxelProps.DistrictInk
extension CityVoxelProps {
  /// W43 §3.1 and W44 §3.1 colour tokens used by the cluster kits.
  enum DistrictInk {
    static let burnPlume: UInt32 = 0x4A4440, burnGlow: UInt32 = 0xFF7A1A, soot: UInt32 = 0x3A3632, hazardTape: UInt32 = 0xF2C94C, stripeDark: UInt32 = 0x1C1C1C
    static let strobeBlue: UInt32 = 0x3A7BFF, cargoCrate: UInt32 = 0xB8864B, crateBand: UInt32 = 0x5A4632, housing: UInt32 = 0x63808A
    static let finMetal: UInt32 = 0x75969B, rotorBlade: UInt32 = 0xB4D5D6, mastSteel: UInt32 = 0x8B9BA3, conduitJacket: UInt32 = 0x2B3A4A, nvlinkPulse: UInt32 = 0x8BE04E
    static let fabricPulse: UInt32 = 0x4FC3F7, mist: UInt32 = 0xDCEEFF, rust: UInt32 = 0x7A4A2E, patchBoard: UInt32 = 0x9C7A4F, vaultSteel: UInt32 = 0x5B6670
    static let vaultBrass: UInt32 = 0xC9B37E, vaultLamp: UInt32 = 0xFF9F1C, servePave: UInt32 = 0xC8BFAD, serveSignal: UInt32 = 0x00C2D1, boardDark: UInt32 = 0x1E2329
    static let evalPass: UInt32 = 0x3FB950, relaySignal: UInt32 = 0xA77DFF, downChar: UInt32 = 0x2A2826, kioskTimber: UInt32 = 0x6A5140, indicatorGreen: UInt32 = 0x75827B
    static let crossRed: UInt32 = 0xE5383B, crossWhite: UInt32 = 0xF7F5EF, canopyWhite: UInt32 = 0xECEBE4, floodWhite: UInt32 = 0xF5F1E6, floodMast: UInt32 = 0x5A6068
    static let stretcherFrame: UInt32 = 0xB8BEC4, blanketBlue: UInt32 = 0x6C8EBF, triageMat: UInt32 = 0xC9C2A8, barrierWhite: UInt32 = 0xF2F2EE, stressAmber: UInt32 = 0xFFB020
    static let netMesh: UInt32 = 0x3F4A52, vendingBody: UInt32 = 0x2B5A8C, vendingGlow: UInt32 = 0x9FD6FF, coffeeKiosk: UInt32 = 0x6B4A33, cupLitter: UInt32 = 0xE9E1D0
    static let tarpBlue: UInt32 = 0x2F6FB5, tarpTan: UInt32 = 0xB89B6E, cardboard: UInt32 = 0xA8835A, bedroll: UInt32 = 0x5E6B4E, barrelRust: UInt32 = 0x6E3B23
    static let hearth: UInt32 = 0xFF9A3C, plank: UInt32 = 0x7A6248, cartChrome: UInt32 = 0xA9B0B7 }

  /// One-texel ground decal (flat class: exempt from the T9 graph clearance, still statics-checked); a `ring` outline is `stroke` texels wide.
  static func decal(_ color: UInt32, material: CityVoxelMaterial = .matte, width w: Int = 30, depth d: Int = 30, ring: Bool = false, stroke: Int = 3) -> Voxels { .sculpt { s in
    let ink = Ink(color, material), x = -w / 2, y = -d / 2, t = ring ? stroke : 0
    guard t > 0 else { s.paint(x, y, 0, w, d, 1, ink); return }
    s.lay(ink, (x, y, 0, w, t, 1), (x, d / 2 - t, 0, w, t, 1),
          (x, y + t, 0, t, d - 2 * t, 1), (w / 2 - t, y + t, 0, t, d - 2 * t, 1)) } }

  // W43 §5.7 NEW kits (texel extents from the rung table).
  static func chillerSkid(exhaustRise rise: Int = 0) -> Voxels { .sculpt { s in
    let housing = Ink.metal(Tone.housing), fin = Ink.metal(Tone.finMetal), soot = Ink.metal(Tone.soot)
    s.place((-10, -7, 0, 20, 14, 2, .metal(Tone.mastSteel)), (-9, -6, 2, 18, 12, 8, housing), (-9, -6, 10, 18, 12, 1, fin))
    for x in pitches(-8, 9, 3) { s.paint(x, -7, 3, 1, 1, 6, fin) }
    for cx in [-5, 4] { s.place((-3, -3, 11, 6, 6, 1, .metal(Tone.rotorBlade)), (-1, -1, 11, 2, 2, 1, soot), x: cx)
      if rise > 0 {
        s.paint(cx - 2, 3, 11, 4, 3, rise, housing)
        for z in pitches(14, 11 + rise, 4) { s.paint(cx - 3, 2, z, 6, 5, 1, soot) } } }
    s.paint(8, -7, 7, 1, 1, 2, Ink(Tone.indicatorGreen, .glass, 70)) } }
  static let coolingTowerRadius = 14, coolingTowerHeight = 60
  /// Hyperboloid stack (r 14 at the foot, waist at 0.7 h) with a glowing mouth.
  static func coolingTower(rise: Int = 0, glow: UInt8 = 150) -> Voxels { .sculpt { s in
    let h = coolingTowerHeight + rise, shell = Ink.stone(Tone.burnPlume), band = Ink.stone(Tone.soot)
    func radius(_ z: Int) -> Int { let t = (Double(z) + 2) / Double(h), waist = (t - 0.7) / 0.7
      return min(coolingTowerRadius, Int((9 + 5 * waist * waist).rounded())) }
    for z in pitches(0, h, 4) { s.roundCourse(radius(z), z: z, height: min(4, h - z), z % 16 == 0 ? band : shell) }
    s.roundCourse(radius(h - 4) - 2, z: h, height: 1, .glass(Tone.burnGlow, glow)) } }
  static func cableSpool() -> Voxels { .sculpt { s in let r = 5, cable = Ink.metal(Tone.conduitJacket), flange = Ink.timber(woodEdge)
    Voxels.roundRows(r, step: 2) { u, half in for y in [-6, 4] { s.paint(-half, y, r + u, 2 * half, 2, min(2, r - u), flange) } }
    s.place((-4, -4, 1, 8, 8, 8, cable), (-2, -4, 9, 4, 8, 1, .metal(Tone.mastSteel)), (4, -1, 0, 6, 2, 1, cable)) } }
  static func junctionCabinet() -> Voxels {
    .kit((-4, -3, 0, 8, 6, 12, .metal(Tone.conduitJacket)), (-4, -3, 12, 8, 6, 2, .metal(Tone.mastSteel)), (-3, -4, 3, 6, 1, 8, .metal(Tone.housing)), (2, -5, 9, 1, 1, 1, .glass(Tone.nvlinkPulse, 150))) }
  static func pylon() -> Voxels { .sculpt { s in let mast = Ink.metal(Tone.mastSteel)
    s.paint(-3, -3, 0, 6, 6, 2, steel)
    s.posts(z: 2, rx: 3, ry: 3, size: 1, height: 44, Tone.mastSteel)
    for z in pitches(6, 46, 8) { s.paint(-3, -3, z, 6, 6, 1, mast) }
    s.place((-8, -1, 46, 16, 2, 2, .metal(Tone.conduitJacket)), (-8, -1, 44, 2, 2, 2, .glass(Tone.fabricPulse, 120)), (6, -1, 44, 2, 2, 2, .glass(Tone.fabricPulse, 120))) } }
  static func mistSkid() -> Voxels { .sculpt { s in
    s.place((-8, -5, 0, 16, 10, 1, .metal(Tone.mastSteel)), (-7, -4, 1, 9, 8, 5, .metal(Tone.housing)), (3, -3, 1, 4, 6, 4, .metal(Tone.finMetal)), (-8, -1, 6, 16, 2, 1, .metal(Tone.rotorBlade)))
    for x in pitches(-7, 8, 3) { s.paint(x, -1, 7, 1, 2, 1, .glass(Tone.mist, 40)) } } }
  static func fanWall() -> Voxels { .sculpt { s in let frame = Ink.metal(Tone.housing)
    s.place((-12, -2, 0, 24, 4, 2, frame), (-12, -2, 14, 24, 4, 2, frame), (-12, -2, 2, 2, 4, 12, frame), (10, -2, 2, 2, 4, 12, frame), (-1, -2, 2, 2, 4, 12, frame))
    for cx in [-6, 5] { Voxels.roundRows(5, step: 2) { u, half in s.paint(cx - half, -1, 8 + u, 2 * half, 2, min(2, 5 - u), .metal(Tone.rotorBlade)) }
      s.paint(cx - 1, -3, 7, 2, 1, 2, .metal(Tone.soot)) } } }
  static func cage(lamp: UInt8 = 120) -> Voxels { .sculpt { s in let bar = Ink.metal(Tone.vaultSteel)
    s.paint(-8, -8, 0, 16, 16, 1, bar)
    for v in pitches(-8, 8, 3) { s.lay(bar, (v, -8, 1, 1, 1, 12), (v, 7, 1, 1, 1, 12), (-8, v, 1, 1, 1, 12), (7, v, 1, 1, 1, 12)) }
    s.lay(bar, (-8, -8, 13, 16, 1, 1), (-8, 7, 13, 16, 1, 1), (-8, -7, 13, 1, 14, 1), (7, -7, 13, 1, 14, 1))
    s.place((-5, -5, 1, 10, 10, 6, .metal(Tone.housing)), (-1, -9, 6, 3, 1, 3, .metal(Tone.vaultBrass)), (6, -9, 11, 2, 1, 2, .glass(Tone.vaultLamp, lamp))) } }
  static func container(tint: UInt32 = Tone.cargoCrate) -> Voxels { .sculpt { s in let band = Ink.metal(Tone.crateBand)
    s.place((-18, -7, 0, 36, 14, 13, .metal(tint)), (-18, -7, 13, 36, 14, 1, band))
    for x in pitches(-16, 17, 4) { s.lay(band, (x, -8, 1, 1, 1, 12), (x, 7, 1, 1, 1, 12)) }
    s.lay(band, (18, -6, 1, 1, 1, 12), (18, -1, 1, 1, 1, 12), (18, 4, 1, 1, 1, 12)) } }
  static func patchBarrel() -> Voxels {
    .kit((-3, -3, 0, 6, 6, 9, .metal(Tone.rust)), (-3, -4, 2, 6, 1, 1, .metal(Tone.crateBand)), (-3, -4, 6, 6, 1, 1, .metal(Tone.crateBand)), (-2, -4, 3, 3, 1, 3, .timber(Tone.patchBoard)), (-2, -2, 9, 4, 4, 1, .metal(Tone.soot))) }
  static func kiosk() -> Voxels {
    .kit((-5, -4, 0, 10, 8, 7, .timber(Tone.kioskTimber)), (-4, -5, 4, 8, 1, 2, .timber(woodEdge)), (-5, -4, 7, 1, 1, 3, steel), (4, -4, 7, 1, 1, 3, steel), (-5, 3, 7, 10, 1, 3, .glass(Tone.boardDark)),
         (-6, -5, 10, 12, 10, 2, .metal(Tone.mastSteel)), (-2, -6, 8, 4, 1, 1, .timber(woodEdge))) }
  static func relayPost(lit: UInt8 = 140) -> Voxels { .sculpt { s in let mast = Ink.metal(Tone.mastSteel), baton = Ink(Tone.relaySignal, .matte, lit / 4)
    s.place((-2, -2, 0, 4, 4, 1, steel), (-1, -1, 1, 3, 3, 18, mast), (-2, -2, 19, 4, 4, 1, .glass(Tone.relaySignal, lit)))
    s.place((3, -3, 0, 6, 6, 1, .timber(Tone.kioskTimber)), (3, -3, 1, 1, 1, 8, mast), (8, -3, 1, 1, 1, 8, mast), (3, 2, 1, 1, 1, 8, mast), (8, 2, 1, 1, 1, 8, mast))
    for y in [-2, 0, 2] { s.paint(4, y, 5 + abs(y), 4, 1, 1, baton) } } }
  static func stageBoard(pips: Int = 3, lit: UInt8 = 140) -> Voxels { .sculpt { s in
    s.place((-7, 0, 0, 1, 2, 4, steel), (6, 0, 0, 1, 2, 4, steel), (-8, 0, 4, 16, 2, 8, .metal(Tone.boardDark)))
    for i in 0..<min(5, max(0, pips)) { s.paint(-6 + 3 * i, -1, 9, 2, 1, 2, .glass(Tone.relaySignal, lit)) } } }
  static func scoreboardPost() -> Voxels {
    .kit((-2, -1, 0, 4, 2, 2, steel), (-1, 0, 2, 2, 1, 14, .metal(Tone.mastSteel)), (-6, -1, 16, 12, 2, 8, .metal(Tone.boardDark)), (-4, -2, 19, 3, 1, 3, .glass(Tone.evalPass, 160)), (1, -2, 19, 3, 1, 3, .glass(Tone.evalPass, 60))) }
  static func antennaMast() -> Voxels { .sculpt { s in let mast = Ink.metal(Tone.mastSteel)
    s.place((-3, -3, 0, 6, 6, 2, steel), (-1, -1, 2, 2, 2, 44, mast), (-1, -1, 46, 2, 2, 2, .glass(Tone.serveSignal, 200)))
    for z in pitches(12, 44, 10) { s.paint(-4, 0, z, 8, 1, 1, mast) } } }
  static func plumeVent() -> Voxels { .kit((-4, -4, 0, 8, 8, 2, steel), (-3, -3, 2, 6, 6, 16, .metal(Tone.housing)), (-4, -4, 18, 8, 8, 1, .metal(Tone.soot)), (-2, -2, 19, 4, 4, 1, .glass(Tone.burnGlow, 90))) }
  static func bollardRing() -> Voxels { .sculpt { s in
    for i in 0..<6 { let a = Double(i) * .pi / 3
      s.place((-1, -1, 0, 3, 3, 9, .metal(Tone.mastSteel)), (-1, -1, 9, 3, 3, 1, Ink(Tone.hazardTape)), x: Int((12 * cos(a)).rounded()), y: Int((12 * sin(a)).rounded())) } } }
  static func cones() -> Voxels { .sculpt { s in for i in 0..<3 { s.place((-3, -3, 0, 6, 6, 1, steel), (-2, -2, 1, 4, 4, 3, 0xE97831), (-1, -1, 4, 2, 2, 3, 0xEEE2C4), x: -9 + 9 * i) } } }
  static func crateStack(height: Int) -> Voxels { .sculpt { s in for k in 0..<max(1, height) { packedCrate(&s, x: -7 + k % 2, y: -7, z: 14 * k, size: 14) } } }
  static func forklift() -> Voxels {
    .kit((-8, -5, 0, 14, 10, 6, .metal(Tone.hazardTape)), (-6, -4, 6, 8, 8, 8, .glass(0x54747D)), (-7, -5, 14, 10, 10, 1, steel), (6, -4, 0, 2, 2, 18, steel), (6, 2, 0, 2, 2, 18, steel),
         (8, -4, 0, 8, 2, 1, steel), (8, 2, 0, 8, 2, 1, steel)) }
  static func lineRails() -> Voxels { .kit((-12, -1, 0, 2, 2, 10, steel), (10, -1, 0, 2, 2, 10, steel), (-12, -1, 10, 24, 2, 1, .metal(Tone.mastSteel)), (-12, 0, 5, 24, 1, 1, .metal(Tone.mastSteel))) }
  static func rubble() -> Voxels { .kit((-8, -5, 0, 7, 6, 3, .stone(0x6E6467)), (0, -6, 0, 6, 5, 4, .stone(0x847E79)), (-4, 1, 0, 9, 5, 2, .stone(0x5C5455)), (-2, -2, 3, 5, 4, 2, .stone(0x928A80))) }
  static func collapsedFence() -> Voxels { .kit((-14, -1, 0, 28, 2, 2, .timber(0x6B5141)), (-12, -2, 2, 10, 2, 1, .timber(0x58483E)), (2, 0, 2, 9, 2, 1, .timber(0x58483E)), (-14, -1, 2, 2, 2, 8, .timber(0x6B5141))) }
  static func carcosaSign() -> Voxels { .kit((-1, -1, 0, 2, 2, 20, steel), (-8, -1, 20, 16, 2, 10, Ink(0xE8C547, .matte, 60)), (-6, -2, 23, 12, 1, 4, Ink(Tone.boardDark))) }
  static func overgrowth() -> Voxels { .sculpt { CityVoxelTree.sapling(&$0, x: 0, y: 0, z: 0, size: 28) } }
  static func stringLights() -> Voxels { .sculpt { s in s.place((-12, -1, 0, 2, 2, 26, .timber(0x6B5141)), (10, -1, 0, 2, 2, 26, .timber(0x6B5141)))
    for x in pitches(-10, 10, 3) { s.paint(x, 0, 24 - (10 - abs(x)) / 3, 1, 1, 1, .glass(0xFFD27A, 160)) } } }
  static func festivalStage() -> Voxels {
    .kit((-16, -10, 0, 32, 20, 4, .timber(woodEdge)), (-16, 9, 4, 32, 2, 14, .metal(Tone.boardDark)), (-16, -10, 4, 2, 2, 16, steel), (14, -10, 4, 2, 2, 16, steel), (-16, -10, 20, 32, 2, 2, Ink(0xFFD27A, .matte, 80))) }
  static func umbrella() -> Voxels { .kit((-1, -1, 0, 2, 2, 22, steel), (-10, -10, 22, 20, 20, 2, .timber(Tone.boardDark)), (-6, -6, 24, 12, 12, 1, .timber(Tone.boardDark))) }
  static func patchFence() -> Voxels { .sculpt { s in for x in pitches(-12, 13, 6) { s.paint(x, -1, 0, 2, 2, 14, .metal(Tone.rust)) }
    s.place((-12, 1, 4, 26, 1, 8, .timber(Tone.patchBoard)), (-4, 2, 6, 6, 1, 4, .metal(Tone.rust))) } }

  // W44 §6.1 burnout kits.
  static func strobe(_ color: UInt32 = Tone.stressAmber, glow: UInt8 = 220) -> Voxels { .kit((-2, -2, 0, 4, 4, 2, steel), (-1, -1, 2, 2, 2, 3, .glass(color, glow)), (-2, -2, 5, 4, 4, 1, steel)) }
  /// Roof safety rail, with the top edge above the adjacent tape line (G4).
  static func barrier() -> Voxels { .sculpt { s in let w = Scale.texels(1.0), h = Scale.voxels(metres: 1.15), post = Ink.metal(Tone.floodMast)
    s.place((-w / 2, -2, 0, 3, 4, h, post), (w / 2 - 3, -2, 0, 3, 4, h, post))
    for (i, x) in pitches(-w / 2 + 3, w / 2 - 3, 5).enumerated() { s.paint(x, -1, h / 3, min(5, w / 2 - 3 - x), 2, h - h / 3 - 2, Ink(i % 2 == 0 ? Tone.barrierWhite : SiteState.Pigment.haze.enamel)) } } }
  /// Facade outrigger net (1.2 u out, 0.3 u sag) hanging below its sill attachment at z = 0.
  static func net(width w: Int = 43) -> Voxels { .sculpt { s in let mesh = Ink.metal(Tone.netMesh), out = Scale.texels(1.2), sag = Scale.texels(0.3)
    for y in [-w / 2, w / 2 - 1] { s.paint(0, y, 0, out, 1, 1, .metal(Tone.floodMast)) }
    for x in pitches(0, out, 4) { s.paint(x, -w / 2, -sag * x * (out - x) * 4 / (out * out), 1, w, 1, mesh) }
    for y in pitches(-w / 2 + 4, w / 2, 4) { s.paint(0, y, -sag / 2, out, 1, 1, mesh) } } }
  static func vending() -> Voxels {
    .kit((-5, -4, 0, 10, 8, 20, .metal(Tone.vendingBody)), (-4, -5, 5, 6, 1, 13, .glass(Tone.vendingGlow, 150)), (3, -5, 8, 1, 1, 4, .metal(Tone.mastSteel)), (-4, -5, 1, 8, 1, 3, .metal(Tone.boardDark))) }
  static func coffeeKiosk() -> Voxels {
    .kit((-9, -6, 0, 18, 12, 14, .timber(Tone.coffeeKiosk)), (-10, -8, 14, 20, 2, 2, Ink(Tone.crossWhite)), (-10, -6, 16, 20, 12, 2, .timber(Tone.coffeeKiosk)), (-6, -7, 6, 12, 1, 6, .glass(0xFFD9A0, 90))) }
  /// `cupLitter` scatter inside the 2 u doorway radius.
  static func cups(count: Int, seed: UInt64, reach: CGFloat = 1.7) -> Voxels { .sculpt { s in var rng = SplitMix64(state: seed)
    let texelReach = Double(Scale.texels(reach))
    for _ in 0..<max(0, count) { let a = Double(rng.next() >> 11) * 0x1p-53 * 2 * .pi, r = texelReach * (Double(rng.next() >> 11) * 0x1p-53).squareRoot(), tall = rng.next() & 1 == 0
      s.paint(Int((r * cos(a)).rounded()), Int((r * sin(a)).rounded()), 0, tall ? 1 : 2, tall ? 1 : 2, tall ? 2 : 1, Ink(Tone.cupLitter)) } } }

  // W44 §6.2 shantytown kits.
  static func bedroll() -> Voxels { .kit((-12, -5, 0, 24, 10, 2, Ink(Tone.bedroll)), (8, -5, 2, 5, 10, 3, Ink(0x4D583F))) }
  static func leanTo() -> Voxels { .sculpt { s in let board = Ink(Tone.cardboard)
    for k in 0..<8 { s.paint(-12 + 3 * k, -10, 0, 3, 20, 22 - 3 * k, board) }
    s.paint(-13, -10, 0, 1, 20, 22, Ink(0x8C6B45)) } }
  static func cart() -> Voxels { .sculpt { s in let chrome = Ink.metal(Tone.cartChrome)
    Voxels.corners(x: (-8, 6), y: (-5, 4)) { s.paint($0, $1, 0, 2, 2, 2, .metal(Tone.soot)) }
    s.paint(-9, -6, 2, 18, 12, 1, chrome)
    for x in pitches(-9, 10, 3) { s.lay(chrome, (x, -6, 3, 1, 1, 11), (x, 5, 3, 1, 1, 11)) }
    s.lay(chrome, (-9, -5, 3, 1, 10, 11), (8, -5, 3, 1, 10, 11), (-9, -6, 13, 18, 12, 1), (-12, -6, 14, 3, 12, 1)) } }
  static func tarp(blue: Bool = true) -> Voxels { .sculpt { s in let cloth = Ink(blue ? Tone.tarpBlue : Tone.tarpTan)
    s.place((-16, -1, 0, 2, 2, 30, .timber(0x6B5141)), (14, -1, 0, 2, 2, 30, .timber(0x6B5141)))
    for y in pitches(-14, 14, 4) { s.paint(-16, y, 28 - abs(y) * 3 / 4, 32, 4, 2, cloth) } } }
  /// Standard oil drum; `flame` ∈ [0, 1] is the fractional barrel's flame size.
  static func barrel(flame: Double = 1) -> Voxels { .sculpt { s in let r = Scale.voxels(metres: 0.3), h = Scale.barrelHeight, tongue = Int((10 * max(0, min(1, flame))).rounded())
    s.roundCourse(r, z: 0, height: h, .metal(Tone.barrelRust))
    for z in [h / 4, h * 2 / 3] { s.paint(-r, -r - 1, z, 2 * r, 1, 1, .metal(Tone.soot)) }
    if tongue > 0 { s.place((-3, -3, h, 6, 6, max(1, tongue / 2), Ink(Tone.hearth, .matte, 220)), (-1, -1, h, 2, 2, tongue, Ink(0xFFD27A, .matte, 255))) } } }
  static func soupTable(steam: UInt8 = 60) -> Voxels { .sculpt { s in
    let z = Scale.counterHeight
    Voxels.corners(x: (-18, 16), y: (-6, 4)) { s.paint($0, $1, 0, 2, 2, z - 2, steel) }
    s.paint(-20, -8, z - 2, 40, 16, 2, .timber(0xD8D2C0))
    s.place((-6, -5, 0, 10, 10, 7, .metal(Tone.mastSteel)), (-6, -5, 7, 10, 10, 1, .metal(Tone.cartChrome)), (-3, -2, 8, 4, 4, 3, .glass(Tone.mist, steam)), z: z)
    for x in [8, 12] { s.paint(x, -2, z, 3, 3, 3, Ink(Tone.cupLitter)) } } }
  /// Boarded shopfront: `boardDark` backing sheet plus 3 `plank` boards (sheets ≥ 2 texels thick).
  static func planks(width w: Int = 40, height h: Int = 36) -> Voxels { .sculpt { s in
    s.paint(-w / 2, 0, 0, w, 2, h, .metal(Tone.boardDark))
    for (i, z) in [h / 6, h / 2 - 3, h - h / 4].enumerated() { s.paint(-w / 2 - 2, -2, z + (i == 1 ? 1 : 0), w + 4, 2, 5, .timber(Tone.plank)) } } }
  static func shack(variant: Int = 0) -> Voxels { .sculpt { s in let board = Ink.timber(Tone.plank), box = Ink(Tone.cardboard), cloth = Ink(variant % 2 == 0 ? Tone.tarpBlue : Tone.tarpTan)
    s.place((-18, -14, 0, 36, 28, 2, .timber(0x5C4A36)), (-18, -14, 2, 2, 28, 30, board), (16, -14, 2, 2, 28, 30, board), (-16, 12, 2, 32, 2, 30, box), (-16, -14, 2, 10, 2, 30, box), (6, -14, 2, 10, 2, 30, board))
    for (i, y) in pitches(-16, 16, 4).enumerated() { s.paint(-20, y, 32 + min(i, 7 - i), 40, 4, 2, cloth) } } }

  // W44 §3.2 / §5.8 medical overflow props (contract API).
  static let triageTentLength = Scale.texels(1.8), triageTentWidth = Scale.texels(1.6), triageTentHeight = Scale.texels(1.3)
  /// Ridge tent 1.8 × 1.6 × 1.3 u (ridge along x), `canopyWhite`, a 0.4 u `crossRed` cross on both gables. `unfold` ∈ [0, 1] scales the rise.
  static func triageTent(unfold: Double = 1) -> Voxels { .sculpt { s in
    let u = max(0, min(1, unfold)), w = triageTentLength, half = triageTentWidth / 2
    guard u > 0 else { return }
    let h = max(2, Int((Double(triageTentHeight) * u).rounded())), eave = h / 2
    let canvas = Ink(Tone.canopyWhite)
    s.paint(-w / 2, -half, 0, w, 2 * half, 1, Ink(Tone.triageMat))
    s.posts(z: 1, rx: w / 2, ry: half, size: 2, height: eave, Tone.floodMast)
    for y in pitches(0, half, 2) {
      let d = min(2, half - y), z = h - 2 - (h - eave - 1) * (y + d) / half
      s.lay(canvas, (-w / 2, y, z, w, d, 3), (-w / 2, -y - d, z, w, d, 3))
      for x in [-w / 2, w / 2 - 2] {
        s.lay(canvas, (x, y, eave, 2, d, z - eave), (x, -y - d, eave, 2, d, z - eave)) } }
    let arm = Int((Double(Scale.texels(0.4)) * u).rounded()), bar = arm / 3, cz = eave + arm / 2
    let cross = Ink(Tone.crossRed, .matte, 40)
    for x in [-w / 2 - 1, -w / 2 + w] { s.lay(cross, (x, -arm / 2, cz - bar / 2, 1, arm, bar), (x, -bar / 2, cz - arm / 2, 1, bar, arm)) } } }
  /// Long axis +y. The walking system lifts the patient to this same mattress top.
  static func triageCot(blanket: Bool = false) -> Voxels { .sculpt { s in
    let w = Scale.Medical.bedWidth, l = Scale.Medical.bedLength, deck = Scale.Medical.cot - 2, frame = Ink.metal(Tone.stretcherFrame)
    Voxels.corners(x: (-w / 2, w / 2 - 2), y: (-l / 2, l / 2 - 2)) { s.paint($0, $1, 0, 2, 2, deck, .metal(Tone.floodMast)) }
    s.place((-w / 2, -l / 2, deck, w, l, 1, frame), (-w / 2 + 2, -l / 2 + 2, deck + 1, w - 4, l - 4, 1, Ink(0xE6E2D6)))
    if blanket { s.paint(-w / 2 + 2, -l / 2 + 12, deck + 2, w - 4, l - 16, 3, Ink(Tone.blanketBlue)) } } }
  /// Floodlight mast: 0.15 u post, 3.6 u tall, 0.5 × 0.3 u head facing −y; `intensity` ∈ [0, 1] is the lens glow (beam cone 38° is drawn by lighting).
  static func triageFloodlight(intensity: Double = 1) -> Voxels { .sculpt { s in
    let post = Scale.texels(0.15), top = Scale.texels(3.6), head = Scale.texels(0.5), deep = Scale.texels(0.3), mast = Ink.metal(Tone.floodMast)
    let glow = UInt8(max(0, min(255, (255 * intensity).rounded())))
    s.place((-6, -6, 0, 12, 12, 2, mast), (-post / 2, -post / 2, 2, post, post, top - 2, mast), (-head / 2, -deep / 2 - 2, top, head, deep, 6, mast), (-head / 2 + 1, -deep / 2 - 3, top + 1, head - 2, 1, 4, .glass(Tone.floodWhite, glow))) } }
  /// Carried decks are anchored at the bearers' hand height. Standing ones have legs.
  static func stretcher(legs: Bool = false) -> Voxels { .sculpt { s in
    let w = Scale.Medical.bedWidth, l = Scale.Medical.bedLength, z = legs ? Scale.Medical.carry : 0, frame = Ink.metal(Tone.stretcherFrame)
    if legs { Voxels.corners(x: (-w / 2 + 1, w / 2 - 3), y: (-l / 2 + 6, l / 2 - 8)) { s.place((0, 0, 0, 3, 3, 1, .metal(Tone.soot)), (0, 0, 1, 2, 2, z - 1, frame), x: $0, y: $1) } }
    s.place((-w / 2, -l / 2 - 4, z, 2, l + 8, 2, frame), (w / 2 - 2, -l / 2 - 4, z, 2, l + 8, 2, frame), (-w / 2 + 2, -l / 2, z - 1, w - 4, l, 1, Ink(0x3E6E8C)), (-w / 2 + 2, l / 2 - 2, z, w - 4, 2, 1, Ink(0xF2F2EE))) } }
}

/// Cached native geometry; the same authored box extents drive the physical clearance
/// and the cluster stamps, including rail and sheet overhangs.
enum CityDistrictKit: Int, CaseIterable, Sendable {
  case lantern, stanchions, bench, leaves, crate, beacon, queueGate, reliefRail, faultMarker
  case chiller, trench, soot, tower, strobe, coffee, vending, cup, barrier, net, tent
  case blanket, table, planter, garden, lights, stage
  case dispatch, rails, abyss, rubble, vines, char, fence, sign, overgrowth
  case bedroll, mat, leanTo, cart, tarp, tanTarp, barrel, soupTable, planks, shack, tanShack
  case barricade, tape, ash, scorch, manhole, spool, junction, pylon
  case puddle, mistSkid, fan, repair, cones, patchBarrel, rust, patchFence, cage
  case pallet, crates, stack, container, forklift, paving, kiosk, bollards, antenna
  case vent, umbrella, scoreboard, relay, stageBoard, cot, floodlight, triageStrobe

  struct Recipe: Sendable {
    let model: Voxels, halfX: CGFloat, halfY: CGFloat, radius: CGFloat, flat: Bool
    init(_ model: Voxels) {
      let box = model.worldBox(at: .zero)
      let x = max(-box.minX, box.maxX), y = max(-box.minY, box.maxY)
      (halfX, halfY, radius, flat) = (x, y, hypot(x, y), model.heightRange.upperBound <= 1)
      self.model = model
    }
  }

  var recipe: Recipe { Self.recipes[rawValue] }
  private static let recipes = allCases.map { Recipe($0.make()) }

  private func make() -> Voxels {
    switch self {
    case .lantern: Props.lantern(emission: 145)
    case .stanchions: Props.reservationStanchions(.paused)
    case .queueGate: Props.reservationStanchions(.waiting)
    case .reliefRail: Props.reservationStanchions(.relief)
    case .faultMarker: Props.strobe(SiteState.Code.fault.scene.pigment.enamel)
    case .bench: Props.bench()
    case .leaves: Props.decal(0xAE9867, material: .foliage, width: 24, depth: 22, ring: true)
    case .crate: .sculpt { s in
      Props.packedCrate(&s, x: -8, y: -8, z: 0, size: 16)
      s.paint(-9, -9, 17, 18, 18, 2, Ink(Tone.tarpBlue)) }
    case .beacon: Props.releaseBeacon(emission: 175)
    case .chiller: Props.chillerSkid()
    case .trench: Props.decal(Tone.conduitJacket, width: 36, depth: 4)
    case .soot: Props.decal(Tone.soot, ring: true)
    case .tower: Props.coolingTower()
    case .strobe: Props.strobe()
    case .coffee: Props.coffeeKiosk()
    case .vending: Props.vending()
    case .cup: Props.cups(count: 1, seed: 0, reach: 0)
    case .barrier: Props.barrier()
    case .net: Props.net()
    case .tent: Props.triageTent()
    case .blanket: Props.picnicBlanket()
    case .table: Props.bistroTable()
    case .planter: Props.planter(variant: 1)
    case .garden: Props.gardenBed()
    case .lights: Props.stringLights()
    case .stage: Props.festivalStage()
    case .dispatch: Props.dispatchCrates()
    case .rails: Props.lineRails()
    case .abyss: Props.decal(Tone.boardDark, ring: true)
    case .rubble: Props.rubble()
    case .vines: Props.decal(0x3F7A3A, material: .foliage, ring: true)
    case .char: Props.decal(Tone.downChar)
    case .fence: Props.collapsedFence()
    case .sign: Props.carcosaSign()
    case .overgrowth: Props.overgrowth()
    case .bedroll: Props.bedroll()
    case .mat: Props.decal(Tone.cardboard, width: 22, depth: 20)
    case .leanTo: Props.leanTo()
    case .cart: Props.cart()
    case .tarp: Props.tarp()
    case .tanTarp: Props.tarp(blue: false)
    case .barrel: Props.barrel()
    case .soupTable: Props.soupTable()
    case .planks: Props.planks()
    case .shack: Props.shack()
    case .tanShack: Props.shack(variant: 1)
    case .barricade: Props.hazardBarricade(beaconOn: true)
    case .tape: Props.reservationStanchions(.caution)
    case .ash: Props.decal(0x77746E, width: 25, depth: 24)
    case .scorch: Props.decal(Tone.downChar, ring: true)
    case .manhole: Props.decal(Tone.conduitJacket, width: 12, depth: 12, ring: true)
    case .spool: Props.cableSpool()
    case .junction: Props.junctionCabinet()
    case .pylon: Props.pylon()
    case .puddle: Props.decal(Tone.mist, width: 16, depth: 10)
    case .mistSkid: Props.mistSkid()
    case .fan: Props.fanWall()
    case .repair: Props.scaffoldCradle(width: 20, depth: 12)
    case .cones: Props.cones()
    case .patchBarrel: Props.patchBarrel()
    case .rust: Props.decal(Tone.rust, width: 22, depth: 20)
    case .patchFence: Props.patchFence()
    case .cage: Props.cage()
    case .pallet: Props.loadingPallet()
    case .crates: Props.crateStack(height: 2)
    case .stack: Props.crateStack(height: 3)
    case .container: Props.container()
    case .forklift: Props.forklift()
    case .paving: Props.decal(Tone.servePave)
    case .kiosk: Props.kiosk()
    case .bollards: Props.bollardRing()
    case .antenna: Props.antennaMast()
    case .vent: Props.plumeVent()
    case .umbrella: Props.umbrella()
    case .scoreboard: Props.scoreboardPost()
    case .relay: Props.relayPost()
    case .stageBoard: Props.stageBoard()
    case .cot: Props.triageCot()
    case .floodlight: Props.triageFloodlight()
    case .triageStrobe: Props.strobe(Tone.strobeBlue)
    }
  }

  private static let rows: [[[CityDistrictKit]]] = DurationBank.Axis.allCases.map { axis in
    switch axis {
    case .parked: [[.lantern], [.stanchions], [.bench], [.leaves], [.crate], [.beacon]]
    case .burn: [[], [.chiller, .strobe], [.trench, .coffee, .vending, .cup], [.soot, .barrier], [.chiller, .reliefRail], [.tower, .tent]]
    case .calm: [[.blanket], [.table], [.planter], [.garden], [.lights], [.stage]]
    case .queue: [[.queueGate], [.dispatch], [.kiosk], [.rails], [.rails], [.abyss]]
    case .down: [[.rubble], [.vines], [.char], [.fence], [.sign], [.overgrowth]]
    case .jobless: [[.bedroll, .mat], [.leanTo, .cart], [.tarp, .tanTarp, .barrel], [.soupTable], [.planks], [.shack, .tanShack]]
    case .hazard: [[.barricade], [.tape], [.ash], [.barricade], [.scorch], [.scorch]]
    case .sync: [[.manhole], [.spool], [.spool], [.junction], [.trench], [.pylon]]
    case .throttle: [[.puddle], [.mistSkid], [.mistSkid], [.fan], [.fan], [.fan]]
    case .fault: [[.faultMarker], [.repair], [.cones], [.crate], [.scorch], [.repair]]
    case .scar: [[.patchBarrel], [.rust], [.patchBarrel], [.patchFence], [.patchFence], [.patchFence]]
    case .vault: [[.cage], [.cage], [.pallet], [.pallet], [.pallet], [.pallet]]
    case .freight: [[.pallet], [.crates], [.stack], [.container], [.container], [.forklift]]
    case .relay: [[.relay], [.stageBoard], [.stageBoard], [.stageBoard], [.stageBoard], [.stageBoard]]
    case .serve: [[.paving], [.dispatch], [.kiosk], [.bollards], [.kiosk], [.antenna]]
    case .train: [[.container], [.container], [.vent], [.vent], [.vent], [.vent]]
    case .eval: [[.table], [.umbrella], [.scoreboard], [.scoreboard], [.scoreboard], [.scoreboard]]
    }
  }

  static func row(_ axis: DurationBank.Axis, _ rung: Int) -> [Self] { rows[axis.rawValue][rung] }
}

/// A fractional final item scales continuously instead of adding a full prop at an integer boundary.
enum CityDistrictRungs {
  struct Amount: Sendable, Equatable {
    let kit: CityDistrictKit, count: Double
    var slots: Range<Int> { 0..<Int(count.rounded(.up)) }
    func fraction(_ slot: Int) -> Double { min(1, max(0, count - Double(slot))) }
    func model(at slot: Int) -> Voxels? {
      let scale = fraction(slot)
      guard scale > 0 else { return nil }
      var model = kit == .barrel ? Props.barrel(flame: scale) : kit.recipe.model
      if scale < 1, kit != .barrel { model.magnify(by: Float(scale)) }
      return model
    }
  }

  static func burnout(_ age: DurationIntegrator) -> [Amount] {
    let k = LadderKit(.burn), beta = age.depth(tau: k.tau)
    func w(_ i: Int) -> Double { k.weight(i, age) }
    let scale = 1 + beta / log1p(LadderKit.ages[5] / k.tau)
    return amounts([(.strobe, w(1)), (.chiller, w(1) * scale), (.coffee, w(2)), (.vending, 2 * w(2)), (.cup, 4 * beta * w(2)),
                    (.barrier, w(3)), (.net, w(3)), (.soot, w(3) * scale), (.reliefRail, w(4)), (.tower, w(5) * scale), (.tent, w(5) * scale)])
  }

  static func shantytown(_ age: DurationIntegrator, members: Double) -> [Amount] {
    let k = LadderKit(.jobless), gamma = age.depth(tau: k.tau), m = max(0, members)
    func w(_ i: Int) -> Double { k.weight(i, age) }
    let week = log1p(LadderKit.ages[5] / k.tau), phase = gamma / week
    let openEnded = phase * (1 + 0.5 * (phase - 1) / (phase + 1))
    return amounts([(.bedroll, m * w(0)), (.mat, m * w(0)), (.leanTo, m / 2 * w(1)), (.cart, m / 3 * w(1)),
                    (.tarp, m / 4 * w(2)), (.barrel, m / 8 * w(2)), (.soupTable, min(1, m) * w(3)),
                    (.planks, m * w(4)), (.shack, m * w(5) * openEnded)])
  }

  /// 8 sites on the first ring, six more per outer ring (approximately π u apart).
  /// Direct indexing keeps the shantytown expansion independent of the amount already built.
  static func shackSite(_ index: Int, around center: CGPoint, seed: UInt64) -> CGPoint {
    let i = Double(index), ring = floor((sqrt(25 + 12 * i) - 5) / 6)
    let offset = i - ring * (3 * ring + 5), radius = 4 + 3 * ring
    let phase = Double(SplitMix64.mix(seed) >> 11) * 0x1p-53
    let angle = 2 * Double.pi * (phase + offset / (8 + 6 * ring))
    return .init(x: center.x + CGFloat(radius * cos(angle)), y: center.y + CGFloat(radius * sin(angle)))
  }



  static func triage(pLawn: Double, delta: Double, omega: Double) -> [Amount] {
    let tents = CityTriageSpill.density(pLawn: pLawn, delta: delta)
    return amounts([(.cot, pLawn), (.tent, tents), (.floodlight, (1 + 2 * delta) * min(1, tents)),
                    (.triageStrobe, tents * 0.25 * Curve.ss(1, 2, omega))])
  }

  private static func amounts(_ rows: [(CityDistrictKit, Double)]) -> [Amount] {
    rows.compactMap { kit, count in count > 0 ? Amount(kit: kit, count: count) : nil }
  }
}

enum CityDistrictClusters {
  private static let axes = DurationBank.Axis.allCases, ladders = axes.map(LadderKit.init)
  private static let burnLadder = LadderKit(.burn)
  struct Cell: Hashable, Sendable, Comparable {
    let x: Int, y: Int
    static func < (a: Self, b: Self) -> Bool { (a.y, a.x) < (b.y, b.x) }
    var center: CGPoint { .init(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5) }
    var seed: UInt64 { SplitMix64.mix(UInt64(truncatingIfNeeded: x)) ^ (UInt64(truncatingIfNeeded: y) &* 0x9E37_79B9_7F4A_7C15) }
  }

  struct Plot: Sendable {
    let id: String, doorway: CGPoint, seed: UInt64, axes: DurationBank, burnStep: Int
    init(id: String, doorway: CGPoint, axes: DurationBank, seed: UInt64? = nil) {
      (self.id, self.doorway, self.axes) = (id, doorway, axes)
      self.seed = seed ?? UInt64(truncatingIfNeeded: cityStableByteHash(id))
      burnStep = Int(4 * axes[.burn].depth(tau: CityDistrictClusters.burnLadder.tau))
    }

    var word: UInt64 {
      var rungs: UInt64 = 0, radii: UInt64 = 0
      for kit in CityDistrictClusters.ladders {
        let age = axes[kit.axis]
        rungs |= UInt64(min(7, floor(age.depth(tau: kit.tau)))) << (3 * kit.axis.rawValue)
        radii = SplitMix64.mix(radii ^ UInt64((2 * kit.radius(age)).rounded(.down)))
      }
      return SplitMix64.mix(rungs ^ radii ^ UInt64(burnStep) &* 0x9E37_79B9_7F4A_7C15)
    }
  }

  struct Stamp: Sendable, Equatable {
    let cell: Cell, axis: DurationBank.Axis, rung: Int, kit: CityDistrictKit
    var center: CGPoint { cell.center }
    var radius: CGFloat { kit.recipe.radius }
    var flat: Bool { kit.recipe.flat }
    var rect: CGRect {
      let p = center, k = kit.recipe
      return .init(x: p.x - k.halfX, y: p.y - k.halfY, width: 2 * k.halfX, height: 2 * k.halfY)
    }
  }

  struct Placement: Sendable, Equatable {
    let id: String, word: UInt64, stamps: [Stamp], key: String
    private let burnStep: Int
    private var towerRise: Int { 2 * burnStep }
    var visualHeight: CGFloat { 2.5 + Scale.world(towerRise) }

    init(id: String, word: UInt64, stamps: [Stamp], burnStep: Int = 0) {
      (self.id, self.word, self.stamps, self.burnStep) = (id, word, stamps, burnStep)
      let geometry = stamps.reduce(UInt64(0)) { hash, stamp in
        SplitMix64.mix(hash ^ stamp.cell.seed ^ (UInt64(stamp.kit.rawValue) << 48))
      }
      key = "cluster:\(id):\(String(word, radix: 16)):\(String(geometry, radix: 16))"
    }

    func model(at anchor: CGPoint, heightAt: (CGPoint) -> CGFloat = { _ in 0 }) -> Voxels {
      let unit = Float(CityScale.groundTexelsPerWorldUnit)
      let patina = BurnoutFittings.exhaust(depth: Double(burnStep) * 0.25)
      var chiller: Voxels?, tower: Voxels?, soot: Voxels?
      func cached(_ model: inout Voxels?, _ make: @autoclosure () -> Voxels) -> Voxels {
        if let model { return model }
        let built = make()
        model = built
        return built }
      return .sculpt { s in
        for stamp in stamps {
          let p = stamp.center
          let offset = SIMD3(Float(p.x - anchor.x) * unit, Float(p.y - anchor.y) * unit, Float(heightAt(p)) * unit)
          let model: Voxels
          switch stamp.kit {
          case .chiller where burnStep > 0:
            model = cached(&chiller, Props.chillerSkid(exhaustRise: burnStep))
          case .tower where burnStep > 0:
            model = cached(&tower, Props.coolingTower(rise: towerRise, glow: UInt8(150 + 100 * patina)))
          case .soot where burnStep > 0:
            model = cached(&soot, Props.decal(Tone.soot, ring: true, stroke: 3 + Int(11 * patina)))
          default: model = stamp.kit.recipe.model
          }
          s.add(model, at: offset, reversed: stamp.cell.seed & 1 == 1)
        }
      }
    }

    func registerSolids(in occupancy: inout WorldSpace.Statics) {
      for stamp in stamps where !stamp.flat { occupancy.register(rect: stamp.rect, tag: .accretion) }
    }
  }

  private static let blockers = WorldSpace.Statics.TagTable(Set<WorldSpace.Statics.Tag>([
    .road, .avenue, .intersection, .bridge, .river, .building, .parkingLot, .parkingDriveway,
    .parkingStall, .lamp, .fixture, .activity, .tree, .hospital, .triageLawn,
  ]))

  static func place(_ plots: [Plot], in bounds: CGRect, occupancy: WorldSpace.Statics, graph: CityPathGraph) -> [Placement] {
    place(plots, in: bounds, isClear: { occupancy.isClear($0, against: blockers) },
          clearance: { graph.clearance(at: $0, upTo: $1) })
  }

  static func place(_ plots: [Plot], in bounds: CGRect, isClear: (CGRect) -> Bool,
                    clearance: (CGPoint, CGFloat) -> CGFloat) -> [Placement] {
    let plots = plots.sorted { $0.id < $1.id }
    var winning: [Cell: (plot: Int, stamp: Stamp, priority: UInt64)] = [:]
    for (i, plot) in plots.enumerated() {
      visit(plot, in: bounds, isClear: isClear, clearance: clearance) { stamp in
        let priority = SplitMix64.mix(stamp.cell.seed ^ plot.seed)
        if let incumbent = winning[stamp.cell], incumbent.priority >= priority { return }
        winning[stamp.cell] = (i, stamp, priority)
      }
    }
    var stamps = Array(repeating: [Stamp](), count: plots.count)
    for winner in winning.values { stamps[winner.plot].append(winner.stamp) }
    return plots.indices.map { i in
      let plot = plots[i]
      return .init(id: plot.id, word: plot.word, stamps: stamps[i].sorted { $0.cell < $1.cell }, burnStep: plot.burnStep)
    }
  }

  private static func visit(_ plot: Plot, in bounds: CGRect, isClear: (CGRect) -> Bool,
                            clearance: (CGPoint, CGFloat) -> CGFloat, emit: (Stamp) -> Void) {
    let rungs = LadderKit.ages.count
    var radii = [Double](repeating: 0, count: axes.count), weights = [Double](repeating: 0, count: axes.count * rungs), reach = 0.0
    for (i, kit) in ladders.enumerated() {
      let age = plot.axes[kit.axis], start = kit.axis == .burn ? 1 : 0
      guard kit.weight(start, age) > 0 else { continue }
      radii[i] = kit.radius(age)
      reach = max(reach, radii[i])
      for rung in start..<rungs { weights[i * rungs + rung] = kit.weight(rung, age) }
    }
    guard reach > 0 else { return }
    let rotation = Double(SplitMix64.mix(plot.seed ^ 0xC1) >> 11) * 0x1p-53
    let window = plot.doorway.citySquare(reach).intersection(bounds)
    guard !window.isEmpty else { return }
    for y in Int(floor(window.minY))..<Int(ceil(window.maxY)) {
      for x in Int(floor(window.minX))..<Int(ceil(window.maxX)) {
        let cell = Cell(x: x, y: y), p = cell.center
        guard bounds.contains(p) else { continue }
        let dx = Double(p.x - plot.doorway.x), dy = Double(p.y - plot.doorway.y)
        let turn = atan2(dy, dx) / (2 * .pi) - rotation
        let i = min(axes.count - 1, Int((turn - floor(turn)) * Double(axes.count)))
        let radius = radii[i]
        guard radius > 0 else { continue }
        let distance = hypot(dx, dy), kit = ladders[i], axis = kit.axis
        guard distance > 0, distance < radius else { continue }
        let radial = 1 - Curve.ss(radius - 2, radius, distance)
        let seed = cell.seed
        // Keep every achieved inner rung; the outer annuli acquire higher rungs as the petal expands.
        let rungOffset = Int(SplitMix64.mix(seed ^ plot.seed) % UInt64(rungs))
        for j in LadderKit.ages.indices.reversed() {
          let rung = (j + rungOffset) % rungs, density = radial * weights[i * rungs + rung]
          let row = CityDistrictKit.row(axis, rung)
          guard !row.isEmpty, kit.admits(seed ^ (UInt64(rung) << 56), density: density) else { continue }
          let variant = Int(SplitMix64.mix(seed ^ (UInt64(rung) << 32)) % UInt64(row.count))
          let stamp = Stamp(cell: cell, axis: axis, rung: rung, kit: row[variant]), distanceNeeded = 0.6 + stamp.radius
          guard isClear(stamp.rect.cityInset(-0.15)),
                stamp.flat || clearance(p, distanceNeeded) >= distanceNeeded else { continue }
          emit(stamp)
          break
        }
      }
    }
  }
}
