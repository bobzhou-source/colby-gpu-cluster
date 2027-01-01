import GodWorld
import SwiftUI
import VoxelEngine
import WorldSim

extension Color { init(rgb: UInt32) { self.init(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255) } }

/// Pictures made of numbers, each made once.
@MainActor enum Pictures {
    private struct FigureKey: Hashable { let model: ModelID, cloth: SIMD2<UInt32>, metal: UInt32 }
    private static var icons: [[String]: CGImage] = [:], figures: [FigureKey: CGImage] = [:]
    /// Rows of 0xAARRGGBB.
    static func image(_ p: [UInt32], _ w: Int) -> CGImage? { guard w > 0, !p.isEmpty, p.count % w == 0 else { return nil }
        let data = p.withUnsafeBytes { Data($0) } as CFData, info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGDataProvider(data: data).flatMap { CGImage(width: w, height: p.count / w, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent) } }
    static func icon(_ rows: [String]) -> CGImage? { if let i = icons[rows] { return i }; let w = rows.map(\.count).max() ?? 0; guard w > 0 else { return nil }
        let palette = w == 24 ? PowerArt.palette : Icon.palette
        let p = rows.flatMap { r in let c = r.map { palette[$0].map { $0 == 0 ? 0 : $0 | 0xFF00_0000 } ?? 0 }; return c + .init(repeating: 0, count: w - c.count) }; let i = image(p, w); icons[rows] = i; return i }
    static var placeArt: (any PlaceArt)?
    static var giant: ((String) -> [Box]?)?
    static var runnerPose: CrowdCostume?
    static var portraits: [String: CGImage] = [:]
    static var withoutPortrait: Set<String> = []
    static func portrait(_ id: String) -> CGImage? {
        if let image = portraits[id] { return image }
        if withoutPortrait.contains(id) { return nil }
        let boxes: [Box]?
        if id.hasPrefix("hand.spawn.") {
            let species = String(id.dropFirst("hand.spawn.".count))
            if Lore.species[species]?.kind == .runner, let pose = runnerPose,
               let image = figure(pose, look: 0, frame: 0) {
                portraits[id] = image
                return image
            }
            boxes = giant?(species)
        } else {
            boxes = PowerModels.boxes(for: id, art: placeArt)
        }
        guard let boxes, let image = raster(boxes, [0x6E7F99, 0x3E4657]) else {
            withoutPortrait.insert(id)
            return nil
        }
        portraits[id] = image
        return image
    }
    /// The city's own figures, which the app knows.
    static var models: [ModelID: [Box]] = boxes(Figures.models), costumes: [UInt8: CrowdCostume] = portraitCostumes(Figures.costumes)
    static func boxes(_ c: [SceneChange]) -> [ModelID: [Box]] { var all: [ModelID: [Box]] = [:]; for case let .define(id, b) in c { all[id] = b }; return all }
    /// Use the model's open pose when the resting one hides its wings or mouth.
    static func portraitCostumes(_ costumes: [CrowdCostume]) -> [UInt8: CrowdCostume] {
        var result: [UInt8: CrowdCostume] = [:]
        for c in costumes {
            let pose: Posture = switch BodyKind(rawValue: c.kind) {
            case .bat, .crow: .walking
            case .mimic, .marshmaw, .mothman: .striking
            default: .standing
            }
            if c.posture == pose.rawValue, result[c.kind] == nil { result[c.kind] = c }
        }
        return result
    }
    // In the world a grown butterfly is a single two-texel flash. At portrait
    // scale show its wings open towards the camera, dyed with that same coat.
    private static let butterfly: [Box] = {
        let ink = CrowdCostume.trousers, wing = CrowdCostume.coat, spot: UInt32 = 0xFFF3DB
        var boxes: [Box] = []
        func block(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ h: Float, _ colour: UInt32) {
            boxes.append(Box(low: [x, y, z], high: [x + w, y + w, z + h], color: colour, material: .matte))
        }
        func pair(_ span: Float, _ z: Float, _ w: Float, _ h: Float, _ colour: UInt32, _ depth: Float = 0) {
            let x = depth + span, y = depth - span - w
            block(x, y, z, w, h, colour); block(y, x, z, w, h, colour)
        }
        pair(0, 11, 1, 4, ink, 1); pair(1, 14, 1, 3, ink, 1); pair(2, 16, 1, 2, 0xFFCEA0, 1)
        pair(0, 3, 2, 9, ink); pair(1, 1, 3, 7, ink); pair(4, 3, 1, 4, ink)
        pair(1, 8, 2, 6, ink); pair(3, 8, 2, 8, ink); pair(5, 10, 1, 6, ink)
        pair(0, 7, 2, 4, wing, 1); pair(2, 8, 2, 6, wing, 1); pair(4, 10, 1, 5, wing, 1)
        pair(1, 3, 2, 4, wing, 1); pair(3, 3, 1, 3, wing, 1)
        pair(2, 5, 1, 1, spot, 2); pair(4, 13, 1, 1, spot, 2); pair(5, 14, 1, 1, spot, 1)
        block(1, 1, 2, 2, 10, ink); block(1, 1, 10, 3, 3, ink)
        pair(0, 12, 1, 1, spot, 3); block(2, 2, 4, 1, 5, 0x735448)
        return boxes
    }()
    static func colour(_ key: UInt32, cloth: SIMD2<UInt32>, metal: UInt32) -> UInt32 {
        switch key {
        case CrowdCostume.coat: cloth.x
        case CrowdCostume.trousers: cloth.y
        case CrowdCostume.metal, CrowdCostume.plate, CrowdCostume.helm: CrowdCostume.forged(key, metal)
        default: key
        }
    }
    static func figure(_ k: BodyKind, look: UInt16 = 0, frame: Int = 0, coat: UInt32 = 0, metal: UInt32 = 0) -> CGImage? {
        guard let c = costumes[k.rawValue] else { return nil }
        return figure(c, look: look, frame: frame, coat: coat, metal: metal)
    }
    private static func figure(_ c: CrowdCostume, look: UInt16, frame: Int, coat: UInt32 = 0, metal: UInt32 = 0) -> CGImage? {
        guard !c.frames.isEmpty else { return nil }; let build = c.frames[Int(look >> 8) % c.frames.count]; guard !build.isEmpty else { return nil }
        // On the level beat the crow's pinions meet the rest of its wings.
        let beat = c.kind == BodyKind.crow.rawValue ? frame + 1 : frame
        let id = build[beat % build.count]
        var cloth = c.cloth.isEmpty ? SIMD2<UInt32>(0x6E7F99, 0x3E4657) : c.cloth[Int(look & 255) % c.cloth.count]
        if coat != 0 { cloth.x = coat & 0xffffff }
        let key = FigureKey(model: id, cloth: cloth, metal: metal)
        if let i = figures[key] { return i }
        if models[id] == nil, let k = BodyKind(rawValue: c.kind) {
            models.merge(boxes(Ghost.clothes(k, look: look))) { a, _ in a }
        }
        guard let b = models[id] else { return nil }
        let isFlash = c.kind == BodyKind.butterfly.rawValue && b.count == 1
        let i = raster(isFlash ? butterfly : b, cloth, metal: metal)
        figures[key] = i
        return i
    }
    static func frames(_ k: BodyKind, look: UInt16 = 0) -> Int { costumes[k.rawValue].flatMap { $0.frames.isEmpty ? nil : $0.frames[Int(look >> 8) % $0.frames.count].count } ?? 0 }
    /// Small cubes seen as the city is seen, from the side of large x and y: four dots wide, two for the top and two for each side.
    static func raster(_ boxes: [Box], _ cloth: SIMD2<UInt32>, metal: UInt32 = 0) -> CGImage? {
        guard var low = boxes.first?.low, var high = boxes.first?.high else { return nil }; for b in boxes { low = pointwiseMin(low, b.low); high = pointwiseMax(high, b.high) }
        let size = high - low, step = max(1, (size.max() / 44).rounded(.up)); let n = SIMD3<Int>((size / step).rounded(.up)) &+ 1; var cells = [UInt32](repeating: 0, count: n.x * n.y * n.z)
        func at(_ x: Int, _ y: Int, _ z: Int) -> UInt32 { x < n.x && y < n.y && z < n.z ? cells[(z * n.y + y) * n.x + x] : 0 }
        for b in boxes { let a = SIMD3<Int>(((b.low - low) / step).rounded(.toNearestOrAwayFromZero)), e = SIMD3<Int>(((b.high - low) / step).rounded(.toNearestOrAwayFromZero)); let c = colour(b.color, cloth: cloth, metal: metal) | 0xFF00_0000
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
@MainActor public func lendFigures(_ models: [SceneChange], _ costumes: [CrowdCostume]) {
    for c in costumes { Silhouette.poses[UInt16(c.kind) << 8 | UInt16(c.posture)] = c }
    Pictures.models.merge(Pictures.boxes(models)) { _, city in city }
    Pictures.costumes.merge(Pictures.portraitCostumes(costumes)) { _, city in city }
    // The runner shares its standing pose with the slow zombie.
    Pictures.runnerPose = costumes.first { $0.kind == BodyKind.runner.rawValue && $0.posture == Posture.running.rawValue }
    Pictures.withoutPortrait.removeAll()
}

@MainActor public func lendPowerPlaces(_ art: any PlaceArt) {
    Pictures.placeArt = art
    Pictures.portraits.removeAll()
    Pictures.withoutPortrait.removeAll()
}

/// Spawn poses only the app can draw, including rigged giants and the heavy's elevated aim.
@MainActor public func lendPowerModels(_ model: @escaping (String) -> [Box]?) {
    Pictures.giant = model
    Pictures.portraits.removeAll()
    Pictures.withoutPortrait.removeAll()
}

struct PixelIcon: View { var rows: [String], size: CGFloat = 24
    @Environment(\.displayScale) private var scale
    var body: some View { if let i = Pictures.icon(rows) {
        let dots = (size * scale / 24).rounded(.down)
        let side = i.width == 24 && dots >= 1 ? 24 * dots / scale : size
        Image(decorative: i, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fit)
            .frame(width: side, height: side).frame(width: size, height: size)
    } } }
struct FigureView: View { var kind: BodyKind, look: UInt16 = 0, size: CGFloat = 32, isWalking = false
    var coat: UInt32 = 0, metal: UInt32 = 0
    /// A species plate can use the spawn pose, including the two dragons
    /// which have the same body kind but distinct rigs in the book.
    var species: String? = nil
    func image(frame: Int = 0) -> CGImage? {
        if let species, let portrait = Pictures.portrait("hand.spawn." + species) { return portrait }
        return Pictures.figure(kind, look: look, frame: frame, coat: coat, metal: metal)
    }
    var body: some View {
        let n = isWalking ? Pictures.frames(kind, look: look) : 1
        if n > 1 { TimelineView(.periodic(from: .now, by: 0.14)) { t in still(Int(t.date.timeIntervalSinceReferenceDate / 0.14) % n) } }
        else { still(0) }
    }
    @ViewBuilder private func still(_ f: Int) -> some View {
        if let i = image(frame: f) {
            Image(decorative: i, scale: 1).interpolation(.high).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
        } else {
            // City costumes arrive with the renderer. Standalone books and old
            // saved stories still have the illustrated spawn tool for this kind.
            let id = species ?? (kind == .civilian ? "human" : String(describing: kind))
            PixelIcon(rows: PowerArt.art["hand.spawn." + id] ?? Art.tab(.peoples), size: size).frame(width: size, height: size)
        }
    }
}
extension Power {
    var needsHold: Bool { id == "ruin.bigbutton" || id == "gifts.coin" || id == "city.crash" }
    var takesAmount: Bool { id.hasPrefix("hand.spawn.") || ["hand.made", "hand.kept", "hand.unpack"].contains(id) }
}
struct PowerPicture: View { let power: Power, size: CGFloat, isWalking: Bool
    init(_ p: Power, size: CGFloat = 26, isWalking: Bool = false) { (power, self.size, self.isWalking) = (p, size, isWalking) }
    // City events share their subject with a spawn power but act on the live
    // city. Keep the skyline under that model so the two actions stay distinct.
    private var citySubject: String? {
        switch power.id {
        case "city.soldiers": "rifle"
        case "city.zombies": "zombie"
        case "city.golem": "golem"
        case "city.dragon": "wyrm"
        case "city.godzilla": "kaiju"
        case "city.saucer": "saucer"
        case "city.cthulhu": "deepOne"
        case "city.king": "yellowKing"
        default: nil
        }
    }
    var subjectID: String {
        if let citySubject { return "hand.spawn." + citySubject }
        return power.id
    }
    var portrait: CGImage? { Pictures.portrait(subjectID) }
    // A plot of a dog is not a dog. Only spawns and their city counterparts
    // use costumes; giants without the app's rig get a distinct still portrait.
    var kind: BodyKind? {
        let prefix = "hand.spawn.", id = subjectID
        guard id.hasPrefix(prefix), let kind = Lore.species[String(id.dropFirst(prefix.count))]?.kind,
              Pictures.costumes[kind.rawValue] != nil else { return nil }
        switch id {
        case "hand.spawn.greatWyrm", "hand.spawn.yellowKing", "hand.spawn.deepOne":
            return isWalking ? kind : nil
        default: return kind
        }
    }
    private var look: UInt16 { switch power.id {
        case "hand.spawn.greatWyrm": 2
        case "hand.spawn.deepOne", "hand.spawn.yellowKing": 1
        default: 0 } }
    var rows: [String] { PowerArt.art[power.id] ?? (power.icon.isEmpty ? Art.tab(power.tab) : power.icon) }
    var body: some View {
        if let image = portrait {
            model { side in
                Image(decorative: image, scale: 1).interpolation(.high).resizable()
                    .aspectRatio(contentMode: .fit).frame(width: side, height: side)
            }
        } else if let kind {
            model { side in FigureView(kind: kind, look: look, size: side, isWalking: isWalking) }
        } else { PixelIcon(rows: rows, size: size) }
    }
    @ViewBuilder private func model<Content: View>(@ViewBuilder _ content: (CGFloat) -> Content) -> some View {
        if citySubject != nil {
            ZStack {
                content(size * 0.8).offset(y: -size * 0.1)
                PixelIcon(rows: PowerArt.controls["tab.skyline"]!, size: size)
            }
        } else { content(size) }
    }
}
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
    static let search = PowerArt.controls["tab.search"]!
    static func tab(_ t: PowerTab) -> [String] {
        PowerArt.controls["tab.\(String(describing: t))"]!
    }
    static func room(_ r: GodSession.Room) -> [String] {
        PowerArt.controls["room.\(String(describing: r))"] ?? []
    }
}
