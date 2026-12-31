import Foundation
import simd
import VoxelEngine
import WorldSim

public final class GiftsDomain: Domain {
    public static let name = "gifts", powers: [Power] = []
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
}
