import Foundation
import simd
import VoxelEngine
import WorldSim

public final class GiftsDomain: Domain {
    public static let name = "gifts", powers: [Power] = []
    public static let entries: [Entry] = [
        Entry(.status, "burning", "On fire", "Runs in circles, mostly.") { $0.tags = [.hot, .bright]; $0.times = [.pace: 1.4]; $0.against = ["wet", "frozen"]
            $0.rules = [Rule(.always, .health(-6, .burn), .ground(.heat, 0.05, radius: 0)), Rule(.always, if: [.ground(.water, above: 0.2)], .cure("burning"), .afflict("wet", 20)), Rule(.always, if: [.chance(0.2)], .near(.dry, radius: 1.2, .afflict("burning", 6)))] },
        Entry(.status, "wet", "Soaked", "Squelches.") { $0.tags = [.wet]; $0.against = ["burning"]; $0.rules = [Rule(.to(.struck), .health(-20, .shock))] }]
    public init() {}
    public func step(_ r: Realm) {}
    public func wield(_ s: Stroke, _ r: Realm) -> String? { nil }
}
