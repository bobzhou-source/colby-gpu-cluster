import Foundation
import Metal
import simd

/// What one cell of ground is made of beyond its colour: a pattern drawn per art pixel, what lies on it, and what glows. 16 bytes, read by Ground.metal as they are.
public struct GroundSkin: Sendable, Equatable {
    /// The patterns of Ground.metal, in its order. `none` leaves the city's own ground as it is, ink and all; every other covers the ink.
    public enum Pattern: UInt8, Sendable, CaseIterable { case none, turf, moss, marsh, dune, ember, snow, plates, circuit, facet, candy, night, puff, cables, rings, cracked, flags, cobble, furrow, rock, ooze, molten, reef, soil, planks, ice, tiles, litter, eyes, rot, clover, gravel }
    /// Things that lie over any pattern, each 0...15.
    public enum Layer: Int, Sendable { case blood, char, frost, fire, taint, magic, wet, glow }
    var bits = SIMD4<UInt32>.zero
    public init() {}
    /// `accent` and `second` are the pattern's other two colours, 0xRRGGBB; the first is the cell's paint. For water they are the colour of the shallows and of the deep. `side`: what a cliff here is made of, 0 = earth.
    /// `lush` 0...1: how much of the small things the pattern scatters: blades, petals, sparks. `crisp`: its edge runs straight along the cell, as laid stone does.
    public init(_ pattern: Pattern, accent: UInt32, second: UInt32, side: UInt32 = 0, lush: Float = 0.5, crisp: Bool = false) {
        bits = SIMD4(UInt32(pattern.rawValue) << 24 | accent & 0xFFFFFF, UInt32(max(0, min(255, lush * 255))) << 24 | second & 0xFFFFFF, 0, side & 0xFFFFFF | (crisp ? 1 << 24 : 0)) }
    public subscript(_ l: Layer) -> Int {
        get { Int(bits.z >> UInt32(l.rawValue * 4) & 15) }
        set { let s = UInt32(l.rawValue * 4); bits.z = bits.z & ~(15 << s) | UInt32(max(0, min(15, newValue))) << s } }
    public var pattern: Pattern { Pattern(rawValue: UInt8(bits.x >> 24)) ?? .none }
    /// Which of the eight colours of Ground.metal is spilt here: red, green, black, blue, gold, white, pink, violet.
    public var blood: Int { get { Int(bits.w >> 26 & 7) } set { bits.w = bits.w & ~(7 << 26) | UInt32(max(0, min(7, newValue))) << 26 } }
    /// Fresh and glossy at zero; oxidised and matte at seven.
    public var drying: Int { get { Int(bits.w >> 29) } set { bits.w = (bits.w & 0x1FFF_FFFF) | UInt32(clamping: newValue) << 29 } }
    var isPlain: Bool { bits.x >> 24 == 0 && bits.z == 0 }
}

/// Copies of the ground on the graphics card. A picture still being drawn keeps the copy it began with; the next one gets another with only the changed rows written anew.
final class GroundCopies {
    final class Copy { let surface, paint, skin: MTLBuffer; fileprivate var busy = 0, stale: ClosedRange<Int>?
        fileprivate init(_ s: MTLBuffer, _ p: MTLBuffer, _ k: MTLBuffer) { (surface, paint, skin) = (s, p, k) } }
    private var copies: [Copy] = []; private(set) var now: Copy?; private let device: MTLDevice, lock = NSLock()
    private var hasSkin = false
    init(_ d: MTLDevice) { device = d }
    var bytes: Int { copies.reduce(0) { $0 + $1.surface.length + $1.paint.length + $1.skin.length } }
    func clear() { copies = []; now = nil }
    private func make(_ t: Terrain) -> Copy { let c = Copy(device.buffer(t.surface), device.buffer(t.told), t.skins.isEmpty ? device.buffer([SIMD4<UInt32>.zero]) : device.buffer(t.skins)); copies.append(c); return c }
    /// The copy to draw with. `rows` changed since the last call.
    func take(_ t: Terrain, whole: Bool, rows: ClosedRange<Int>?) -> Copy {
        if whole || now == nil || hasSkin != !t.skins.isEmpty { copies = []; hasSkin = !t.skins.isEmpty; now = make(t); return now! }
        guard let rows else { return now! }
        for c in copies { c.stale = c.stale.map { min($0.lowerBound, rows.lowerBound)...max($0.upperBound, rows.upperBound) } ?? rows }
        guard let c = lock.withLock({ copies.first { $0.busy == 0 } }) else { now = make(t); return now! }
        if let r = c.stale { let a = r.lowerBound * t.columns, n = r.count * t.columns
            func write<T>(_ from: [T], _ to: MTLBuffer) { from.withUnsafeBufferPointer { (to.contents().assumingMemoryBound(to: T.self) + a).update(from: $0.baseAddress! + a, count: n) } }
            write(t.surface, c.surface); write(t.told, c.paint); if !t.skins.isEmpty { write(t.skins, c.skin) }; c.stale = nil }
        now = c; return c }
    func hold(_ c: Copy, until commands: MTLCommandBuffer) { lock.withLock { c.busy += 1 }; commands.addCompletedHandler { [lock] _ in lock.withLock { c.busy -= 1 } } }
}
