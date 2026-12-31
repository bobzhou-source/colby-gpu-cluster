import Foundation
import simd
import VoxelEngine
import WorldSim

public final class BodyDomain: Domain {
    public static let name = "body", powers: [Power] = []
    public static let entries: [Entry] = [
        Entry(.trait, "greedy", "Greedy", "Counts your coins as well.") { $0.tags = [.thief]; $0.add = [.stewardship: 2, .charm: -2]; $0.regard = [.wealthy: -0.2]; $0.against = ["generous"]; $0.inherited = 0.3; $0.inborn = 0.04
            $0.rules = [Rule(.by(.stole), .mood(0.15, "Mine now."), .money(5)), Rule(.seen(.died), if: [.chance(0.3)], .tell(.stole))] }]
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
}
