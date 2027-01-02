import Foundation
import Metal
import simd

/// Colour laid over the land in whole world units: whose it is, what it is like, where the brush would touch it. It covers ground, not what stands on it.
public struct GroundVeil: Sendable, Equatable {
    public var origin: SIMD2<Float>, width: Int
    /// Row-major from `origin`, 0xRRGGBB; 0 is outside the layer and goes quiet.
    public var zones: [UInt32]
    /// How much of the ground the colours hide, 0...1. Borders between two zones stay crisp at any strength.
    public var strength: Float
    /// A continuous scale (temperature, population) has no internal frontiers.
    public var continuous = false
    /// Indices into the same grid; a breathing line runs round them.
    public var brush: Set<Int> = []
    public var brushColour: UInt32 = 0xFFF4C8
    public init(origin: SIMD2<Float>, width: Int, zones: [UInt32], strength: Float = 0.42, brush: Set<Int> = [], brushColour: UInt32 = 0xFFF4C8) {
        (self.origin, self.width, self.zones, self.strength, self.brush, self.brushColour) = (origin, width, zones, strength, brush, brushColour) }
}

/// The cells of ground that burn, bubble, sparkle or glow, one entry for each world unit of land. Only patches change it.
final class Embers {
    /// Mirrors FxEmber in VolumesGround.metal: middle in world texels and strength 0...1 | what it does, its colour, a number of its own.
    struct Ember { var at: SIMD4<Float>, what: SIMD4<UInt32> }
    private var places: [Int: Ember] = [:], sorted: [Ember]? = []
    func clear() { places = [:]; sorted = [] }
    /// Back to front.
    var list: [Ember] { if let s = sorted { return s }; let s = places.sorted { ($0.value.at.x + $0.value.at.y, $0.key) < ($1.value.at.x + $1.value.at.y, $1.key) }.map(\.value); sorted = s; return s }
    func note(_ t: Terrain, _ low: SIMD2<Int32>, _ size: SIMD2<Int32>) { guard !t.skins.isEmpty, size.x > 0, size.y > 0 else { return }; let side = max(1, Int((texels / t.cell).rounded()))
        for y in Int(low.y) / side...(Int(low.y + size.y) - 1) / side { for x in Int(low.x) / side...(Int(low.x + size.x) - 1) / side { let k = y * side * t.columns + x * side; guard k < t.skins.count, x * side < t.columns else { continue }
            if let (kind, force, colour) = Self.life(t.skins[k]) { let g = t.surface[k], wide = Float(side) * t.cell, m = t.origin + SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5) * wide, own = UInt32(truncatingIfNeeded: k) &* 0x9E3779B1
                places[k] = Ember(at: SIMD4<Float>(m.x, m.y, max(g.x, g.y), force), what: SIMD4<UInt32>(kind, colour, own, 0)); sorted = nil }
            else if places.removeValue(forKey: k) != nil { sorted = nil } } } }
    /// What moves over ground like this. The strongest thing wins, so a tile never costs more than one.
    private static func life(_ s: SIMD4<UInt32>) -> (UInt32, Float, UInt32)? { let lush = Float(s.y >> 24) / 255, second = s.y & 0xFFFFFF; func layer(_ l: GroundSkin.Layer) -> Float { Float(s.z >> UInt32(l.rawValue * 4) & 15) / 15 }
        let fire = layer(.fire), magic = layer(.magic); if fire > 0 { return (1, fire, 0xFF8A2A) }; if magic > 0 { return (2, magic, 0xFFE9FF) }
        guard layer(.frost) < 0.5 else { return nil }
        switch GroundSkin.Pattern(rawValue: UInt8(s.x >> 24)) ?? .none {
        case .molten: return (3, 0.4 + 0.6 * lush, second)
        case .ember: return (4, lush, second)
        case .ooze: return (5, lush, s.x & 0xFFFFFF)
        case .night: return (6, lush, second)
        case .rings: return (7, lush, second)
        case .rot: return (8, lush, second)
        case .circuit: return (9, lush, second)
        default: return nil } }
}

/// The shade of clouds, then the veil, both over the ground and under the people.
final class GroundPass: EnginePass {
    /// Mirrors FxVeil in VolumesGround.metal.
    private struct Veil { var place: SIMD4<Float>, size: SIMD4<UInt32>, brush: SIMD4<Float> }
    private struct Shade { var box: SIMD4<Float>, run: SIMD4<UInt32>, body: SIMD4<Float> }
    var veil: GroundVeil? { didSet { if veil != oldValue { zones = nil } } }
    var zoom: Float = 1
    var isMoving: Bool { veil.map { !$0.brush.isEmpty } ?? false }
    private let device: MTLDevice, cover: MTLRenderPipelineState, shade: MTLRenderPipelineState
    private var zones: MTLBuffer?
    private(set) var clouds: [Plume] = []
    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws { self.device = device
        cover = try EffectPipes.over(device, library, format, "fxVeilVertex", "fxVeilFragment"); shade = try EffectPipes.over(device, library, format, "fxShadeVertex", "fxShadeFragment") }
    /// Clouds where they are now.
    func look(_ plumes: [Plume]) {
        clouds = plumes.filter { $0.kind == .cloud && $0.strength > 0.02 && ($0.style == .classic || $0.age < 1 && $0.radius.x > 0) }
    }
    /// The round lumps a cloud is made of, around its middle, in its own widths: x, y, z, radius. The same for its picture and its shadow.
    static func lumps(_ id: UInt64) -> [SIMD4<Float>] { let n = 9 + Int(id % 4); return (0..<n).map { i in let a = Float(i) * 2.39996 + Float(id % 89) * 0.7, r = i == 0 ? 0 : 0.28 + 0.62 * Float(i) / Float(n), big = i == 0 ? 0.5 : 0.42 - 0.2 * Float(i) / Float(n)
        return SIMD4(cos(a) * r, sin(a) * r * 0.62, big * 0.55 + (i == 0 ? 0.16 : 0), big) } }
    func overPicture(_ c: PassContext, _ e: MTLRenderCommandEncoder) {
        if !clouds.isEmpty { var quads: [Shade] = [], lumps: [SIMD4<Float>] = []; let ray = c.frame.sunRay, lean = ray.w > 0 ? SIMD2(ray.x, ray.y) : .zero, deep = Float(0.34) * (ray.w > 0 ? 1 : 0.6) * (1 - 0.5 * c.sky.night) * (1 - 0.5 * c.sky.overcast)
            for (index, p) in clouds.enumerated() { let from = lumps.count, wide = p.radius.x
                if VolumesPass.flowing(p) {
                    lumps.append(WeatherBank.shadow(p))
                    WeatherBank.each(p) { c in lumps.append(SIMD4(c.x, c.y, 1 / (c.z * c.z), 0)) }
                    let run = SIMD4(UInt32(from), UInt32(lumps.count - from), 1, 0)
                    let a = VolumesPass.project(p.base), pad = wide * 10 + 1
                    let box = SIMD4(a.x - pad, a.y - pad, a.x + pad, a.y + pad + 5.5 * (p.base.z + 4))
                    let ink = (0.34 - 0.12 * c.sky.night) * min(1, p.strength)
                    quads.append(Shade(box: box, run: run, body: SIMD4(0, 0, p.base.z * texels, ink)))
                    continue
                }
                guard index < 64 else { continue }
                for l in Self.lumps(p.id) { lumps.append(SIMD4(p.base.x + l.x * wide, p.base.y + l.y * wide, l.w * wide, 0) * texels) }
                var box = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity); for z in [Float(-1), 4] { let m = p.base.xy - lean * (p.base.z - z), r = wide * 1.2; for q in [SIMD2<Float>(-r, -r), SIMD2<Float>(r, -r), SIMD2<Float>(-r, r), SIMD2<Float>(r, r)] { let s = VolumesPass.project(SIMD3(m + q, z)); box = SIMD4(min(box.x, s.x), min(box.y, s.y), max(box.z, s.x), max(box.w, s.y)) } }
                let run = SIMD4(UInt32(from), UInt32(lumps.count - from), 0, VolumesPass.seed(p))
                quads.append(Shade(box: box, run: run, body: SIMD4<Float>(lean.x, lean.y, p.base.z * texels, deep * min(1, p.strength)))) }
            let a = device.buffer(quads), b = device.buffer(lumps); EffectPipes.bind(c, e); e.setRenderPipelineState(shade); e.setVertexBuffer(a, offset: 0, index: 6); e.setFragmentBuffer(a, offset: 0, index: 6); e.setFragmentBuffer(b, offset: 0, index: 7); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quads.count) }
        guard let v = veil, v.width > 0, !v.zones.isEmpty else { return }
        if zones == nil { var words = v.zones.map { $0 & 0xFFFFFF == 0 ? 0 : $0 & 0xFFFFFF | 1 << 24 }; for k in v.brush where words.indices.contains(k) { words[k] |= 1 << 25 }; zones = device.buffer(words) }
        var k = Veil(place: SIMD4<Float>(v.origin.x, v.origin.y, v.strength, 1 / zoom), size: SIMD4(UInt32(v.width), UInt32(v.zones.count / v.width), v.brush.isEmpty ? 0 : 1, v.continuous ? 1 : 0), brush: SIMD4(Float(v.brushColour >> 16 & 255), Float(v.brushColour >> 8 & 255), Float(v.brushColour & 255), 255) / 255)
        EffectPipes.bind(c, e); e.setRenderPipelineState(cover); e.setFragmentBytes(&k, length: MemoryLayout<Veil>.stride, index: 6); e.setFragmentBuffer(zones, offset: 0, index: 7); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
}

/// Flames, sparks, bubbles, fireflies: small things over the ground, worked out from the clock on the graphics card.
final class EmberPass: EnginePass {
    private let device: MTLDevice, pipe: MTLRenderPipelineState, embers: Embers; private var shown = 0
    var isMoving: Bool { shown > 0 }
    init(device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat, embers: Embers) throws { (self.device, self.embers) = (device, embers); pipe = try EffectPipes.over(device, library, format, "fxEmberVertex", "fxEmberFragment") }
    func overPicture(_ c: PassContext, _ e: MTLRenderCommandEncoder) { shown = 0; let all = embers.list; guard !all.isEmpty else { return }
        let pixel = c.frame.cam.z * Float(max(1, c.frame.origin.z)), low = SIMD2(c.frame.cam.x, c.frame.cam.y) + SIMD2(Float(c.frame.origin.x), Float(c.frame.origin.y)) * c.frame.cam.z - 7, high = low + SIMD2(Float(c.viewport.x), Float(c.viewport.y)) * pixel + SIMD2(14, 21), tiny = pixel > 1.6
        let list = all.filter { let p = VolumesPass.project($0.at.xyz / texels); return p.x > low.x && p.x < high.x && p.y > low.y && p.y < high.y && (!tiny || $0.what.x <= 3) }; guard !list.isEmpty else { return }; shown = list.count
        let b = device.buffer(list); EffectPipes.bind(c, e); e.setRenderPipelineState(pipe); e.setVertexBuffer(b, offset: 0, index: 6); e.setFragmentBuffer(b, offset: 0, index: 6); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: list.count) }
}
