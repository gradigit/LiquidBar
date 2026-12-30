# LiquidBar v2.3.1

LiquidBar v2.3.1 lets menus and popups draw over the bar, and fixes full screen.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## Changed

- **Other apps' menus and popups draw over the bar.** Right-click menus, screenshot
  thumbnails and floating panels used to be cut off behind it. The bar does not react to
  the pointer underneath them.
- **A full-screen window keeps its item when you go back to the desktop.** Click it to
  return.

## Fixed

- The bar stayed over full-screen video in Chrome and other Chromium browsers. It now
  hides on any site, and stays hidden while the video is paused.
- In a full-screen browser that shows its toolbar, the desktop's other items disappeared
  from the bar.
- Chrome's full-screen toolbar could appear as a second item, and **Cmd-Tab** could treat
  it as the window in use.
- Leaving a full-screen window with a swipe could dim its item as if it were minimized,
  and clicking it did nothing.
- Tabs of a full-screen window stay one item.

## Verification

- `swift test -c debug`: 843 tests pass locally. The 36 tests that can open windows run in
  the GitHub checks.
- `scripts/check_headless.sh`, `scripts/check_scope.sh` and `scripts/check_new_window.sh`:
  all checks pass.
- The UI automation suite was not run. Clicking a full-screen window's item from the
  desktop was checked in code and tests, not in an automated run of the real app.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.3.1.dmg`

## Known Limitations

- Picture in Picture and always-on-top windows can cover part of the bar.
- If you go full screen while a video is paused, the bar stays until it plays.
- After LiquidBar restarts, a window that is already full screen gets its item once you
  visit it.
- Otherwise unchanged from [v2.3.0](RELEASE_NOTES_v2.3.0.md#known-limitations).
