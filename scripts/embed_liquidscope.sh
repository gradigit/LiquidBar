#!/usr/bin/env bash
set -euo pipefail
host="$1/Contents"
bin="$2/LiquidScope"
shift 2
app="$host/Helpers/LiquidScope.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/LiquidScope"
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
plutil -lint "$plist"
codesign "$@" "$app"
codesign --verify --strict "$app"
