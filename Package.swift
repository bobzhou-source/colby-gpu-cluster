// swift-tools-version: 6.0

import PackageDescription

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
        .executableTarget(
            name: "ColbyGPUCluster",
            dependencies: ["VoxelEngine", "WorldSim"],
            path: "Sources/ColbyGPUCluster",
            resources: [.copy("Scenarios")]
        ),
        .testTarget(
            name: "ColbyGPUClusterTests",
            dependencies: ["ColbyGPUCluster", "VoxelEngine"],
            path: "Tests/ColbyGPUClusterTests",
            resources: [.copy("Resources")]
        ),
    ]
)
