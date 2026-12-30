#!/usr/bin/env bash
# Draws the right-click menus image for the README from the app's own menus,
# offscreen, with fixed demo data. Opens no window.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/artifacts/readme
out="${1:-Assets/Screenshots/taskbar-context-menu.png}"
sources=()
while IFS= read -r -d '' path; do
    sources+=("$path")
done < <(find Sources/LiquidBar -name '*.swift' ! -name LiquidBarApp.swift -print0)
nice -n 15 swiftc -Onone -I Sources/CWindowList -swift-version 6 -parse-as-library -whole-module-optimization -num-threads 1 \
    -module-name LiquidBar -framework ApplicationServices -framework IOKit -framework QuartzCore \
    -framework ScreenCaptureKit "${sources[@]}" scripts/ReadmeMenus.swift -o build/artifacts/readme/menus
build/artifacts/readme/menus "$out"
