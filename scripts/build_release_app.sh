#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="${LIQUIDBAR_APP_NAME:-LiquidBar.app}"
APP_PATH="${LIQUIDBAR_RELEASE_APP_PATH:-${ROOT_DIR}/build/release/${APP_NAME}}"
ZIP_PATH="${LIQUIDBAR_RELEASE_ZIP_PATH:-${ROOT_DIR}/build/release/LiquidBar-${LIQUIDBAR_RELEASE_VERSION:-2.1.1}.zip}"
DMG_PATH="${LIQUIDBAR_RELEASE_DMG_PATH:-${ROOT_DIR}/build/release/LiquidBar-${LIQUIDBAR_RELEASE_VERSION:-2.1.1}.dmg}"
BUNDLE_ID="${LIQUIDBAR_BUNDLE_ID:-com.gradigit.LiquidBar}"
VERSION="${LIQUIDBAR_RELEASE_VERSION:-2.1.1}"
BUILD="${LIQUIDBAR_RELEASE_BUILD:-$(git -C "$ROOT_DIR" rev-list --count HEAD 2>/dev/null || date +%Y%m%d%H%M)}"
SIGN_IDENTITY="${LIQUIDBAR_CODESIGN_IDENTITY:-}"
VOLUME_NAME="${LIQUIDBAR_DMG_VOLUME_NAME:-LiquidBar}"

if [[ -z "$SIGN_IDENTITY" ]]; then
  # Prefer a stable local signing identity so macOS TCC permissions persist
  # across local rebuilds. CI/release machines without an identity fall back
  # to ad-hoc signing below.
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/{print $2; exit}' || true)"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

cd "$ROOT_DIR"

# `release` signs with LiquidBar's own certificate, so every public build has the
# same identity and keeps its permissions. See scripts/create_release_identity.sh.
# The key is imported into a temporary keychain that is deleted afterwards.
RELEASE_KEY="${HOME}/Library/Application Support/LiquidBar Signing/liquidbar-release.p12"
RELEASE_KEYCHAIN=""
RELEASE_SIGNED=0
if [[ "$SIGN_IDENTITY" == "release" ]]; then
  RELEASE_SIGNED=1
  SIGN_IDENTITY="$(sed -n 's/.*releaseCertificate = "\([0-9A-F]\{40\}\)".*/\1/p' Sources/LiquidBar/Services/UpdateInstaller.swift)"
fi
open_release_keychain() {
  local folder secret certificates
  secret="$(security find-generic-password -a liquidbar -s "LiquidBar release signing" -w)"
  folder="$(mktemp -d "${TMPDIR:-/tmp}/liquidbar-signing.XXXXXX")"
  RELEASE_KEYCHAIN="$folder/release.keychain-db"
  trap 'security delete-keychain "$RELEASE_KEYCHAIN"; rmdir "$(dirname "$RELEASE_KEYCHAIN")"' EXIT
  # Secrets go through stdin, not the argument list.
  security -i >/dev/null <<SEC
create-keychain -p $secret "$RELEASE_KEYCHAIN"
unlock-keychain -p $secret "$RELEASE_KEYCHAIN"
import "$RELEASE_KEY" -k "$RELEASE_KEYCHAIN" -P $secret -T /usr/bin/codesign
set-key-partition-list -S apple-tool:,apple: -s -k $secret "$RELEASE_KEYCHAIN"
SEC
  certificates="$(security find-certificate -a -Z "$RELEASE_KEYCHAIN")"
  if [[ -z "$SIGN_IDENTITY" || "$certificates" != *"SHA-1 hash: ${SIGN_IDENTITY}"* ]]; then
    echo "error: $RELEASE_KEY is not the certificate the updater trusts" >&2
    exit 1
  fi
}

build_args=(-c release)
if [[ -n "${LIQUIDBAR_BUILD_JOBS:-}" ]]; then
  build_args+=(-j "$LIQUIDBAR_BUILD_JOBS" -Xswiftc -num-threads -Xswiftc "$LIQUIDBAR_BUILD_JOBS")
fi
if [[ -n "${LIQUIDBAR_BUILD_SCRATCH:-}" ]]; then
  build_args+=(--scratch-path "$LIQUIDBAR_BUILD_SCRATCH")
fi
swift build "${build_args[@]}" >/dev/null
BIN_DIR="$(swift build "${build_args[@]}" --show-bin-path)"
BIN_PATH="${BIN_DIR}/LiquidBar"

if [[ ! -x "$BIN_PATH" ]]; then
  echo "error: expected release binary at: $BIN_PATH" >&2
  exit 1
fi

if [[ -e "$APP_PATH" && "$APP_PATH" != "$ROOT_DIR"/build/release/* ]]; then
  echo "error: refusing to replace app outside build/release: $APP_PATH" >&2
  exit 1
fi

mkdir -p "${APP_PATH}/Contents/MacOS" "${APP_PATH}/Contents/Resources"

# Built key by key with plutil, which escapes every value.
plist="${APP_PATH}/Contents/Info.plist"
plutil -create xml1 "$plist"
plist_set() { plutil -insert "$1" "$2" "$3" "$plist"; }
plist_set CFBundleDevelopmentRegion -string en
plist_set CFBundleExecutable -string LiquidBar
plist_set CFBundleIdentifier -string "$BUNDLE_ID"
plist_set CFBundleIconFile -string LiquidBar
plist_set CFBundleInfoDictionaryVersion -string 6.0
plist_set CFBundleLocalizations -json '["en","ko"]'
plist_set CFBundleName -string LiquidBar
plist_set CFBundlePackageType -string APPL
plist_set CFBundleShortVersionString -string "$VERSION"
plist_set CFBundleVersion -string "$BUILD"
plist_set LSApplicationCategoryType -string public.app-category.utilities
plist_set LSMinimumSystemVersion -string 26.0
plist_set LSUIElement -bool YES
plist_set NSScreenCaptureUsageDescription -string "LiquidBar uses Screen Recording permission to capture static window thumbnails for taskbar previews and the window switcher."
plist_set NSInputMonitoringUsageDescription -string "LiquidBar uses Input Monitoring only for global keyboard shortcuts such as Cmd-Tab before macOS handles them."
plist_set NSSupportsAutomaticTermination -bool NO
plist_set NSSupportsSuddenTermination -bool NO

plutil -lint "$plist" >/dev/null

cp -f "$BIN_PATH" "${APP_PATH}/Contents/MacOS/LiquidBar"
strip -S "${APP_PATH}/Contents/MacOS/LiquidBar" # Debug data names local build paths.
cp -f "${ROOT_DIR}/Assets/AppIcon/LiquidBar.icns" "${APP_PATH}/Contents/Resources/LiquidBar.icns"
cp -f "${ROOT_DIR}/Assets/MenuBar/liquidbar-menubar-template.png" "${APP_PATH}/Contents/Resources/liquidbar-menubar-template.png"
cp -f "${ROOT_DIR}/Assets/Brand/liquidbar-brand-bar-transparent.png" "${APP_PATH}/Contents/Resources/liquidbar-brand-bar-transparent.png"

shopt -s nullglob
resource_bundles=("${BIN_DIR}"/LiquidBar_*.bundle)
shopt -u nullglob
if [[ ${#resource_bundles[@]} -eq 0 ]]; then
  echo "error: expected SwiftPM resource bundle for localized resources in: $BIN_DIR" >&2
  exit 1
fi
for resource_bundle in "${resource_bundles[@]}"; do
  ditto --norsrc --noextattr --noqtn "$resource_bundle" "${APP_PATH}/Contents/Resources/$(basename "$resource_bundle")"
done

codesign_args=(--force --sign "$SIGN_IDENTITY" --options runtime)
dmg_sign_args=(--force --sign "$SIGN_IDENTITY")
if [[ "$RELEASE_SIGNED" == "1" ]]; then
  open_release_keychain
  codesign_args+=(--keychain "$RELEASE_KEYCHAIN")
  dmg_sign_args+=(--keychain "$RELEASE_KEYCHAIN")
fi
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  codesign_args+=(--timestamp)
fi

bash "$ROOT_DIR/scripts/embed_liquidscope.sh" "$APP_PATH" "$BIN_DIR" "${codesign_args[@]}"
codesign "${codesign_args[@]}" "$APP_PATH" >/dev/null
codesign --verify --strict --verbose=2 "$APP_PATH" >/dev/null

# Public builds must not reveal where, or under whose account, they were built.
if grep -rqaF -e "$ROOT_DIR" -e "$HOME/" "$APP_PATH"; then
  echo "error: the app contains local build paths:" >&2
  grep -rlaF -e "$ROOT_DIR" -e "$HOME/" "$APP_PATH" >&2
  exit 1
fi
if [[ "$RELEASE_SIGNED" == "1" ]]; then
  # What the updater checks, so a release it would refuse is never published.
  codesign --verify --deep --strict \
    -R="identifier \"com.gradigit.LiquidBar\" and certificate leaf = H\"${SIGN_IDENTITY}\"" "$APP_PATH"
fi

if [[ "${LIQUIDBAR_CREATE_ZIP:-1}" == "1" ]]; then
  mkdir -p "$(dirname "$ZIP_PATH")"
  ditto -c -k --keepParent --norsrc --noextattr --noqtn "$APP_PATH" "$ZIP_PATH"
fi

if [[ "${LIQUIDBAR_CREATE_DMG:-0}" == "1" ]]; then
  # A fresh staging folder per build, so nothing is ever deleted here. macOS
  # clears the temporary folder on its own.
  DMG_STAGING="$(mktemp -d "${TMPDIR:-/tmp}/liquidbar-dmg.XXXXXX")"
  ditto --norsrc --noextattr --noqtn "$APP_PATH" "${DMG_STAGING}/${APP_NAME}"
  ln -s /Applications "${DMG_STAGING}/Applications"
  hdiutil create \
    -volname "$VOLUME_NAME" \
    -srcfolder "$DMG_STAGING" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null
  hdiutil verify "$DMG_PATH" >/dev/null
  if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign "${dmg_sign_args[@]}" --timestamp "$DMG_PATH"
    codesign --verify --strict "$DMG_PATH"
  fi
  # Notarize only with a Developer ID identity and a stored notarytool profile:
  #   xcrun notarytool store-credentials <profile> --apple-id <id> --team-id <team>
  if [[ -n "${LIQUIDBAR_NOTARY_PROFILE:-}" ]]; then
    if [[ "$SIGN_IDENTITY" != "Developer ID Application:"* ]]; then
      echo "error: notarization needs a Developer ID Application identity, not: $SIGN_IDENTITY" >&2
      exit 1
    fi
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$LIQUIDBAR_NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    spctl -a -vv --type open --context context:primary-signature "$DMG_PATH"
  fi
fi

echo "Built: $APP_PATH"
if [[ "${LIQUIDBAR_CREATE_ZIP:-1}" == "1" ]]; then
  echo "Archive: $ZIP_PATH"
fi
if [[ "${LIQUIDBAR_CREATE_DMG:-0}" == "1" ]]; then
  echo "DMG: $DMG_PATH"
fi
if [[ "$RELEASE_SIGNED" == "1" ]]; then
  echo "note: signed with LiquidBar's own certificate. Gatekeeper still warns on a first download because the build is not notarized." >&2
elif [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "note: ad-hoc signed. Gatekeeper will warn until a Developer ID signed and notarized build is published." >&2
fi
