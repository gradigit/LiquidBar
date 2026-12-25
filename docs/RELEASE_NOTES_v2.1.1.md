# LiquidBar v2.1.1

LiquidBar v2.1.1 makes the selected window easier to see in the Cmd-Tab grid and
fixes pinned apps.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## Improved

- **A clearer selection in the Overview Grid.** The selected card has a thicker ring
  around the whole card and a soft glow, both in your accent color.
- A minimized window's preview stays dimmed, but its ring is now as bright as any
  other when you select it.

The Classic Carousel and Compact Shelf look the same as before.

## Fixed

- **Pinned apps now show on every desktop.** With **Pinned Scope** set to **Per Space
  (Experimental)**, choosing **Pin to Taskbar** did nothing. That option could not work
  in public versions, so it is gone. If you had chosen it, your other settings stay as
  they were, and apps you pinned with **Global** selected appear again.

## Verification

- `swift test -c debug`: 788 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- The UI automation suite was compiled but not run.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.1.1.dmg`

## Known Limitations

Unchanged from [v2.0.4](RELEASE_NOTES_v2.0.4.md#known-limitations), except that
per-Space pinning no longer exists.
