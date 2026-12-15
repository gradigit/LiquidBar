#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/artifacts/perf
out="$(mktemp -d "$PWD/build/artifacts/perf/scope-view-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
echo "LiquidScope view diagnostics in $out"
nice -n 15 swiftc -swift-version 6 -package-name liquidbar -D SCOPE_UI_CHECK \
  -O -whole-module-optimization -num-threads 1 -parse-as-library \
  Sources/LiquidScopeCore/*.swift Sources/LiquidScope/*.swift scripts/ScopeViewChecks.swift \
  -o "$out/checks" 2>&1 | tee "$out/build.log"
nice -n 15 "$out/checks" "$out" "$@" 2>&1 | tee "$out/results.log"
