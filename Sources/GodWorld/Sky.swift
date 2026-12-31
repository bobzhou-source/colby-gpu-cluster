import Foundation
import simd
import VoxelEngine
import WorldSim

public final class SkyDomain: Domain {
    public static let name = "sky", powers: [Power] = []
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
}
