import Foundation
import simd
import VoxelEngine
import WorldSim

public final class LandDomain: Domain {
    public static let name = "land", powers: [Power] = []
    public static let entries: [Entry] = [
        Entry(.biome, "emberfield", "Emberfield", "The ground never quite cooled.") { $0.tags = [.hot, .dry]; $0.rules = [Rule(.always, if: [.not(.me(.hot)), .chance(0.1)], .afflict("burning", 4)), Rule(.always, .need(.warmth, 0.1))] }]
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
}
