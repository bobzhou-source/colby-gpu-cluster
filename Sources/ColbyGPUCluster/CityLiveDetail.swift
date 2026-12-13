import CoreGraphics
import Foundation

func windowFillFraction(for node: ClusterNode) -> Double {
    node.jobs.compactMap(\.progress).max() ?? 0
}

func queueCarCount(pending: [PendingJob]) -> Int {
    pending.count
}

func sceneDimming(for state: SnapshotRefreshState) -> Double {
    switch state {
    case .fresh, .refreshing:
        0
    case .stale:
        0.35
    case .unavailable:
        1
    }
}


/// Ambient car count: quiet when the cluster is idle, bustling under load.
func ambientTrafficCount(runningJobs: [ClusterJob]) -> Int {
    runningJobs.isEmpty ? 0 : min(18, 4 + runningJobs.count * 2)
}

/// Queue facts change on scheduler observations, not on animation ticks.
struct CityCampgroundQueue: Equatable, Sendable {
    let pendingGPU: Int
    let pendingCPU: Int
    let tentCount: Int
    let reasonText: String

    static let empty = Self(gpu: [], cpu: [])

    init(gpu: [PendingJob], cpu: [PendingJob]) {
        pendingGPU = gpu.count
        pendingCPU = cpu.count
        tentCount = min(3, (gpu.count + cpu.count + 1) / 2)
        guard let head = gpu.first ?? cpu.first else {
            reasonText = "Queue clear · Camp packed up"
            return
        }
        let queue = gpu.isEmpty ? "\(cpu.count) CPU" : cpu.isEmpty ? "\(gpu.count) GPU" : "\(gpu.count) GPU + \(cpu.count) CPU"
        let reason = head.reason.isEmpty ? "Waiting for allocation" : head.reason
        reasonText = "\(queue) queued · \(reason) (\(tentCount) \(tentCount == 1 ? "tent" : "tents"))"
    }
}

struct CityCampgroundState: Equatable, Sendable {
    static let stokeDuration: TimeInterval = 1.1

    let queue: CityCampgroundQueue
    let light: CityPixelLight?
    let fireIntensity: Double
    let stokeProgress: Double?

    var tentCount: Int { queue.tentCount }
    var pendingGPU: Int { queue.pendingGPU }
    var pendingCPU: Int { queue.pendingCPU }
    var reasonText: String { queue.reasonText }

    init(queue: CityCampgroundQueue, center: CGPoint, seed: Int, policy: CityWorldPolicy,
         date: Date, stokedAt: Date? = nil, reduceMotion: Bool = false) {
        self.queue = queue
        fireIntensity = queue.tentCount > 0 ? policy.campfireIntensity : 0
        guard fireIntensity > 0 else {
            light = nil
            stokeProgress = nil
            return
        }
        let elapsed = stokedAt.map { date.timeIntervalSince($0) } ?? -1
        let progress = 0 <= elapsed && elapsed < Self.stokeDuration ? elapsed / Self.stokeDuration : nil
        stokeProgress = reduceMotion ? nil : progress
        let phase = Double(seed % 6_283) / 1_000
        let seconds = date.timeIntervalSinceReferenceDate
        let coals = fireIntensity < CityVoxelProps.campfireCoalsThreshold
        let flicker = reduceMotion ? 1
            : 1 + 0.14 * sin(seconds * 8.4 + phase) + 0.075 * sin(seconds * 17.9 + phase * 2)
        let stoke = stokeProgress.map { 0.56 * sin($0 * .pi) } ?? 0
        let units = Float(CityScale.groundTexelsPerWorldUnit)
        light = CityPixelLight(position: SIMD3(Float(center.x), Float(center.y), coals ? 0.22 : 0.48) * units,
                               color: 0xFF983F, radius: 4.8 * units,
                               intensity: Float((1.65 * flicker + stoke) * fireIntensity))
    }
}
