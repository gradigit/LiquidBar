# LiquidBar v2.0.3

LiquidBar v2.0.3 makes updating painless: the app installs updates by itself, and
your permissions stay.

## Updating To This Version

This one still has to be installed by hand, and macOS asks for each permission
once more. Later updates need neither.

1. Quit LiquidBar, open the DMG and drag LiquidBar onto Applications.
2. Open it. If macOS blocks it, open **System Settings → Privacy & Security** and
   click **Open Anyway**.
3. Allow Accessibility, Screen Recording and Input Monitoring when asked, then
   quit and reopen LiquidBar.

If a permission looks on but does not work, quit LiquidBar, run these in Terminal
and open it again:

```sh
tccutil reset Accessibility com.gradigit.LiquidBar
tccutil reset ScreenCapture com.gradigit.LiquidBar
tccutil reset ListenEvent com.gradigit.LiquidBar
```

## Changes

- **Install and Relaunch.** Check for Updates now downloads the update, verifies
  it, replaces the app and reopens it. The previous version goes to the Trash. A
  download that fails any check changes nothing.
- **Permissions survive updates.** Every release is now signed with the same
  certificate. Earlier releases looked like a different app to macOS each time,
  so thumbnails, window commands and the switcher stopped working after an
  update even though their permissions still looked on.
- LiquidBar clears its own outdated permission entries when its signature
  changes, so macOS can ask again.
- Cmd-Tab opens on the display you are working on and stays there. It used to
  follow the selected window from display to display.

## Verification

- `swift test -c debug`: 774 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.0.3.dmg`

## Known Limitations

The certificate is LiquidBar's own, not Apple's, and the app is not notarized, so
macOS still warns about a manual download. Otherwise unchanged from
[v2.0.2](RELEASE_NOTES_v2.0.2.md#known-limitations).
