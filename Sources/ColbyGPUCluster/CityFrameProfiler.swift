import Foundation

/// Opt-in per-phase wall-clock accounting for the offline frame benchmark
/// (`--bench-city`). Disabled in the app, where every probe is one branch.
/// Phases may nest (voxel shading runs inside the depth draw); each one is
/// reported inclusively.
@MainActor
enum CityFrameProfiler {
    enum Phase: Int, CaseIterable {
        case sim, backdrop, overlay, lights, staticWorld, depthSort, depthDraw, groundShadows, skyFX, labels
        case voxelBuild, voxelShade

        var label: String {
            switch self {
            case .sim: "sim.frame"
            case .backdrop: "backdrop"
            case .overlay: "overlay (total)"
            case .lights: "overlay.lights"
            case .staticWorld: "overlay.staticWorld"
            case .depthSort: "overlay.depthSort"
            case .depthDraw: "overlay.depthDraw"
            case .groundShadows: "overlay.groundShadows"
            case .skyFX: "overlay.weatherSkyFX"
            case .labels: "overlay.labels+ui"
            case .voxelBuild: "voxel.build (miss)"
            case .voxelShade: "voxel.shade (miss)"
            }
        }
    }

    static var isEnabled = false
    private static var nanos = [UInt64](repeating: 0, count: Phase.allCases.count)

    @inline(__always)
    static func start() -> UInt64 {
        isEnabled ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0
    }

    @inline(__always)
    static func stop(_ phase: Phase, _ start: UInt64) {
        guard isEnabled else { return }
        nanos[phase.rawValue] &+= clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- start
    }

    /// Milliseconds accumulated per phase since the last drain; resets them.
    static func drain() -> [Phase: Double] {
        var result: [Phase: Double] = [:]
        for phase in Phase.allCases {
            result[phase] = Double(nanos[phase.rawValue]) / 1_000_000
        }
        nanos = [UInt64](repeating: 0, count: Phase.allCases.count)
        return result
    }
}
