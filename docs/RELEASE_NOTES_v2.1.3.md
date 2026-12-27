# LiquidBar v2.1.3

LiquidBar v2.1.3 fixes wrong usage numbers for Claude and Codex, and lists every Codex
account when you hover its tile.

## Updating

From v2.0.3 or later, choose **Check for Updates**, then **Install and Relaunch**.
From an older version, follow the steps in the
[v2.0.3 notes](RELEASE_NOTES_v2.0.3.md#updating-to-this-version) once, using this
release's DMG.

## Fixed: Claude Usage Jumping to an Old Number

Open Claude Code sessions keep repeating the usage from their own last reply, even after
days of sitting idle. LiquidBar took each repeat as new, so the tile could show far more
left than you really had. It now keeps the numbers from the most recent reply.

## Codex Accounts

These apply if you keep other Codex accounts in `~/.codex-<name>` folders.

- Hovering the Codex tile lists each account with its own usage and reset times, like the
  Claude tile. Accounts that are signed out say so.
- When accounts share one sessions folder, one account's usage no longer appears as
  another's.
- The tile follows the account you used last.

See [AI Usage Indicators](AI_USAGE_INDICATORS.md) for how readings are matched and what is
stored.

## Verification

- `swift test -c debug`: 798 tests pass.
- `scripts/check_headless.sh`: all checks pass.
- The UI automation suite was not run.
- Built with `LIQUIDBAR_CODESIGN_IDENTITY=release`
- `hdiutil verify build/release/LiquidBar-2.1.3.dmg`

## Known Limitations

Unchanged from [v2.1.1](RELEASE_NOTES_v2.1.1.md#known-limitations).
