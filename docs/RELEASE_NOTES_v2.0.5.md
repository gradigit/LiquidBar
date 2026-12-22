# LiquidBar v2.0.5

LiquidBar v2.0.5 fixes short freezes, some of them new in v2.0.4, and lets you
reorder a full bar.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## Fixes

- **The bar no longer freezes while an app is busy.** v2.0.4 asked apps about their
  minimized windows and waited for the answers. It now asks in the background.
- Minimizing a window no longer causes a hitch.
- "Remember window layouts" (experimental) no longer pauses the bar every 20
  seconds.
- **Items can be reordered when the bar is full.** Dragging did nothing once the
  overflow item appeared. Windows folded into it keep their places.

## Verification

- `swift test -c debug`: 787 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.0.5.dmg`

## Known Limitations

Unchanged from [v2.0.4](RELEASE_NOTES_v2.0.4.md#known-limitations).
