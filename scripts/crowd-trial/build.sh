#!/bin/bash
# Builds the crowd trial on its own, without the app: crowd-trial/build.sh [output directory]
set -e
R=$(cd "$(dirname "$0")/../.." && pwd); O=${1:-/tmp/crowd-trial}; mkdir -p "$O"; cd "$O"
F="-O -wmo -swift-version 6 -target arm64-apple-macosx15.0"
swiftc $F -parse-as-library -module-name VoxelEngine -emit-module -c "$R/Sources/VoxelEngine/Contract.swift" -o VoxelEngine.o
swiftc $F -enable-testing -parse-as-library -module-name WorldSim -I . -emit-module -c "$R"/Sources/WorldSim/*.swift -o WorldSim.o
swiftc $F -module-name CrowdTrial -I . "$R/scripts/crowd-trial/main.swift" "$R/Tests/WorldSimTests/BoxWorld.swift" VoxelEngine.o WorldSim.o -o crowd-trial
