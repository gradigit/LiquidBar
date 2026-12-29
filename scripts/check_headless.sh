#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/artifacts/perf
out="$(mktemp -d "$PWD/build/artifacts/perf/headless-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
echo "Headless diagnostics in $out"
export LIQUIDBAR_CONFIG_DIR="$out/profile"
mkdir "$LIQUIDBAR_CONFIG_DIR"
export LIQUIDBAR_DISABLE_AX_PROMPT=1 LIQUIDBAR_DISABLE_AX_QUERIES=1
export LIQUIDBAR_DISABLE_SCREEN_RECORDING_PROMPT=1 LIQUIDBAR_DISABLE_INPUT_MONITORING_PROMPT=1

# Substitute a console entry point. No application run loop or UI test host.
# Pass --windowless to run only the checks before panel and image tests.
sources=()
while IFS= read -r -d '' path; do
    sources+=("$path")
done < <(find Sources/LiquidBar -name '*.swift' ! -name LiquidBarApp.swift -print0)
optimization=-Onone
if [[ "${1:-}" == "--impact" || "${1:-}" == "--switcher-perf" ]]; then optimization=-O; fi
nice -n 15 swiftc "$optimization" -I Sources/CWindowList -swift-version 6 -DDEBUG -parse-as-library -whole-module-optimization \
    -num-threads 1 -module-name LiquidBar -framework ApplicationServices -framework IOKit \
    -framework QuartzCore -framework ScreenCaptureKit "${sources[@]}" scripts/HeadlessChecks.swift \
    -o "$out/checks" 2>&1 | tee "$out/build.log"
nice -n 15 "$out/checks" "$out" "$@" 2>&1 | tee "$out/checks.log"
