#!/usr/bin/env bash
# Release benchmark for the city simulation.
# Usage: scripts/city_bench.sh <out-dir> [frames] [binary]
# Runs every scenario in a fresh process (cold caches), writing
# <out-dir>/<scenario>.json.
set -euo pipefail
out="${1:?usage: city_bench.sh <out-dir> [frames] [binary]}"
frames="${2:-30}"
bin="${3:-.build/release/ColbyGPUCluster}"
mkdir -p "$out"
for scenario in sim-tick sim-tick-outbreak sim-tick-crowd demo-cycle; do
  "$bin" --bench-city "$scenario" --bench-out "$out" --bench-frames "$frames" > "$out/$scenario.log"
  echo "bench-city: $scenario done"
done
