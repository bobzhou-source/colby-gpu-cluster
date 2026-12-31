import Foundation
import simd
import VoxelEngine
import WorldSim

public final class LifeDomain: Domain {
    public static let name = "life", powers: [Power] = []
    /// Every kind of creature, by id.
    public static let species: [String: Species] = [:]
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
}
