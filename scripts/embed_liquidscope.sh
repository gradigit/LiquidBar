#!/usr/bin/env bash
set -euo pipefail
host="$1/Contents"
bin="$2/LiquidScope"
shift 2
app="$host/Helpers/LiquidScope.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/LiquidScope"
strip -S "$app/Contents/MacOS/LiquidScope" # Debug data names local build paths.
cp "$host/Resources/LiquidBar.icns" "$app/Contents/Resources/LiquidBar.icns"
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
for key in CFBundleVersion CFBundleShortVersionString; do
  value="$(plutil -extract "$key" raw "$host/Info.plist")"
  plutil -insert "$key" -string "$value" "$plist"
done
id="$(plutil -extract CFBundleIdentifier raw "$host/Info.plist")"
plutil -insert CFBundleIdentifier -string "$id.LiquidScope" "$plist"
plutil -insert CFBundleExecutable -string LiquidScope "$plist"
plutil -insert CFBundleName -string LiquidScope "$plist"
plutil -insert CFBundleIconFile -string LiquidBar.icns "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert LSMinimumSystemVersion -string 26.0 "$plist"
plutil -insert CFBundleURLTypes -json '[{"CFBundleURLName":"LiquidScope","CFBundleURLSchemes":["liquidscope"],"CFBundleTypeRole":"Viewer"}]' "$plist"
plutil -insert NSAppleEventsUsageDescription -string "LiquidScope selects the terminal tab that runs an agent session." "$plist"
plutil -lint "$plist"
# Hardened runtime blocks Apple Events without this entitlement. It is only
# used to select a session's tab in Ghostty, Terminal or iTerm2 on request.
entitlements="$(mktemp -d -t liquidscope)/LiquidScope.entitlements"
trap 'rm -f "$entitlements"; rmdir "$(dirname "$entitlements")"' EXIT
plutil -create xml1 "$entitlements"
plutil -insert 'com\.apple\.security\.automation\.apple-events' -bool YES "$entitlements"
plutil -lint "$entitlements"
codesign "$@" --entitlements "$entitlements" "$app"
codesign --verify --strict "$app"
