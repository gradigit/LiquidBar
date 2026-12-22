# LiquidBar v2.0.4

LiquidBar v2.0.4 makes "Show minimized windows" work.

## Updating

From v2.0.3, choose **Check for Updates**, then **Install and Relaunch**. From an
older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## Fixes

- **Minimized windows stay on the bar, dimmed.** The setting was on by default but
  never did anything in a public release. Click the item to bring the window back.
  Minimized windows also appear, dimmed, in the switcher. To leave them out, turn
  off Settings → General → Show minimized windows.
- Windows of an app that was hidden with Cmd-H before LiquidBar started now appear
  too.
- A minimized window with tabs shows as one item, not one per tab.

## Changes

- Hovering a window no longer shows its name twice. The label is left out where a
  preview appears.

## Verification

- `swift test -c debug`: 783 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.0.4.dmg`

## Known Limitations

A minimized window is not shown separately when a visible window of the same app
has the same title and place. Otherwise unchanged from
[v2.0.3](RELEASE_NOTES_v2.0.3.md#known-limitations).
