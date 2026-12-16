# Workspaces and zones · 2026-12-13

[Spaceman](https://github.com/Jaysce/Spaceman) shows the current Space in context on each display and supports short names. A useful follow-up for LiquidBar is a compact named layout indicator per display, with a switcher on click. A LiquidBar layout and a macOS Space have different lifetimes. Keep their labels distinct.

[PowerToys FancyZones](https://learn.microsoft.com/en-us/windows/powertoys/fancyzones) pairs modifier-assisted dragging with custom targets and spacing. [PowerToys Workspaces](https://learn.microsoft.com/en-us/windows/powertoys/workspaces) captures groups of applications and their positions. LiquidBar keeps the active grid independent of window identities. An optional snapshot restores eligible open windows on connected displays. It stores geometry and identifiers locally, omits document titles, and avoids guessing between multiple instances after relaunch.

The editor and overlay use the same top-left grid. Snap uses placement bounds and a point-based gap. The editor shows grid cells schematically. A few points of pointer motion alone cannot trigger a snap. A change in window origin with stable size is required. The overlay uses glass only for labels and reuses hit areas until the pointer changes displays.

Console tests cover coordinate conversion, spacing, movement vs resize, persistence, ambiguous and exact matches, and shortcut geometry. Foreground checks still needed include Shift release cancellation, app-specific minimum sizes, multi-display dragging, undo after a real restore and overlay cost in WindowServer.

## Desktop indicators and optional launch

[Spaceman's observer](https://github.com/Jaysce/Spaceman/blob/main/Spaceman/Helpers/SpaceObserver.swift) responds to workspace notifications and queries managed displays. LiquidBar uses the existing Space-change recovery callbacks, reading the com.apple.spaces preferences via Foundation. This avoids a private framework dependency. Preference data is undocumented and may lag. Keep this path independent from fullscreen visibility and per-Space pinning. Display UUID plus desktop UUID (or managed ID for the unnamed first Space) selects the saved layout. Fullscreen entries are excluded from numbering.

Explicit restore can request missing applications once per bundle ID, skipping disconnected destinations. The editor waits for visible windows with a finite retry sequence and cancels placement if display or desktop state changes during launch. Automatic layout selection never invokes restore.

## Local background samples

Measured with `python3 scripts/measure_bar.py` on the active desktop. CPU is the share of all logical CPU time and memory is median physical footprint.

| Build | Seconds | LiquidBar CPU | LiquidBar MiB | WindowServer CPU |
| --- | ---: | ---: | ---: | ---: |
| 64 | 20 | 0.105% | 34.3 | 3.007% |
| 65 after launch | 20 | 0.185% | 32.3 | 3.720% |
| 65 follow-up | 40 | 0.162% | 32.3 | 3.298% |

Desktop activity was uncontrolled. These samples do not establish a causal regression or quantify Shift-drag rendering. The console check found one display with two desktop entries and exercised synthetic display overrides, missing app filtering, offscreen badge rendering and layout preview generation.
