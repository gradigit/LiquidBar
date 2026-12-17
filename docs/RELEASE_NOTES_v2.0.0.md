# LiquidBar v2.0.0

[한국어 릴리스 노트](https://github.com/gradigit/LiquidBar/blob/v2.0.0/docs/RELEASE_NOTES_v2.0.0.ko.md)

LiquidBar v2.0.0 adds three new things: LiquidScope, a process inspector that
opens from the bar; window management with hotkeys, zones and a zone editor;
and a bar that knows what your coding agents are doing. It also makes the
labeled full-width bar, with window commands on, the default.

## New Features

- **LiquidScope.** Click CPU, GPU or RAM in the bar to open a process
  inspector. It groups processes by app and shows a **Tree** view with
  subtree totals. **Stop Tree** ends a runaway build or browser automation
  run in one step, always behind a confirmation. A storage view estimates
  developer and agent folders.
- **Agent sessions.** Codex and Claude Code sessions appear in LiquidScope's
  sidebar. A dot shows a working session, and you can sort by name, CPU or
  memory. Each session has an overview:
  - status, CPU and memory
  - the folder's Git state and listening ports
  - leftover processes it started
  - disk use of its folder and transcripts
  Press **⌘J** or double-click a session to jump to its tab in Ghostty,
  Terminal or iTerm2.
- **Zones.** Hold Shift while dragging a window to snap it into a zone, and
  add Control to span zones. **Edit Zones on This Display…** in the menu bar
  icon draws zones on the screen itself, with one layout per display.
- **Window commands.** Hotkeys for halves, maximize, reasonable size and
  sending windows between displays, with undo. Thirds, quarters, fourths and
  center can be driven by name. Saved workspaces keep a layout per desktop.
- **A bar sized for 4K.** On dense external displays the bar grows to the
  same physical size as on a 27" QHD, or set a scale per display.
- **Instant closing animations.** A closed window animates out right away,
  whether you middle-click it, press Cmd-W or quit with Cmd-Q.
- **Hover insights.** Hover CPU or RAM for a live chart and the five largest
  consumers, grouped by agent session where known. Option-click a Ghostty or
  Terminal window to pick a tab.
- **Live agent usage.** Codex usage updates as soon as a turn finishes, and
  quota windows roll over at their reset time without a refresh.

## Changed Defaults

New installs now get:

- the labeled full-width bar at the bottom, with clear Liquid Glass
- window commands and zones on (turn them off in **Preferences → Windows**)
- Codex and Claude usage tiles on. A tile appears only once its service has
  reported usage, so nothing shows for a tool you do not use.

Existing configurations keep their saved choices.

## Window And Display Stability

- Cmd-Tab is caught with a HID-level event tap, so Screen Sharing cannot
  forward it to the remote Mac. It falls back to the session tap when the HID
  tap is unavailable.
- Window layouts survive display reconnects, and taskbar drag reordering at
  the bar's edges is fixed.
- Close detection uses a WindowServer close watch, so reported closes are
  confirmed before they animate and false closes are withdrawn.
- Optional full-screen visibility can keep the bar visible except for
  full-screen media.
- Bar items expose their accessibility elements, so VoiceOver and automation
  can read them.

## Performance

- The bar applies a snapshot only when it changes.
- Idle and per-event overhead in background services is lower.
- The switcher's prewarm capture load is reduced, and thumbnail delivery is
  fixed.

## Privacy And Trust

LiquidScope reads process information only for your own user, without
privilege escalation. For agent attribution it reads:
- two session ID variables from likely agent processes
- Claude Code's local launch records
- Codex's local state store, read-only

A session overview also reads:
- a transcript's size, never its contents
- the session folder's Git state, with optional locks and the repository's
  file-system monitor hook off
- listening ports, from kernel socket metadata

It logs and uploads none of this. The bundled LiquidScope helper carries the
Apple Events entitlement only to select a session's terminal tab when you ask;
macOS asks for Automation permission the first time. Zone snapping watches
mouse button and modifier-key events to detect a Shift-drag and never records
keystrokes. See [`SECURITY.md`](../SECURITY.md).

## Distribution

The attached DMG is an unsigned/ad-hoc build. macOS Gatekeeper may warn because
Developer ID signing and notarization are not enabled yet. Official artifacts
and update metadata are published only from:

https://github.com/gradigit/LiquidBar/releases

## Requirements

- macOS 26 or newer
- Swift 6.2 or newer for source builds

## Validation

- `swift test -c debug`: 752 tests passed across 73 suites
- `./scripts/check_headless.sh`: 30 checks passed
- `./scripts/check_scope.sh` and `./scripts/check_scope_view.sh`: passed
- GitHub Actions `swift test -c debug` on `macos-26`: passed
- Release app bundle and DMG built with `LIQUIDBAR_CODESIGN_IDENTITY=-`
- `codesign --verify --strict --verbose=2 build/release/LiquidBar.app`
- `hdiutil verify build/release/LiquidBar-2.0.0.dmg`

## Known Limitations

- Developer ID signing and notarization are still pending.
- Window layout memory remains opt-in and experimental. Some third-party apps
  expose incomplete or delayed Accessibility geometry during display changes.
- Sidebar mode, provider plugins, and per-Space pinning remain experimental.
- LiquidScope selects the exact tab in Ghostty, Terminal and iTerm2 only.
  Other terminal apps are brought to the front, and sessions inside tmux have
  no terminal jump.
- Agent attribution and usage depend on local records that Codex and Claude
  Code may change in future releases.
