# LiquidBar v2.2.0

LiquidBar v2.2.0 gives pinned apps their own end of the bar, and stops items from
jumping when you switch tabs.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

**If you already have pinned apps:** they now show on your main display only, as icons on
the left. Right-click one and choose **Show on All Displays** or **Show Label** to change
that.

## Pinned Apps

- Pins sit together at the left end of the bar, as icons. Hover one for its name. To move
  them to the right end, use **Preferences > Apps > Pinned Apps Side**.
- When its app is open, a pin holds one of its windows, with the usual highlight, preview
  and right-click actions. The app's other windows stay in the bar as usual, so pins never
  move. If the pinned window closes, the pin takes the app's next one.
- A dot marks apps that are running. Click any other pin to open its app.
- Each pin stays on the display where you added it, in the order you drag it to. If that
  display is disconnected, the pin waits on the main display until it returns.
- Right-click a pin for **Show Label** and **Show on All Displays**.

## Fixed

- Switching tabs in Ghostty, Terminal or Finder no longer moves the window's item to
  another place on the bar.
- A Notification Center window could appear on the bar and stay there.

## Verification

- `swift test -c debug`: 814 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- The UI automation suite was not run, and pins were not tested by unplugging a real
  display.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.2.0.dmg`

## Known Limitations

- macOS can swap two identical monitors after a reconnect, and their pins swap with them.
- Otherwise unchanged from [v2.1.1](RELEASE_NOTES_v2.1.1.md#known-limitations).
