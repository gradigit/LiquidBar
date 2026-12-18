# LiquidBar v2.0.2

LiquidBar v2.0.2 fixes full-screen and Space-switching problems and makes
tooltips instant.

## Fixes

- With a "Reveal at edge" Full Screen setting, the bar no longer shows for a
  moment over a full-screen app when you switch to it, and no longer stays hidden
  for a moment when you switch back to a desktop.
- Switching quickly between full-screen apps and desktops no longer freezes the
  bar. Adjusting windows for the taskbar waited up to about 6 seconds for an app
  busy with its full-screen animation; it now waits at most 0.25 s per app, never
  holds the bar for more than a moment, and leaves a slow app alone briefly. Every
  Accessibility request LiquidBar makes is now capped at 1 second.
- A Chrome tab in full screen, such as a Google Meet call, no longer shows up as
  several items on the bar. Chrome's toolbar strips were listed as extra windows.
- QuickHUD's parked spare window no longer appears in the taskbar or switcher and
  is not moved by taskbar avoidance.

## Changes

- Settings tooltips appear as soon as the pointer reaches a setting and disappear
  as soon as it leaves, with no fade.
- In LiquidScope, hovering an agent session in the sidebar shows its summary:
  title, status, model, branch and folder, CPU, memory, processes, running time
  and the terminal shortcut.

## Verification

- `swift test -c debug`: 765 tests pass.
- `scripts/check_headless.sh`, `scripts/check_scope.sh` and
  `scripts/check_scope_view.sh`: all checks pass.
- Release app bundle and DMG built with `LIQUIDBAR_CODESIGN_IDENTITY=-`
- `codesign --verify --strict --verbose=2 build/release/LiquidBar.app`
- `hdiutil verify build/release/LiquidBar-2.0.2.dmg`

## Known Limitations

With "Hide only for full-screen media", the bar can still show for a moment
before LiquidBar confirms that a full-screen window is playing video. Otherwise
unchanged from [v2.0.0](RELEASE_NOTES_v2.0.0.md#known-limitations). The DMG is
ad-hoc signed; Developer ID signing and notarization are not available.
