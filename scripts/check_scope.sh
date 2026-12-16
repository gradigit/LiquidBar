#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/artifacts/perf
out="$(mktemp -d "$PWD/build/artifacts/perf/scope-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
echo "LiquidScope diagnostics in $out"
nice -n 15 swiftc -swift-version 6 -package-name liquidbar -O -whole-module-optimization \
  -num-threads 1 -parse-as-library Sources/LiquidScopeCore/*.swift scripts/ScopeChecks.swift \
  -o "$out/checks" 2>&1 | tee "$out/build.log"
nice -n 15 "$out/checks" "$@" 2>&1 | tee "$out/results.log"
