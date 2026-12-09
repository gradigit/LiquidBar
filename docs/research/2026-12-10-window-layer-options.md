# Window layer: extend LiquidBar, fork Spaceman, or replace Raycast?

**2026-12-10.** Read-only code review of LiquidBar (`b26e6ae`, 2026-12-02) and Spaceman (`github.com/anomalyco/spaceman`, `0efe8a6` = v0.3.11+13, 2026-12-09, cloned locally). Nothing was built or run. Runtime behaviour on the user's Mac is not yet measured.

## Answer

Don't fork Spaceman. Fix and extend LiquidBar's existing layout memory first, starting with a measured dock/undock cycle. The user's problem is windows that move or resize when two external displays come and go several times a day. LiquidBar already has a layout memory for exactly that, and it is on in the user's config. It is probably failing on specific gaps, and LiquidBar's own taskbar adjustment may be causing part of the resizing.

## LiquidBar today

- **Two code paths move other apps' windows:**
  - **"Adjust windows for taskbar"**: shrinks or moves any window that overlaps the bar (`AccessibilityService.swift:507-641`).
  - **Layout-memory restore**: puts saved frames back (`:787-844`).
- **The test machine's `config.json`** (checked 2026-12-10):
  - `adjust_windows_for_taskbar: true`
  - `experimental_window_layout_memory_enabled: true`
  - `performance_logging_enabled: false`
- **What a reconnect triggers:**
  - A 30 s pause on adjustment.
  - Restore passes at 6, 10, 16, 24 and 36 s.
  - A restore clamps to the full display, not the area above the bar, so adjustment can shrink the restored window again afterwards.
- **Gaps in layout memory:**
  - The snapshot is kept in memory only, so a LiquidBar restart loses it.
  - Only on-screen windows on the current Space are saved (`.optionOnScreenOnly`).
  - The pre-change snapshot is taken only if the display callback arrives within 0.25 s; otherwise it falls back to one up to 20 s old.
  - Dragging a window during recovery cancels it.
  - A restore that fails verification is not retried.
  - Windows that an app recreates with a new ID and a non-unique title are lost.
- **Restore diagnostics** (`window_layout_memory_restore_pass`) are only logged with performance logging on.
- **History:** about 8 commits in July 2026 targeted reconnects. Nothing display-related has changed since.
- **What a window-command feature would need:**
  - Present today: window-moving code, window identity matching, keying by display UUID, and 689 tests.
  - Missing: a multi-hotkey registry (`HotkeyMonitor` handles one binding), snapping, a launcher or search, and a CLI for commands.

## Spaceman

- **What it is:** a full tiling window manager in Rust, MIT licensed, about 162k lines plus a 43k-line menu-bar app.
- **Workspaces:** it uses its own, like AeroSpace, and hides inactive windows by parking them off-screen.
- **Permissions:** Accessibility only, plus a few private SkyLight calls looked up at runtime.
- **Tests:** 2,266, including multi-display ones.
- **Activity:** essentially one maintainer plus a bot, with about 11 releases in two weeks.
- **Display handling:** polled every 1–5 s, with no display-change callback. Tiled windows come back by construction because tiles are recomputed from the split tree. Each display remembers, by UUID, which workspace it last showed. Floating windows have no per-display-setup frame memory. With `per_display_workspaces`, windows from an unplugged display fold into the main display, and nothing moves them back.
- **No AI, launcher or command palette.** Its ⌘Tab "desk switcher" lab overlaps with LiquidBar's switcher.
- **Fit:**
  - Porting is unrealistic: about 100k lines of tightly tested runtime.
  - Embedding over FFI fights its main loop, state files and hotkeys.
  - Running it alongside means it owns every window move. Raycast snapping would be undone on the next retile, and LiquidBar would see parked windows as off-screen. Its README warns against running two window managers.
  - It solves the display problem only if the user switches to tiling for everything.
- **Ideas worth borrowing:**
  - remembering per-display state by UUID;
  - recovering windows stranded off-screen;
  - ignoring window frames seen mid-animation;
  - settle delays before acting.

## Next steps

1. **Measure.** Turn on `performance_logging_enabled`, run two or three real undock/redock cycles, and read the restore outcomes. Then repeat with `adjust_windows_for_taskbar: false` for a day to see whether LiquidBar itself causes part of the shifting.
2. **Fix what the logs show.** Likely candidates:
   - save snapshots to disk;
   - retry failed restores;
   - clamp restores to the area above the bar;
   - widen the 0.25 s capture window;
   - cover other Spaces and minimized windows.
3. **Only then build commands.** Add a hotkey registry plus snap and layout commands in LiquidBar to replace Raycast's window hotkeys. Then add an AI command layer that calls those same functions.
4. **Decide later on Raycast and tiling.** Replacing Raycast is a separate decision, once the window layer is solid and the list of Raycast features used daily is known. Tiling is worth revisiting only if the user wants it for its own sake.
