// swift-tools-version: 6.0

import PackageDescription

// The app is large: compiled file by file, or the compiler needs more memory than a small Mac has. The engine and the simulation
// are compiled whole. Their inner loops call small functions across files, which otherwise stay calls and allocate.
let perFile: [SwiftSetting] = [.unsafeFlags(["-no-whole-module-optimization"], .when(configuration: .release))]

let package = Package(
    name: "ColbyGPUCluster",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "ColbyGPUCluster", targets: ["ColbyGPUCluster"]),
    ],
    targets: [
        // The world and its renderer. Knows nothing about clusters, SwiftUI or the app.
        .target(
            name: "VoxelEngine",
            path: "Sources/VoxelEngine",
            // Shader sources are copied, not compiled: this must build on a Mac without the Metal toolchain.
            resources: [.copy("Resources"), .copy("Shaders")]
        ),
        .testTarget(name: "VoxelEngineTests", dependencies: ["VoxelEngine"], path: "Tests/VoxelEngineTests"),
        // Everything that lives, moves, fights, burns or falls. Asks the engine's bricks what is solid.
        .target(name: "WorldSim", dependencies: ["VoxelEngine"], path: "Sources/WorldSim"),
        .testTarget(name: "WorldSimTests", dependencies: ["WorldSim"], path: "Tests/WorldSimTests"),
        // The pretend world of the God Box: land, creatures, peoples, disasters and gifts, beside the crowd and never in the live city.
        .target(name: "GodWorld", dependencies: ["VoxelEngine", "WorldSim"], path: "Sources/GodWorld"),
        // Its windows and power bar, which know nothing of the city.
        .target(name: "GodPanel", dependencies: ["GodWorld", "WorldSim", "VoxelEngine"], path: "Sources/GodPanel"),
        // Plays shuffled worlds without a picture and reports which mechanics came true.
        .executableTarget(name: "GodTrials", dependencies: ["GodWorld", "WorldSim"], path: "Sources/GodTrials"),
        .testTarget(name: "GodWorldTests", dependencies: ["GodWorld", "GodPanel"], path: "Tests/GodWorldTests"),
        .executableTarget(
            name: "ColbyGPUCluster",
            dependencies: ["VoxelEngine", "WorldSim", "GodWorld", "GodPanel"],
            path: "Sources/ColbyGPUCluster",
            resources: [.copy("Scenarios")],
            swiftSettings: perFile
        ),
        .testTarget(
            name: "ColbyGPUClusterTests",
            dependencies: ["ColbyGPUCluster", "VoxelEngine"],
            path: "Tests/ColbyGPUClusterTests",
            resources: [.copy("Resources")],
            swiftSettings: perFile
        ),
    ]
)
