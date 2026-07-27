# LiquidBar v1.1.0

[한국어 릴리스 노트](https://github.com/gradigit/LiquidBar/blob/v1.1.0/docs/RELEASE_NOTES_v1.1.0.ko.md)

LiquidBar v1.1.0 is a feature and stability release for the open-source macOS
taskbar and window switcher. It expands the taskbar's high-window-count behavior,
adds optional AI usage indicators, and hardens the window, display, fullscreen,
and thumbnail paths used during daily multi-display work.

## New Features

- Adds a capacity-aware taskbar overflow shelf. Focused windows and pinned
  system indicators remain directly reachable while excess window items move
  into a dedicated shelf instead of shrinking into an unreadable row.
- Adds independent, reorderable Codex and Claude Code usage indicators. Each
  tile shows the remaining percentage, exposes quota windows and reset times on
  hover, and opens the corresponding app when clicked.
- Adds a reversible Claude Code status-line bridge managed from Preferences.
  LiquidBar preserves an existing status-line command, forwards its input and
  output unchanged, and restores the complete prior setting on disconnect.
- Adds compact system-indicator layouts, stable tabular values, descriptive
  tooltips, custom colors, and improved drag behavior.

## Window And Display Stability

- Improves fullscreen detection for Safari video, browser controls, elevated
  surfaces, and transient overlays so the taskbar stays hidden when it should
  without disappearing for unrelated effects.
- Hardens display reconnect handling and the opt-in window layout memory path
  against delayed topology changes, shifted display origins, stale snapshots,
  and duplicate restore attempts.
- Improves window identity and surface filtering for browser find controls,
  preview surfaces, tooltips, stale replacement windows, and other auxiliary
  compositor surfaces.
- Keeps hidden windows available when configured, keeps selection highlights
  synchronized during drag, and makes close interactions update promptly.

## Performance And Reliability

- Bounds taskbar overflow and thumbnail work so high window counts do not create
  an unbounded row or unbounded preview retention.
- Prunes closed-window thumbnails and stale queued work from switcher, hover,
  group-preview, and prewarm paths.
- Reduces unnecessary renderer synchronization and preserves retained AppKit/Core
  Animation state across unchanged updates.
- Adds privacy-safe diagnostics and expanded regression coverage for display
  recovery, fullscreen suppression, window classification, thumbnail lifecycle,
  system indicators, and taskbar overflow.

## Privacy And Trust

Codex usage is requested from the local Codex app-server session. Claude usage
arrives through Claude Code's local status-line payload. LiquidBar stores only a
small sanitized quota snapshot; it does not read or store OAuth credentials,
API keys, Keychain entries, transcripts, workspace paths, prompts, or browser
cookies. Both AI indicators are optional and disabled by default.

The release remains open source, including the permission-sensitive window and
input paths, the release builder, and the Claude bridge. See
[`SECURITY.md`](../SECURITY.md) and
[`docs/AI_USAGE_INDICATORS.md`](AI_USAGE_INDICATORS.md).

## Distribution

The attached DMG is an unsigned/ad-hoc build. macOS Gatekeeper may warn because
Developer ID signing and notarization are not enabled yet. Official artifacts
and update metadata are published only from:

https://github.com/gradigit/LiquidBar/releases

## Requirements

- macOS 26 or newer
- Swift 6.2 or newer for source builds

## Validation

- `swift test -c debug`: 594 tests passed across 62 suites
- `LIQUIDBAR_RUN_ID=release-v1.1.0-20260727 ./scripts/run_all_tests.sh`
  completed the SwiftPM pass with 594 tests across 62 suites. The XCUITest
  runner was blocked before execution by a canceled local authentication
  request and was skipped for this release at maintainer direction.
- `./scripts/perf_pipeline_selftest.sh`: passed
- Release app bundle and DMG build with `LIQUIDBAR_CODESIGN_IDENTITY=-`
- `codesign --verify --strict --verbose=2 build/release/LiquidBar.app`
- `hdiutil verify build/release/LiquidBar-1.1.0.dmg`
- Live visual QA against the installed release-mode app

## Known Limitations

- Developer ID signing and notarization are still pending.
- Window layout memory remains opt-in and experimental. Some third-party apps
  expose incomplete or delayed Accessibility geometry during display changes.
- Sidebar mode, provider plugins, and per-Space pinning remain experimental.
- Codex and Claude usage indicators depend on local integration payloads that
  their respective applications may change in future releases.
