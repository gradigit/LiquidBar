# LiquidBar v2.1.2

LiquidBar v2.1.2 fixes windows that moved or changed size by themselves, and several
problems with window commands and zones.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## Fixed: Windows Moving by Themselves

These affected people with **Adjust windows for taskbar** turned on, which is the
default for new installs.

- A window could come back small or out of place after you minimized it.
- A window hanging off the side of the screen was pulled back and could be shrunk.
  LiquidBar now only moves windows that are under the bar.
- A window dragged past the bottom of the screen was made shorter. It now moves back
  up at its full size.

With **Remember window layouts after display changes** on, a restore could also move a
window you had just placed with a shortcut. It now stays where you put it.

## Fixed: Window Commands

- Windows that refuse to get smaller no longer run off the screen on right and bottom
  placements.
- Repeated presses keep cycling (½ → ⅔ → ⅓) in apps that are slow to resize.

## Fixed: Zones

- Dropping a window into a zone always moves that window, even when another window of
  the same app is in the same place.
- Zones appear for a window that changes size as you start dragging it, such as one
  tiled by macOS.
- The zone editor closes if its display is disconnected, instead of getting stuck.
  Unsaved changes are lost.

## Verification

- `swift test -c debug`: 796 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- The UI automation suite was not run, and the display fixes were not tested by
  unplugging a real display.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.1.2.dmg`

## Known Limitations

Unchanged from [v2.1.1](RELEASE_NOTES_v2.1.1.md#known-limitations).
