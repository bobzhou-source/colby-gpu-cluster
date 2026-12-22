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
        .executableTarget(
            name: "ColbyGPUCluster",
            dependencies: ["VoxelEngine", "WorldSim"],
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
