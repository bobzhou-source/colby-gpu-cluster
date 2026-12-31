import Foundation
#if canImport(VoxelEngine)
import VoxelEngine
#endif

/// Feed's changes as a file, step by step. A throwaway format: plain memory of plain values, so both sides must be built from the same engine source.
struct Recording {
    var data = Data(), at = 0

    private mutating func put<T>(_ v: T) { withUnsafeBytes(of: v) { data.append(contentsOf: $0) }; let pad = (MemoryLayout<T>.stride - MemoryLayout<T>.size) % MemoryLayout<T>.stride; if pad > 0 { data.append(Data(count: pad)) } }
    private mutating func text(_ s: String) { let b = Array(s.utf8); put(b.count); data.append(contentsOf: b); let pad = (8 - data.count % 8) % 8; if pad > 0 { data.append(Data(count: pad)) } }
    private mutating func many<T>(_ a: [T]) { put(a.count); for v in a { put(v) } }
    mutating func write(_ time: Double, _ list: [SceneChange]) { put(time); put(list.count); for c in list { switch c {
        case let .define(id, b): put(UInt8(0)); text(id); many(b)
        case let .put(id, i): put(UInt8(1)); put(id); text(i.model); put(i.position); put(i.yaw); put(i.scale); put(i.tilt); put(i.opacity); put(i.snow); put(i.castsShadow); put(i.solid); put(i.flat); put(i.outline); put(i.glow); many(i.lit); put(i.tag)
        case let .move(id, p, yaw, d): put(UInt8(2)); put(id); put(p); put(yaw); put(d)
        case let .remove(id): put(UInt8(3)); put(id)
        case let .edit(id, e): put(UInt8(4)); put(id); put(e)
        case let .lights(l): put(UInt8(5)); many(l)
        case let .sky(s): put(UInt8(6)); put(s)
        case let .plumes(p): put(UInt8(7)); many(p)
        case .patch: preconditionFailure("the city never patches its ground")
        case let .terrain(o, cell, n, h, paint, w): put(UInt8(8)); put(o); put(cell); put(n); many(h); many(paint); many(w) } } }
}

