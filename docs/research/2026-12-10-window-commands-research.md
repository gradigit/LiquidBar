# Window commands and display reconnect: research

**2026-12-10.** Research for the brief in `2026-12-10-window-commands-brief.md`. It builds on the code review in `2026-12-10-window-layer-options.md`.

What it covers:
- LiquidBar at `b26e6ae`, read in this session.
- External tools, read from shallow clones. Commits are listed in the Sources section.
- Apple docs, accessed 2026-12-10.

Nothing was built or changed, and the user's config was not touched. Confidence labels: **verified** means read in source or docs; **single-source** means one non-Apple source; **inferred** means a conclusion from code reading that has not been tested at runtime.

## Answer

1. **Reconnect has concrete bugs in LiquidBar's own restore code.** Three are visible in the source and fit the symptom "windows resize and shift"; all three are inferred, not yet observed at runtime. The fourth is a risk that only a measurement can settle.
   - **(a) Write order:** restore sets size, then position. Every mature tool sets size, then position, then size again. Size first, while the window is still on the laptop, likely gets clamped to the laptop screen.
   - **(b) Drag wipes the memory:** dragging any window within 36 s of *undocking* deletes the whole saved layout.
   - **(c) Restore ignores the bar:** the restore target is fitted to the full display, so taskbar adjustment shrinks it again afterwards.
   - **(d) Display identity:** two identical monitors may come back with new or swapped UUIDs. Restore then either refuses to run or puts windows on the wrong monitor.
2. **Snapping should copy Rectangle's model:**
   - Remember, per window, the frame read back after each snap.
   - Count a press as a repeat only when the current frame equals that stored frame.
   - Step through the configured sizes, starting at ½.
   - Compute the usable area as the visible frame minus the bar.
3. **Display order should come from geometry:** top band first, then left to right. That is Rectangle's default and close to AeroSpace's. NSScreen order should not be used.
4. **Hotkeys:** all the GUI tools use Carbon `RegisterEventHotKey`, which LiquidBar already uses for one binding. Only skhd uses an event tap, and Secure Input blocks event taps.
5. **Idle cost:** measured once while the user was working, laptop only. It is low on wakeups and moderate on CPU; a clean idle baseline is still needed (see below).

## 1. LiquidBar today: reconnect path (verified by reading the code)

**Flow at `b26e6ae`:**
- `DisplayReconfigurationObserver` gets the begin callback. It sets a 30 s gate that blocks taskbar adjustment (`DisplayReconfigurationObserver.swift:30-31`).
- On the main actor, `handleDisplayReconfiguration` takes a live snapshot only if the callback arrived within 0.25 s (`EventLoop.swift:5210-5227`).
- A snapshot is skipped when only one display is active (`WindowLayoutMemoryService.swift:192-202`).
- Otherwise the "stable snapshot", refreshed at most every 20 s from the poll loop, is the fallback (`EventLoop.swift:5548-5576`).
- `handleScreenParametersChanged` schedules restore passes at 6, 10, 16, 24 and 36 s (`EventLoop.swift:429, 5475-5525`).

**Findings:**

| # | Finding | Where | Status |
|---|---|---|---|
| L1 | Restore calls `setAXSize`, then `setAXPosition`, with no second size write. A window going from the laptop (1710×1112 pt, visible height 1074 pt, read via `NSScreen` on 2026-12-10) to a QHD display (1440 pt tall) is likely clamped to the laptop screen while it is resized. A wrong final size counts as `.verificationFailed`, which is marked *completed* and never retried. | `AccessibilityService.swift:822-823`, `:766-773` | Code verified; the clamping is inferred, but it is the reason Rectangle, AeroSpace, yabai and Silica all write size → position → size (see §2) |
| L2 | Undocking also starts the 36 s restore sequence. While the externals are gone, every pass fails with `missing_displays`. A drag seen during that time runs `cancelWindowLayoutMemoryRestoreForUserDrag`, which runs `clear()`, which deletes the snapshot. Undocking and then moving any window on the laptop within 36 s leaves nothing to restore at redock. | `EventLoop.swift:5262-5269, 5535-5546`; `WindowLayoutMemoryService.swift:415-418` | Code verified; not yet observed |
| L3 | Restore fits windows inside the full display bounds, not the area above the bar. Taskbar adjustment shrinks them again once its 30 s gate ends. | `AccessibilityService.swift:880-900` | Verified (already in the review) |
| L4 | Restore needs every snapshot display UUID to be present, and display frames compatible in size and aspect. If the external monitors return with new UUIDs, restore stops with `missing_displays`. If their UUIDs swap, every window lands on the other monitor. | `WindowLayoutMemoryService.swift:436-458` | Code verified; whether UUIDs change is unknown (see §3) |
| L5 | Snapshots are taken with `.optionOnScreenOnly`, so they cover the current Space only. They live in memory only. | `AccessibilityService.swift:643-646` | Verified (already in the review) |
| L7 | Stuck recovery. While a snapshot is recovery-pending, `captureCurrentLayout` returns before capturing (`WindowLayoutMemoryService.swift:180-191`), ahead of the 30-minute max-age check. The final restore pass ends recovery only on `partial`/`attempted` (`EventLoop.swift:5506-5511`). After a redock that stays `missing_displays` (for example monitors back under new UUIDs) or `incompatible_display_geometry`, layout memory never captures again until LiquidBar restarts. In a dock log this shows as no `mode=stable_refresh` capture line after the redock. | as cited | Code verified; not yet observed |
| L6 | Restore info lines go to `Log.event.info`. macOS does not keep info-level logs, and `log show --last 1d` for `com.liquidbar` returned 0 lines. There is no history of past dock cycles. | `Log.swift`; command run 2026-12-10 | Verified |

**How to measure without touching the user's config:** run `log stream --level debug --predicate 'subsystem == "com.liquidbar"'` across a real undock/redock. Debug level is needed: zero-completion passes and "kept existing snapshot" are logged at `.debug`. No existing line logs display UUIDs, so a separate read-only listing of each display's ID, UUID, serial and bounds per cycle is needed to settle L4. `performance_logging_enabled` adds the `window_layout_memory_restore_pass` diagnostics on top, but changing it needs the user's OK.

**Taskbar adjustment and Raycast cycling (inferred):** taskbar adjustment shrinks any window whose bottom edge passes the bar by more than 1 pt (`WindowAdjustmentPlanner`, tolerance 1.0, `AccessibilityService.swift:357-430`). Rectangle detects a repeat by exact frame equality (§2, R1). If Raycast works the same way, which is undocumented, LiquidBar's shrink makes every press look like a first press. That matches the symptom.

## 2. Snapping, cycling and hotkeys in other tools (verified in source)

Rectangle `99bfa54` (2026-12-07):

| # | Fact | Source |
|---|---|---|
| R1 | A press counts as a repeat only if it is the same action **and** the window's current frame `==` the stored rect. There is no tolerance. | `Managers/WindowManager.swift:222-242`; `WindowCalculation/WindowCalculation.swift:68-73` |
| R2 | The stored rect is the frame read back from AX *after* the move. Apps that snap to a grid (terminals) still cycle. | `Managers/WindowManager.swift:403-408, 441-450` |
| R3 | History is keyed by CGWindowID: `{action, rect, count}`. The first press gives ½; after that the index is `count % n` over the sizes, so ½ → ⅔ → ⅓ by default. The size set is configurable from {¼, ⅓, ½, ⅔, ¾}. | `WindowAction/WindowHistory.swift:13-33`; `WindowCalculation/RepeatedExecutionsCalculation.swift:19-47`; `CycleSize.swift:5-48` |
| R4 | Repeat modes: resize (default), acrossMonitor (Left Half pressed again moves to the previous display's right half), cycleMonitor, and others. | `Config/SubsequentExecutionMode.swift`; `LeftRightHalfCalculation.swift:18-107` |
| R5 | Usable area: `visibleFrame` corrected for the Dock, minus Stage Manager, minus per-edge "screen edge gaps". The docs give dock or menu-bar replacements as the use case. | `General/ScreenDetection.swift:283-308, 456-523`; `TerminalCommands.md:531-552` |
| R6 | Display order: default `yThenMinX`, i.e. horizontal bands top-first, then minX. Next/previous wraps around. | `General/ScreenDetection.swift:94-161` |
| R7 | Moving to another display works per axis. An edge within 4 pt + gap stays on that edge. Touching both edges spans the destination. Otherwise the size is kept and the centre keeps its relative position; the window is cut to fit if it is too large. | `WindowCalculation/DisplayTransfer.swift:5-74` |
| R8 | Frame writes: size → position → size, with a best-effort fallback. Moves across displays re-check after 25 ms. `AXEnhancedUserInterface` is turned off during the writes. | `General/AccessibilityElement.swift:172-233`; `Managers/WindowManager.swift:303-307` |
| R9 | Hotkeys: MASShortcut, which uses Carbon `RegisterEventHotKey` and fires on key-down. | `Managers/ShortcutManager.swift`; MASShortcut `MASHotKey.m:21` |

**The same size → position → size order elsewhere:**

| Tool | Version | Notes | Source |
|---|---|---|---|
| AeroSpace | `9638620` | Turns `AXEnhancedUserInterface` off; per-app async threads; a newer frame job cancels a pending one; global AX timeout 1 s | `tree/MacApp.swift:172-179, 534-559`; `initAppBundle.swift:15-16` |
| yabai | `b96339d` | Same order, inside its `AX_ENHANCED_UI_WORKAROUND` macro | `src/window_manager.c:731-762` |
| Amethyst / Silica | `447338e` / `09353df` | Same order | `SIAccessibilityElement.m:191-226` |

**Hotkey registration:** AeroSpace (soffes/HotKey) and Amethyst (KeyboardShortcuts) use Carbon; Amethyst fires on key-*up*. skhd uses an event tap, and Secure Input blocks it (Apple TN2150).

**Raycast** (manual.raycast.com/window-management, undated, single source): it documents that Left/Right Half "cycle through different window sizes or even move between screens", plus window and screen gaps. Cycle sizes, the repeat rule, display ordering and per-edge padding are **not documented**.

**macOS 15.0** rejected `RegisterEventHotKey` combinations with only ⌥ or ⇧; Apple said it was fixed in 15.2 (developer.apple.com/forums/thread/763878, Sep–Nov 2024). The user's combinations all include ⌘, so this does not apply.

## 3. macOS reconnect behaviour and other tools

| # | Fact | Confidence | Source |
|---|---|---|---|
| M1 | Before a change, the callback runs once per online display with the begin flag; after it, once per added, removed or online display, with state up to date. | verified | developer.apple.com/documentation/coregraphics/cgdisplayreconfigurationcallback |
| M2 | WindowServer waits up to about 0.25 s for replies to the begin notification. | single-source (Hammerspoon `libscreen_watcher.m:72`, 2014 log) | — |
| M3 | Reading window positions in the begin callback is "not fast enough"; the author fell back to polling. | single-source (Memmon issue #11, 2023) | github.com/relikd/Memmon/issues/11 |
| M4 | A `CGDirectDisplayID` is stable only until restart and depends on I/O Kit position. `CGDisplaySerialNumber` can be 0. The UUID function documents no stability guarantee. | verified | Apple docs for CGDirectDisplayID, CGDisplaySerialNumber, CGDisplayCreateUUIDFromDisplayID |
| M5 | UUIDs "usually stay the same" but can change when external screens wake in a non-deterministic order. | single-source (displayplacer README:35-40) | — |
| M6 | macOS can restore identical monitors in swapped positions. | single-source (Plugable KB, updated 2026-10-05) | — |
| M7 | This Mac's WindowServer plist has at least 4 different UUIDs recorded for 2560×1440 externals. | low (the plist format is undocumented, and the external monitors were not attached so these cannot be tied to them) | `/Library/Preferences/com.apple.windowserver.displays.plist` |
| M8 | No studied tool restores *floating* frames on reconnect: yabai, AeroSpace and Amethyst retile, and Rectangle does nothing. Only Memmon (keyed by screen count, unverified, no persistence) and Spaceman (verify with 64 pt tolerance, at most 3 retries, rejects mid-animation frames, persists to disk) do. | verified in source | yabai `event_loop.c:1103-1135`; AeroSpace `Monitor.swift:26-103`; Rectangle `SnappingManager.swift:268-273`; Memmon `main.swift`; spaceman `src/app/parking.rs`, `displays.rs` |
| M9 | AeroSpace identifies monitors by their top-left corner, not UUID, and sorts by minX, then minY. Spaceman uses the UUID and labels identical twins "left"/"right" by position. | verified | AeroSpace `Monitor.swift`, `MonitorInfo.swift:113-115`; spaceman `src/macos/displays.rs:161-210` |

**What this means for LiquidBar (inferred):**
- Treat the begin callback as "freeze the continuously refreshed cache", not as the moment to capture. LiquidBar half does this already.
- Identify a display by UUID, with a fallback to its size plus its position relative to the built-in display. That covers re-minted or swapped monitor UUIDs.
- Store frames relative to each display's visible frame, because the global origin moves when the primary display changes.

## 4. Speed and idle cost (measured)

Measured 2026-12-10, around 06:00 KST. Laptop display only, LiquidBar PID 48320, up for 3 days.
- **Last 60 s** (`top -l 31 -s 2`): 2.3 % CPU on average and 0.38 idle wakeups per second.
- **Since launch:** 100 min of CPU over 74 h, about 2.2 % on average.

The user was working during the 60 s sample (Claude Code active, CPU/RAM/AI indicators refreshing every 1 s), so this is not a clean idle baseline. The poll timer runs every 0.2 s with 20 % tolerance (`EventLoop.swift:186-188, 815-826`).

Still to measure:
- idle CPU with nothing changing on screen, docked and undocked;
- CPU with system indicators off, to separate out their cost;
- hotkey-to-frame latency, which needs a timing hook in the new command path.

## Sources

**Clones** were shallow and temporary; to re-check, clone these commits again.

| Repo | Commit | Date |
|---|---|---|
| Rectangle | 99bfa54 | 2026-12-07 |
| MASShortcut (rxhanson fork) | 30e95b6 | — |
| Amethyst | 447338e | 2026-11-21 |
| Silica | 09353df | — |
| KeyboardShortcuts | 772133d | — |
| AeroSpace | 9638620 | 2026-12-09 |
| HotKey | v0.2.1 | — |
| yabai | b96339d | 2026-12-03 |
| skhd | a7105d5 | — |
| Hammerspoon | f392895 | 2026-11-22 |
| Memmon | 096a8f4 | 2026-04-09 |
| displayplacer | c23026e | 2024-05-29 |
| Spaceman (github.com/anomalyco/spaceman) | 0efe8a6 | 2026-12-09 |

**Apple:**
- CGDisplayReconfigurationCallBack
- NSApplication.didChangeScreenParametersNotification
- NSScreen.screens
- CGDirectDisplayID
- CGDisplaySerialNumber
- CGDisplayCreateUUIDFromDisplayID
- CGEvent.tapCreate
- TN2150 (Secure Event Input)
- Forum thread 763878

**Other:**
- https://manual.raycast.com/window-management
- https://github.com/relikd/Memmon/issues/11
- Plugable KB (monitors swapping on macOS)
- https://github.com/nikitabobko/AeroSpace/issues/2173

## Follow-up: fixes made (2026-12-10, uncommitted)

All 697 tests pass with `swift test -c debug`. The tests cover the pure logic only. Not yet shown: a real app reaching full QHD height, the `EventLoop` wiring, and a real dock cycle.

| Finding | Change | Test |
|---|---|---|
| L1 | Restore now writes size → position → size, via `AccessibilityService.applyFrameSizePositionSize`. Completion policy is unchanged: a failed verification is still not retried, on purpose (see `docs/ARCHITECTURE.md`). | `frameWriteSetsSizeThenPositionThenSizeAgain`, `frameWriteCountsResizeWhenOnlyTheSecondSizeWriteSucceeds` |
| L2 | `clearAfterUserDrag` keeps the snapshot while fewer displays are connected than it was captured on. | `userDragKeepsSnapshotWhileItsDisplaysAreDisconnected` |
| L3 | With taskbar adjustment on, restore fits windows inside `windowPlacementBoundsByDisplayId`: the display minus the panel and the menu bar. | `restoreTargetStaysInsidePlacementBoundsAboveTheBar`, `restoreTargetIgnoresPlacementBoundsOutsideTheDisplay`, `placementBoundsTrimTheMenuBar`, `placementBoundsAreRekeyedByDisplayUUID` |
| L7 | The final pass discards a snapshot that can never apply: it reports `missing_displays` or `incompatible_display_geometry` while as many displays as it had are connected. | `unreachableSnapshotIsDiscardedOnlyWhenAllDisplaysAreBack` |

L4 is not fixed. It still needs the display-identity data from a real dock cycle.

## Live check: displays and window commands (2026-12-10, docked)

**Displays.** The two externals are **different models**, so the identical-monitor UUID risk (L4) is low for this setup.

| Display | Model | Serial | Position | UUID |
|---|---|---|---|---|
| Main external, QHD | model A | nonzero | (0, 0), 2560×1440 | (redacted) |
| Left external, QHD | model B | nonzero | (−2560, 0) | (redacted) |
| Built-in | — | — | (0, 1440), 1710×1112 | — |

Both external UUIDs match entries already in the WindowServer plist (M7), which points to stable UUIDs for these monitors. This comes from one docked state; it has not been checked across reconnects.

**Window commands on the installed build.** Hotkeys were triggered with synthetic System Events keystrokes.
- **Left Half (⌃⌥←) ×4, TextEdit on the main external display:** widths 1280 → 1707 → 853 → 1280, y = 30, height 1378. The bottom edge is at 1408 = 1440 − 32 pt bar.
- **Top Half ×3, Maximize, Reasonable Size:** these acted on the frontmost app's focused window (an app window on the built-in display). Frames came out as designed:
  - Top Half: half 1710×521 → right quarter → left quarter;
  - Maximize: 1710×1042 at y = 1478;
  - Reasonable Size: 1026×729, centred.
- **Time from command start to the frame read back:** 2.6–10.7 ms per command, from the `Window command … ms=` log lines. This does not include Carbon's hotkey dispatch.
- **Send left/right:** not exercised yet.
