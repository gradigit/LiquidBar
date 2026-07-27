# AI Usage Indicators

LiquidBar can show Codex and Claude Code usage as two independent system
indicators. Each indicator uses the provider app icon and the remaining
percentage, participates in the existing drag order, shows quota windows and
reset times on hover, and opens the provider app when clicked. Both are off by
default under **Preferences > Appearance > System Indicators**.

## Codex

The Codex indicator works automatically when the Codex app or CLI is installed
and signed in. LiquidBar queries the official local Codex app-server interface
at startup and every ten minutes. The query runs at utility priority and exits
after the response; LiquidBar does not read or store Codex credentials.

## Claude Code

Anthropic exposes plan usage to local tools through Claude Code's status-line
JSON. LiquidBar accepts only the `rate_limits` object from that payload and
stores a small sanitized snapshot. It does not read Claude OAuth credentials,
Keychain items, transcripts, workspace paths, or browser cookies, and it does
not poll while idle.

For a standard `/Applications` install, add this to `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "\"/Applications/LiquidBar.app/Contents/MacOS/LiquidBar\" --ingest-claude-usage"
  }
}
```

Claude Code updates the snapshot after the first API response in a session and
on subsequent status-line events. If a custom status line already exists, do
not replace it blindly. Feed the same stdin JSON to LiquidBar from the existing
wrapper script, discard LiquidBar's text output, then invoke the existing status
line command. Keep the wrapper and existing script as different files:

```sh
input="$(cat)"
printf '%s' "$input" | "/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --ingest-claude-usage >/dev/null
printf '%s' "$input" | "$HOME/.claude/existing-statusline.sh"
```

Use the actual LiquidBar executable path if the app is installed elsewhere.
The repository's local install helper uses
`~/Applications/LiquidBar.app/Contents/MacOS/LiquidBar` by default.

If the Claude tile still shows unavailable:

1. Enable **Claude Code usage** under **Preferences > Appearance > System
   Indicators**.
2. Confirm the configured `statusLine.command` invokes LiquidBar directly or
   forwards stdin to it from a wrapper. Claude Code supports one status-line
   command, so an unrelated existing command does not feed LiquidBar.
3. Send a Claude Code prompt and wait for its first API response. The
   `rate_limits` object is absent before that response.
4. Confirm `ai-usage-claude.json` exists in LiquidBar's Application Support
   directory. The file contains only the sanitized quota snapshot.
