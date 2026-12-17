#!/usr/bin/env bash
# Release frame-cost benchmark for the city scene.
# Usage: scripts/city_bench.sh <out-dir> [frames] [binary]
# Runs every scenario in a fresh process (cold caches), writing
# <out-dir>/<scenario>.{json,png} and <scenario>-last.png.
set -euo pipefail
out="${1:?usage: city_bench.sh <out-dir> [frames] [binary]}"
frames="${2:-30}"
bin="${3:-.build/release/ColbyGPUCluster}"
mkdir -p "$out"
for scenario in colby-full-day colby-full-night demo-full-day street-day street-night street-storm street-incident pan-sweep-night sim-tick sim-tick-outbreak demo-cycle tour sim-tick-crowd crowd-province crowd-street; do
  "$bin" --bench-city "$scenario" --bench-out "$out" --bench-frames "$frames" > "$out/$scenario.log"
  echo "bench-city: $scenario done"
done
