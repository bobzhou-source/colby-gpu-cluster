import Foundation
import simd
import VoxelEngine

// What a world learned by asking the bricks, as bytes, so that the next opening need not ask again.
//
// The front names the format, the map and the streets it was made for, and how long the rest is; a checksum covers the rest.
// Anything that does not fit is refused as a whole, and the world asks the bricks as if there were no file.

public struct SurveyWriter {
    /// Raise it whenever the footing, the surface or the way they are measured changes.
    public static let version: UInt64 = 4
    static let magic: UInt64 = 0x5956_5255_5343_4743
    private(set) var body = Data()
    init(reserve: Int) { body.reserveCapacity(reserve) }

    mutating func put<T: BitwiseCopyable>(_ p: UnsafePointer<T>, _ count: Int) { body.append(UnsafeRawBufferPointer(start: p, count: count * MemoryLayout<T>.stride).bindMemory(to: UInt8.self)) }
    mutating func put(_ v: Int) { withUnsafePointer(to: Int64(v)) { put($0, 1) } }

    /// Where the streets are, not how high: islands rise and sink between two openings.
    static func key(_ low: SIMD2<Float>, _ high: SIMD2<Float>, _ streets: [SIMD3<Float>]) -> UInt64 {
        var h = fold(0x51, [low.x, low.y, high.x, high.y] as [Float], 16)
        for s in streets { h = fold(h, [s.x, s.y] as [Float], 8) }
        return h ^ UInt64(streets.count)
    }
    static func sum(_ body: UnsafeRawBufferPointer) -> UInt64 { body.baseAddress.map { fold(0x5EED, $0, body.count) } ?? 0 }

    func sealed(_ key: UInt64) -> Data {
        let front: [UInt64] = [Self.magic, Self.version, key, UInt64(body.count), body.withUnsafeBytes(Self.sum)]
        return front.withUnsafeBytes { Data($0) } + body
    }
}

struct SurveyReader {
    private let bytes: UnsafeRawBufferPointer
    private var at = 0
    /// Nil unless front, length and checksum are right.
    init?(_ all: UnsafeRawBufferPointer, key: UInt64) {
        guard all.count >= 40 else { return nil }
        let front = (0..<5).map { all.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self) }, rest = UnsafeRawBufferPointer(rebasing: all[40...])
        guard front[0] == SurveyWriter.magic, front[1] == SurveyWriter.version, front[2] == key, front[3] == UInt64(rest.count), front[4] == SurveyWriter.sum(rest) else { return nil }
        bytes = rest
    }
    var isDone: Bool { at == bytes.count }
    mutating func get() -> Int? {
        guard at + 8 <= bytes.count else { return nil }
        defer { at += 8 }; return Int(bytes.loadUnaligned(fromByteOffset: at, as: Int64.self))
    }
    mutating func get<T: BitwiseCopyable>(_ p: UnsafeMutablePointer<T>, _ count: Int) -> Bool {
        let n = count * MemoryLayout<T>.stride
        guard count >= 0, n <= bytes.count - at else { return false }
        if n > 0 { memcpy(p, bytes.baseAddress! + at, n) }; at += n
        return true
    }
}

extension CrowdWorld {
    /// Everything the constructor learned by asking the solids, for `init(survey:)`. Call it between steps. Empty while edits are
    /// still waiting to be taken in: it would then describe ground that is no longer there.
    public func survey() -> Data {
        guard !isTakingIn else { return Data() }
        var w = SurveyWriter(reserve: 32 << 20)
        footing.save(&w); paths.surface.save(&w); roofs.save(&w)
        return w.sealed(SurveyWriter.key(footing.low, bounds, streetPoints))
    }

    /// The ground from a survey, or nil when it is not one for this map.
    static func recall(_ data: Data, low: SIMD2<Float>, high: SIMD2<Float>, streets: [SIMD3<Float>], surface: () -> Surface) -> (Footing, Surface, Roofs)? {
        data.withUnsafeBytes { raw in
            guard var r = SurveyReader(raw, key: SurveyWriter.key(low, high, streets)) else { return nil }
            let f = Footing(low: low, high: high), s = surface(), t = Roofs()
            guard f.load(&r), s.load(&r), t.load(&r, nodes: f.nodes), r.isDone else { return nil }
            return (f, s, t)
        }
    }
}
