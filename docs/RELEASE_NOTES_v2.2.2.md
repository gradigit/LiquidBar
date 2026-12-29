# LiquidBar v2.2.2

LiquidBar v2.2.2 uses less CPU, shows window previews sooner and keeps tabbed windows in
place across a restart.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## Faster

- **Less CPU.** Checking windows and updating the bar used 45% less CPU than v2.2.1 in a
  repeatable stress test. With automatic item widths and 48 windows, an update took 1.2 ms
  of CPU instead of 19.7 ms.
- **Previews appear sooner.** The first preview after a pause took about 200 ms instead of
  about 350 ms in testing on a busy Mac. Later previews were already fast.
- **Fewer empty Cmd-Tab cards.** The window grid now prepares a thumbnail for up to 24
  windows instead of 8. Those past the first 8 are captured once, so they can be out of
  date. Filling pauses in Low Power Mode.

## Fixed

- **Tabbed windows moved after a restart.** Switching tabs in apps such as Ghostty while
  LiquidBar was closed could move the window's item. It now keeps its place. This starts
  with the second launch of this version, and does not cover a display that shows only
  one window.

## Verification

- `swift test -c debug`: 799 tests pass locally. The 36 tests that can open windows run in
  the GitHub checks.
- `scripts/check_headless.sh`: all checks pass.
- The UI automation suite was not run.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.2.2.dmg`

Battery use, idle CPU and the time until a preview is visible on screen were not compared.

## Known Limitations

Unchanged from [v2.2.0](RELEASE_NOTES_v2.2.0.md#known-limitations).
