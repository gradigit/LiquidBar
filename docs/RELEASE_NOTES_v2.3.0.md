# LiquidBar v2.3.0

LiquidBar v2.3.0 opens new windows from the bar and has shorter right-click menus.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## New

- **New windows from the bar.** Right-click an item and choose **New Window**, or
  Shift-click it.
- **Middle-click, your way.** It still closes a window. To open a new one instead, as on
  Windows, change **Preferences > General > Middle Click**. Middle-clicking a pin without
  a window opens its app.
- **Quit an app from the bar.** The app can still ask about unsaved work.

LiquidBar uses the app's own New Window command, found by its English or Korean name. An
app without one just comes to the front, and its menu leaves the command out.

## Changed

- **Shorter right-click menus.** An item's menu is about its window and app. Pinning,
  labels and hiding an app from the bar are under **Options**, as in the Dock.
- **The bar has its own menu.** Right-click empty space, the launcher or a reading for
  LiquidScope, zones, updates, preferences and **Quit LiquidBar**. **Reload config.json** is
  now only in the menu bar icon's menu.
- **Colors** show a swatch, and the current one is checked.

## Fixed

- A menu command could act on another window if the bar changed while the menu was open.
- Right-clicking CPU, memory or usage readings said "Provided by plugin".
- The boxes for renaming windows, tab groups and custom items were always in English.

## Verification

- `swift test -c debug`: 813 tests pass locally. The 36 tests that can open windows run in
  the GitHub checks.
- `scripts/check_headless.sh` and `scripts/check_new_window.sh`: all checks pass.
- The UI automation suite was not run.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.3.0.dmg`

## Known Limitations

- The app decides which display a new window opens on.
- Otherwise unchanged from [v2.2.0](RELEASE_NOTES_v2.2.0.md#known-limitations).
