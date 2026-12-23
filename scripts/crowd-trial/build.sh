#!/bin/bash
# Builds the crowd trial on its own, without the app: crowd-trial/build.sh [output directory]
set -e
R=$(cd "$(dirname "$0")/../.." && pwd); O=${1:-/tmp/crowd-trial}; mkdir -p "$O"; cd "$O"
F="-O -wmo -swift-version 6 -target arm64-apple-macosx15.0"
# The simulation needs only the engine's contract. The renderer's own types it names are stood in for, so Metal stays out,
# and with it the two files that join the simulation to the real bricks.
echo 'public struct CrowdCostume {}; public final class CrowdSteps {}' > Renderer.swift
# So is the glass, which lives beside the bricks: its shape is copied from there.
{ echo "import simd"; sed -n "/^public struct Pane:/,/^}/p" "$R/Sources/VoxelEngine/Solids.swift"; } >> Renderer.swift
swiftc $F -parse-as-library -module-name VoxelEngine -emit-module -c "$R/Sources/VoxelEngine/Contract.swift" Renderer.swift -o VoxelEngine.o
swiftc $F -enable-testing -parse-as-library -module-name WorldSim -I . -emit-module -c $(ls "$R"/Sources/WorldSim/*.swift | grep -v -e BrickSolids -e Driver) -o WorldSim.o
swiftc $F -module-name CrowdTrial -I . "$R"/scripts/crowd-trial/{main,View}.swift "$R/Tests/WorldSimTests/BoxWorld.swift" VoxelEngine.o WorldSim.o -o crowd-trial
