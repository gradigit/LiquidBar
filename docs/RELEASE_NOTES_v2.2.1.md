# LiquidBar v2.2.1

LiquidBar v2.2.1 shows unread badges on pinned apps and sets pins apart from your
windows.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

Coming from v2.1.3 or older with pinned apps? They moved: see the
[v2.2.0 notes](RELEASE_NOTES_v2.2.0.md).

## New

- **Unread badges.** A pin shows the same red badge as the app's Dock icon, even when the
  Dock is hidden. Counts above 99 show as 99+, and a badge without a number shows as a
  dot. To turn an app's badge off, use **System Settings > Notifications**.
- **A divider.** A thin line separates pins from your windows.

LiquidBar needs the Accessibility permission it already uses to read badges. It checks
only pinned apps that are running, every two seconds.

## Verification

- `swift test -c debug`: 817 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- The UI automation suite was not run.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.2.1.dmg`

## Known Limitations

Unchanged from [v2.2.0](RELEASE_NOTES_v2.2.0.md#known-limitations).
