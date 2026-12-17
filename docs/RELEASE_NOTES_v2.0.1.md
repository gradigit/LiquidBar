# LiquidBar v2.0.1

LiquidBar v2.0.1 is a settings and localization polish release on top of
`v2.0.0`.

## Changes

- Every setting now has a tooltip that says what it does. Each Settings tab has
  a **?** button that summarizes the tab.
- The desktop and layout badge is now a setting under Settings → Windows
  (**Show desktop and layout on the bar**, `show_desktop_badge`) and is off by
  default. It used to be a per-workspace switch inside Workspaces & Zones.
- Provider settings are greyed out unless plugins are enabled, since they only
  apply to plugin tiles.
- The Settings window no longer scrolls sideways.
- Korean in-app text and Korean docs were reviewed for natural wording and
  consistent terms. The Clear glass style no longer shows the Korean word for
  "clear" as in "erase".

## Verification

- `swift test -c debug`: 756 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- Release app bundle and DMG built with `LIQUIDBAR_CODESIGN_IDENTITY=-`
- `codesign --verify --strict --verbose=2 build/release/LiquidBar.app`
- `hdiutil verify build/release/LiquidBar-2.0.1.dmg`

## Known Limitations

Unchanged from [v2.0.0](RELEASE_NOTES_v2.0.0.md#known-limitations). The DMG is
ad-hoc signed; Developer ID signing and notarization are not available.
