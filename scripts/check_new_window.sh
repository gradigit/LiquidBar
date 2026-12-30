#!/usr/bin/env bash
# Checks the New Window command against helper apps without windows. Needs Accessibility
# permission for the terminal, and says so when it is missing.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/artifacts
out="$(mktemp -d "$PWD/build/artifacts/new-window-XXXXXX")"
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 6 -O -parse-as-library Sources/LiquidBar/Services/NewWindowCommand.swift \
    scripts/NewWindowChecks.swift -o "$out/checks"
"$out/checks"
