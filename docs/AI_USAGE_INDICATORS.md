# AI Usage Indicators

[한국어](AI_USAGE_INDICATORS.ko.md)

LiquidBar can show Codex and Claude Code usage as two independent system
indicators. Each indicator uses the provider app icon and the remaining
percentage, participates in the existing drag order, shows quota windows and
reset times on hover, and opens the provider app when clicked. Both are on by
default under **Preferences > Appearance > System Indicators** (from v2.0.0;
off in v1.1.0), and a tile appears only once its service has reported usage, so
nothing shows for a tool you do not use.

## Codex

The Codex indicator works automatically when the Codex app or CLI is installed
and signed in. LiquidBar queries the official local Codex app-server interface
at startup and every ten minutes. The query runs at utility priority and exits
after the response; LiquidBar does not read or store Codex credentials.

Codex also records the account's current rate limits in each
session file under `~/.codex/sessions` at the end of every turn. LiquidBar
watches that folder with FSEvents and reads only the newest `rate_limits`
record from the end of the most recent session file, so the tile updates as
soon as a turn finishes. It reads nothing else from those files: no prompts,
replies or paths. Records written before the last Codex sign-in change are
ignored, so a different account's numbers never appear. The app-server query
remains the fallback and covers usage from other machines.

### Several accounts

If you keep other Codex accounts in folders named `~/.codex-<name>`, hovering
the tile lists `~/.codex` and each named folder with its own usage, or
**Signed out**. The tile follows the account whose turn finished last. These
folders may share one `sessions` folder: LiquidBar matches a turn to its account
by the quota window's reset time, and asks Codex when nothing matches. The named
accounts are read when LiquidBar starts and on hover, at most every five
minutes, or when a turn matches no account.

### Reset times

When a quota window passes its reset time, the tile shows full
quota at that moment instead of a blank, even if no new reading has arrived.
Weekly windows roll forward by a week. Shorter windows start again with your
next request, so their next reset appears once the service reports it.
Readings older than 14 days are not shown.

## Claude Code

Anthropic exposes plan usage to local tools through Claude Code's status-line
JSON. LiquidBar accepts only the `rate_limits` object and stores a small,
sanitized snapshot. It does not read Claude OAuth credentials, Keychain items,
conversation text, workspace paths, or browser cookies, and it does not poll
while idle.

Claude Code also refreshes the status line of idle sessions, which repeats the
usage from that session's last reply. LiquidBar keeps the numbers from the most
recent reply. To date a reply it uses the session's reported API time and the
transcript file's modification date, and it stores only that time and date under
a hashed session name.

### Connect from Preferences

1. Open **Preferences > Appearance > System Indicators**.
2. Click **Connect** beside **Claude Bridge**.
3. Send a Claude Code prompt. Usage appears after Claude Code's next API
   response and status-line update.

LiquidBar installs a local proxy as Claude Code's one status-line command. If a
status line already exists, the proxy passes it the same input and returns its
output unchanged. Disconnecting restores the complete prior `statusLine`
object, including its command, padding, and refresh interval.

The restore record is kept with LiquidBar's local configuration using owner-only
file permissions. It contains only the prior `statusLine` object, not the rest
of Claude Code settings. LiquidBar writes Claude Code settings atomically and
refuses to disconnect over a status line that changed after connection.

The same operations are available from the installed executable:

```sh
"$HOME/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --connect-claude-statusline
"$HOME/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --disconnect-claude-statusline
```

Claude Code reloads status-line settings on the next interaction. A
project-level status-line setting can override the user-level setting managed by
Preferences. If it does, use the manual wrapper below in that project-level
setting. See the official
[Claude Code status-line documentation](https://code.claude.com/docs/en/statusline)
for the payload and settings behavior.

### Advanced Manual Wrapper

Claude Code supports one status-line command. To manage the integration
yourself, feed the same stdin JSON to LiquidBar before invoking the existing
status-line script:

```sh
input="$(cat)"
printf '%s' "$input" | "$HOME/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --ingest-claude-usage >/dev/null
printf '%s' "$input" | "$HOME/.claude/existing-statusline.sh"
```

Keep the wrapper and existing script as different files to avoid recursion.
Use the actual LiquidBar executable path if the app is installed elsewhere.

### Troubleshooting

If the Claude tile still shows unavailable:

1. Confirm **Claude Code usage** is enabled under **Preferences > Appearance >
   System Indicators**.
2. Confirm **Claude Bridge** shows **Connected** or **Waiting for Claude**.
3. Send a Claude Code prompt and wait for its first API response. The
   `rate_limits` object is absent before that response.
4. If a repository defines its own `statusLine`, add the manual wrapper there.
5. Confirm `ai-usage-claude.json` exists in LiquidBar's Application Support
   directory. It contains only the sanitized quota snapshot.
