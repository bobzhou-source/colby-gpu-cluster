#!/bin/bash
# Bake voxel models into the brick file the app maps at launch.
# usage: scripts/bake_engine.sh [-o OUT] LIST...
#        scripts/bake_engine.sh --check [-o OUT] LIST...   bakes nothing; fails and names every model OUT lacks
#   LIST  model lists as BoxList.write makes them (format in Sources/VoxelEngine/Bake.swift); a later list wins on equal names
#   OUT   default Sources/VoxelEngine/Resources/city.bricks. Models it already holds are copied, so only changed ones are built.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd); engine=$root/Sources/VoxelEngine; out=$engine/Resources/city.bricks
check=; if [ "${1:-}" = --check ]; then check=--check; shift; fi
if [ "${1:-}" = -o ]; then out=${2:?-o needs a path}; shift 2; fi
[ $# -gt 0 ] || { sed -n '2,6p' "$0" >&2; exit 2; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cat > "$work/main.swift" <<'SWIFT'
import Foundation
let args = CommandLine.arguments.filter { $0 != "--check" }, check = CommandLine.arguments.contains("--check"), out = URL(fileURLWithPath: args[1]); var models: [String: BoxList.Entry] = [:]
func stop(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
for path in args.dropFirst(2) {
    guard let list = BoxList.open(URL(fileURLWithPath: path)) else { stop("\(path): not a readable model list") }
    for m in list { if let b = m.boxes().first(where: { $0.emissionGroup > 255 }) { stop("\(path): \(m.name) uses emission group \(b.emissionGroup); 0...255 are allowed") }; models[m.name] = m } }
if check {
    guard let store = BakeFile(out) else { stop("\(out.path): no store, or not one this build can read") }
    let lacks = store.missing(models.values.sorted { $0.name < $1.name })
    if !lacks.isEmpty { stop("\(out.path) lacks \(lacks.count) of \(models.count) models:\n  " + lacks.joined(separator: "\n  ")) }
    print("\(out.path) holds all \(models.count) models"); exit(0) }
do { let r = try BakeFile.write(models.sorted { $0.key < $1.key }.map(\.value), to: out, previous: BakeFile(out))
    guard BakeFile(out) != nil else { stop("\(out.path): cannot be read back") }
    let ms = r.milliseconds.sorted()
    print("\(models.count) names, \(r.models) different models, \(r.built) built, \(r.bytes) bytes" + (ms.isEmpty ? "" : String(format: "; build ms median %.1f, p95 %.1f, worst %.1f", ms[ms.count / 2], ms[ms.count * 95 / 100], ms.last!)))
    for k in 0..<6 { print("  level \(k): \(r.levelBytes[k]) bytes, \(r.gpuBytes[k]) unpacked") }; print("  boxes for edits: \(r.levelBytes[6]) bytes")
} catch { stop("\(out.path): \(error)") }
SWIFT
swiftc -O -suppress-warnings -swift-version 6 -module-cache-path "$work/cache" "$engine"/*.swift "$work/main.swift" -o "$work/bake"
"$work/bake" $check "$out" "$@"
