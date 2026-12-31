import GodWorld
import SwiftUI
import VoxelEngine
import WorldSim

/// The app's colours for the desk, and one of brass for whatever is switched on or in the hand.
public struct GodTheme: Sendable { public var ground, surface, raised, line, ink, soft, brass: Color
    public init(ground: Color, surface: Color, raised: Color, line: Color, ink: Color, soft: Color, brass: Color) { (self.ground, self.surface, self.raised, self.line, self.ink, self.soft, self.brass) = (ground, surface, raised, line, ink, soft, brass) } }
extension EnvironmentValues { @Entry var god = GodTheme(ground: .black, surface: .black, raised: .gray, line: .gray, ink: .white, soft: .gray, brass: .yellow) }
extension Color { init(rgb: UInt32) { self.init(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255) } }
extension Font { static let small = Font.system(size: 11), plain = Font.system(size: 13), head = Font.system(size: 15, weight: .semibold) }

/// Pictures made of numbers, each made once.
@MainActor enum Pictures {
    private static var icons: [[String]: CGImage] = [:], figures: [String: CGImage] = [:]
    /// Rows of 0xAARRGGBB.
    static func image(_ p: [UInt32], _ w: Int) -> CGImage? { guard w > 0, !p.isEmpty, p.count % w == 0 else { return nil }
        let data = p.withUnsafeBytes { Data($0) } as CFData, info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGDataProvider(data: data).flatMap { CGImage(width: w, height: p.count / w, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent) } }
    static func icon(_ rows: [String]) -> CGImage? { if let i = icons[rows] { return i }; let w = rows.map(\.count).max() ?? 0; guard w > 0 else { return nil }
        let p = rows.flatMap { r in let c = r.map { Icon.palette[$0].map { $0 == 0 ? 0 : $0 | 0xFF00_0000 } ?? 0 }; return c + .init(repeating: 0, count: w - c.count) }; let i = image(p, w); icons[rows] = i; return i }
    /// The city's own figures, which the app knows.
    static var models: [ModelID: [Box]] = boxes(Figures.models), costumes: [UInt8: CrowdCostume] = first(Figures.costumes)
    static func boxes(_ c: [SceneChange]) -> [ModelID: [Box]] { var all: [ModelID: [Box]] = [:]; for case let .define(id, b) in c { all[id] = b }; return all }
    static func first(_ c: [CrowdCostume]) -> [UInt8: CrowdCostume] { Dictionary(c.filter { $0.posture == 0 }.map { ($0.kind, $0) }, uniquingKeysWith: { a, _ in a }) }
    static func figure(_ k: BodyKind, look: UInt16 = 0, frame: Int = 0) -> CGImage? {
        guard let c = costumes[k.rawValue], !c.frames.isEmpty else { return nil }; let build = c.frames[Int(look >> 8) % c.frames.count]; guard !build.isEmpty else { return nil }
        let id = build[frame % build.count], key = "\(id).\(look & 255)"; if let i = figures[key] { return i }
        guard let b = models[id] else { return nil }; let cloth = c.cloth.isEmpty ? SIMD2<UInt32>(0x6E7F99, 0x3E4657) : c.cloth[Int(look & 255) % c.cloth.count]
        let i = raster(b, cloth); figures[key] = i; return i }
    static func frames(_ k: BodyKind, look: UInt16 = 0) -> Int { costumes[k.rawValue].flatMap { $0.frames.isEmpty ? nil : $0.frames[Int(look >> 8) % $0.frames.count].count } ?? 0 }
    /// Small cubes seen as the city is seen, from the side of large x and y: four dots wide, two for the top and two for each side.
    static func raster(_ boxes: [Box], _ cloth: SIMD2<UInt32>) -> CGImage? {
        guard var low = boxes.first?.low, var high = boxes.first?.high else { return nil }; for b in boxes { low = pointwiseMin(low, b.low); high = pointwiseMax(high, b.high) }
        let size = high - low, step = max(1, (size.max() / 44).rounded(.up)); let n = SIMD3<Int>((size / step).rounded(.up)) &+ 1; var cells = [UInt32](repeating: 0, count: n.x * n.y * n.z)
        func at(_ x: Int, _ y: Int, _ z: Int) -> UInt32 { x < n.x && y < n.y && z < n.z ? cells[(z * n.y + y) * n.x + x] : 0 }
        for b in boxes { let a = SIMD3<Int>(((b.low - low) / step).rounded(.toNearestOrAwayFromZero)), e = SIMD3<Int>(((b.high - low) / step).rounded(.toNearestOrAwayFromZero)); let c = (b.color == CrowdCostume.coat ? cloth.x : b.color == CrowdCostume.trousers ? cloth.y : b.color) | 0xFF00_0000
            for z in a.z..<max(a.z + 1, e.z) { for y in a.y..<max(a.y + 1, e.y) { for x in a.x..<max(a.x + 1, e.x) where x < n.x && y < n.y && z < n.z { cells[(z * n.y + y) * n.x + x] = c } } } }
        let w = (n.x + n.y) * 2 + 2, h = n.x + n.y + n.z * 2 + 2; var out = [UInt32](repeating: 0, count: w * h)
        func shade(_ c: UInt32, _ k: UInt32) -> UInt32 { let r = min(255, (c >> 16 & 255) * k / 100), g = min(255, (c >> 8 & 255) * k / 100), b = min(255, (c & 255) * k / 100); return 0xFF00_0000 | r << 16 | g << 8 | b }
        for z in 0..<n.z { for y in 0..<n.y { for x in 0..<n.x { let c = at(x, y, z); guard c != 0 else { continue }; let isTop = at(x, y, z + 1) == 0, isLeft = at(x, y + 1, z) == 0, isRight = at(x + 1, y, z) == 0; guard isTop || isLeft || isRight else { continue }
            let px = (x - y + n.y) * 2, py = x + y + (n.z - z) * 2 - 2; func put(_ x0: Int, _ y0: Int, _ v: UInt32) { for j in 0..<2 { for i in 0..<2 { let u = px + x0 + i, t = py + y0 + j; if u >= 0, u < w, t >= 0, t < h { out[t * w + u] = v } } } }
            if isTop { let v = shade(c, 112); put(0, 0, v); put(2, 0, v) }; if isLeft { put(0, 2, shade(c, 86)) }; if isRight { put(2, 2, shade(c, 68)) } } } }
        // Cut to what is there.
        var x0 = w, x1 = 0, y0 = h, y1 = 0; for y in 0..<h { for x in 0..<w where out[y * w + x] != 0 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }; guard x1 >= x0 else { return nil }
        return image(out, w)?.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) }
}
/// Pictures of the city's own beings, for the panel to show.
@MainActor public func lendFigures(_ models: [SceneChange], _ costumes: [CrowdCostume]) { Pictures.models.merge(Pictures.boxes(models)) { a, _ in a }; Pictures.costumes.merge(Pictures.first(costumes)) { a, _ in a } }

struct PixelIcon: View { var rows: [String], size: CGFloat = 24
    var body: some View { if let i = Pictures.icon(rows) { Image(decorative: i, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size) } } }
struct FigureView: View { var kind: BodyKind, look: UInt16 = 0, size: CGFloat = 32, isWalking = false
    var body: some View { let n = Pictures.frames(kind, look: look); if isWalking, n > 1 { TimelineView(.periodic(from: .now, by: 0.14)) { t in still(Int(t.date.timeIntervalSinceReferenceDate / 0.14) % n) } } else { still(0) } }
    @ViewBuilder private func still(_ f: Int) -> some View { if let i = Pictures.figure(kind, look: look, frame: f) { Image(decorative: i, scale: 1).interpolation(.high).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size) } } }
extension Power {
    var takesAmount: Bool { id.hasPrefix("hand.spawn.") || ["hand.made", "hand.kept", "hand.unpack"].contains(id) }
}
struct PowerPicture: View { let power: Power, size: CGFloat, isWalking: Bool
    init(_ p: Power, size: CGFloat = 26, isWalking: Bool = false) { (power, self.size, self.isWalking) = (p, size, isWalking) }
    // A plot of a dog is not the dog one can bring to life. Some giants also
    // share an ordinary creature's costume; give each its own still portrait.
    var kind: BodyKind? {
        let prefix = "hand.spawn."
        guard power.id.hasPrefix(prefix), let kind = Lore.species[String(power.id.dropFirst(prefix.count))]?.kind,
              Pictures.costumes[kind.rawValue] != nil else { return nil }
        switch kind {
        case .wyrm, .courtier, .tidespawn: return isWalking ? kind : nil
        default: return kind
        } }
    private var look: UInt16 { switch power.id {
        case "hand.spawn.greatWyrm": 2
        case "hand.spawn.deepOne", "hand.spawn.yellowKing": 1
        default: 0 } }
    var rows: [String] { PowerArt.art[power.id] ?? (power.icon.isEmpty ? Art.tab(power.tab) : power.icon) }
    var body: some View {
        if let kind { FigureView(kind: kind, look: look, size: size + 6, isWalking: isWalking) }
        else { PixelIcon(rows: rows, size: size) } } }
struct Monogram: View { let name: String, size: CGFloat; @Environment(\.god) private var god
    var body: some View { let n = name.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }, tones: [UInt32] = [0x9A6A43, 0x4E9A45, 0x3E7BD1, 0xA35BC9, 0xD1493F, 0x2C6140, 0xE88A3A]
        Text(name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(.white).frame(width: size, height: size).background(Color(rgb: tones[Int(n) % tones.count]), in: .rect(cornerRadius: 4)) } }

struct BannerView: View { let banner: Banner, size: CGFloat; init(_ b: Banner, size: CGFloat = 28) { (banner, self.size) = (b, size) }
    static let badges: [[String]] = [[], ["..ww..", ".wwww.", "wwwwww", "wwwwww", ".wwww.", "..ww.."], ["..w...", ".www..", "wwwww.", ".www..", ".w.w..", "......"], ["w.w.w.", "wwwww.", "wwwww.", "wwwww.", "......", "......"], [".ww.ww", "wwwwww", "wwwwww", ".wwww.", "..ww..", "......"], ["...w..", "..ww..", ".wwww.", "..ww..", ".ww...", ".w...."], ["..ww..", "..ww..", "wwwwww", "wwwwww", "..ww..", "..ww.."], [".wwww.", "ww..ww", "w....w", "w....w", "ww..ww", ".wwww."], ["..ww..", ".wwww.", "ww..ww", "wwwwww", "w.ww.w", "w.ww.w"], ["..w...", ".www..", "wwwww.", "..w...", "..w...", ".www.."], [".wwww.", "w.ww.w", "wwwwww", ".wwww.", ".w..w.", "......"], ["...ww.", "..www.", ".ww...", "ww....", ".www..", "..www."]]
    /// The first or the second colour, on a cloth of 12 by 14 dots.
    static func isSecond(_ p: Int, _ x: Int, _ y: Int) -> Bool { switch p % 14 { case 1: x < 6; case 2: y < 7; case 3: (4...7).contains(x); case 4: (5...8).contains(y); case 5: x == 5 || x == 6 || y == 5 || y == 6; case 6: abs(x * 14 - y * 12) < 16 || abs((11 - x) * 14 - y * 12) < 16; case 7: (x < 6) != (y < 7); case 8: x + y < 12; case 9: x / 2 % 2 == 0; case 10: y / 2 % 2 == 0; case 11: (x / 3 + y / 3) % 2 == 0; case 12: x < 1 || x > 10 || y < 1 || y > 12; case 13: y > 6 && abs(x * 2 - 11) < (y - 6) * 2; default: false } }
    var body: some View { Canvas { c, s in let k = s.width / 12
            for y in 0..<14 { for x in 0..<12 where y < 11 || y == 11 && x != 5 && x != 6 || y == 12 && (x < 4 || x > 7) || y == 13 && (x < 2 || x > 9) { c.fill(Path(CGRect(x: CGFloat(x) * k, y: CGFloat(y) * k, width: k + 0.3, height: k + 0.3)), with: .color(Color(rgb: Self.isSecond(banner.pattern, x, y) ? banner.second : banner.colour))) } }
            let b = Self.badges[banner.badge % Self.badges.count]; for (y, r) in b.enumerated() { for (x, d) in r.enumerated() where d == "w" { let r = CGRect(x: CGFloat(x + 3) * k, y: CGFloat(y + 3) * k, width: k + 0.3, height: k + 0.3); c.fill(Path(r.offsetBy(dx: k / 2, dy: k / 2)), with: .color(.black.opacity(0.3))); c.fill(Path(r), with: .color(Color(rgb: banner.pattern % 14 == 0 ? banner.second : 0xF4F1E6))) } }
        }.frame(width: size, height: size * 14 / 12).accessibilityHidden(true) } }

/// Pictures for the drawers and the rooms of the desk itself.
enum Art {
    static func tab(_ t: PowerTab) -> [String] { switch t {
        case .land: ["........", "...w....", "..ggg...", ".ggGgg.g", "ggGGgggG", "eeeeeeee", "nnnnnnnn", "NNNNNNNN"]
        case .nature: ["..eee...", ".elleee.", "elleeeE.", "eeeeeEE.", ".eeEEE..", "...nN...", "...nN...", "..nnNN.."]
        case .life: ["......kk", ".....noo", "k....nnk", ".nnnnnn.", ".nnnnnN.", ".nNNNnN.", ".n.N.n.N", ".k.k.k.k"]
        case .peoples: ["..NNN...", "..sss.r.", "..sks.rr", ".bbbb.rw", "sbbbbs.g", "..bBb..g", "..G.G..g", "..k.k..."]
        case .ruin: [".....oy.", "....o...", "..kkk...", ".kGGkkk.", ".kGkkkk.", ".kkkkkk.", ".kkkkkk.", "..kkkk.."]
        case .gifts: ["..r..r..", ".r.rr.r.", "rrryyrrr", "rrryyrrr", "........", "oooyyooo", "oooyyooo", "oooyyooo"]
        case .world: ["..bbbb..", ".beebbb.", "beeebbbb", "beeebbeb", "bbebbeeb", "bbbbbeeb", ".bbbbeb.", "..bbbb.."]
        case .chosen: ["yy....yy", "y......y", "...ss...", "...ss...", "..bbbb..", "..bbbb..", "y..GG..y", "yy....yy"] } }
    static func room(_ r: GodSession.Room) -> [String] { switch r {
        case .list: ["wwwwwwww", "wrwggggw", "wwwwwwww", "wbwggggw", "wwwwwwww", "wewggggw", "wwwwwwww", "........"]
        case .chronicle: [".RRRRRR.", "RwwwwwwR", "RwggggwR", "RwwwwwwR", "RwgggwwR", "RwwwwwwR", "RRRRRRRR", ".RRRRRR."]
        case .graphs: ["g......r", "g.....rr", "g..r.rr.", "g.rrrr.b", "grr..bbb", "gbbbbb..", "gggggggg", "........"]
        case .laws: ["GGGGGGGG", "GyGgGyGG", "GyGgGyGG", "GGGGGGGG", "GgGyGgGG", "GgGyGgGG", "GGGGGGGG", ".k....k."]
        case .ages: ["..nnnn..", ".nwwkwn.", "nwwwkwwn", "nwwwkwwn", "nwwwkkkn", "nwwwwwwn", ".nwwwwn.", "..nnnn.."]
        case .shelf: ["..cccc..", ".cwccwc.", "cccwcccc", "cwceeccc", "cceeeewc", ".eeeeee.", ".nnnnnn.", "nnnnnnnn"]
        case .maker: ["......yy", "..y..yny", ".yyy.nn.", "..y.nn..", "...nn...", "..nn....", ".nn...y.", "nn......"]
        case .hatch: ["gggggggg", "gkggggkg", "ggGGGGgg", "ggGyyGgg", "ggGyyGgg", "ggGGGGgg", "gkggggkg", "gggggggg"]
        case .keys: ["........", "gggggggg", "gwgwgwgg", "gggggggg", "ggwgwgwg", "gggggggg", "ggwwwwgg", "gggggggg"]
        case .page, .basket, .start: [] } }
}
