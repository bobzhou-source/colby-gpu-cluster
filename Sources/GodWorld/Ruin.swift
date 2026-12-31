import Foundation
import simd
import VoxelEngine
import WorldSim

public final class RuinDomain: Domain {
    public static let name = "ruin", powers: [Power] = []
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
}
