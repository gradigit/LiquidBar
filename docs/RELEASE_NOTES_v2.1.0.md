# LiquidBar v2.1.0

LiquidBar v2.1.0 adds a grid to Cmd-Tab, and a setting to choose between it and
the carousel.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## New

- **See your windows in a grid.** The Overview Grid shows up to 24 previews at once,
  in the order you last used them, and scrolls when more windows are open. Each
  preview keeps its window's proportions.
- The arrow keys move through the grid while you hold Cmd. Tab and Shift-Tab work as
  before.
- Previews that are missing when the grid opens load while you hold Cmd.

## Choosing a Layout

In **Preferences > General > Switcher Layout**, choose:

- **Overview Grid**: the new grid.
- **Classic Carousel**: the horizontal row that enlarges the selected window.
- **Compact Shelf**: a row of small cards.

**If you already use LiquidBar, nothing changes until you choose the grid**, because
your saved layout is kept. New installs start with the grid.

## Verification

- `swift test -c debug`: 787 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.1.0.dmg`

## Known Limitations

Unchanged from [v2.0.4](RELEASE_NOTES_v2.0.4.md#known-limitations).
