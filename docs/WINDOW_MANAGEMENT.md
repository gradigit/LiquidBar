# Window Management

[한국어](WINDOW_MANAGEMENT.ko.md)

> **Next release.** Window commands, zones, Shift-drag snapping and desktop
> layouts are on `main` and not yet in the v1.1.0 download. Build from source
> to try them.

LiquidBar can place windows with hotkeys, snap them into zones while you drag,
and keep a layout per display and desktop. All of it needs **Accessibility**
permission. It is on by default; turn it off with **Enable window command
hotkeys** in **Preferences → Windows**. Configs saved by earlier builds keep
their setting.

## Window commands

**Enable window command hotkeys** in **Preferences → Windows** is on by
default. Number your displays there. Commands act on the focused window and keep it above the bar.

| Command | Default shortcut | Repeated presses |
| --- | --- | --- |
| Left half | `⌃⌥←` | ½ → ⅔ → ⅓ of the width |
| Right half | `⌃⌥→` | ½ → ⅔ → ⅓ of the width |
| Maximize | `⌃⌥↑` | toggles back to the original frame |
| Reasonable size | `⌃⌥↓` | 60% × 70% centered → original size centered → original frame |
| Top half | `⌃⌥⇧↑` | half → right quarter → left quarter |
| Bottom half | `⌃⌥⇧↓` | half → right quarter → left quarter |
| Send to the display on the left | `⌃⌥⇧←` | |
| Send to the display on the right | `⌃⌥⇧→` | |
| Undo the last placement | `⌃⌥⌘Z` | up to 32 steps |

Change the keys in `window_command_hotkeys` in `config.json`. Each entry is
`{"command": "left_half", "shortcut": "ctrl+alt+left"}`. If you customized the
list before undo existed, add `{"command":"undo","shortcut":"ctrl+alt+cmd+z"}`.

Display numbers follow each display's model and its position relative to the
built-in display. Known limitation: with the lid closed, two identical monitors
(same model, no serial number) can swap numbers. If send-left/right goes to the
wrong screen, renumber them in **Preferences → Windows**.

## Zones and Shift-drag snapping

Zones are areas of a display that a window snaps into, in the style of
PowerToys FancyZones.

- **Snap:** hold **Shift** while dragging a window by its title bar. The zones
  appear. Release the mouse over a zone to snap the window into it. Release
  Shift first to cancel.
- **Span zones:** while dragging with Shift, also hold **Control**. The zone
  under the pointer when Control goes down is the anchor. The window then
  covers every zone in the rectangle from the anchor to the pointer.
- **Span a border:** within the layout's **span distance** (20 pt by default)
  of a border shared by two zones, the window covers both. Set it to 0 to turn
  this off.
- A resize, a text selection or a file drag never shows zones. Only a window
  that moves does. Apps can refuse a size, for example when they have a minimum
  window size.

Tracking is event driven: LiquidBar reads the dragged window from the
WindowServer window list and calls Accessibility once, when you drop.

## Editing layouts

In **Preferences → Windows**, click **Workspaces & Zones…**. Pick a layout, or start
from a template: Halves, Thirds, Priority, Sidecar, Grid or Rows.

Choose **Edit on Display…** to edit the layout full screen on the display under
the pointer. The bar's desktop menu offers the same as
**Edit “‹layout›” on This Display…**.

The fastest way in is the LiquidBar menu bar icon: **Edit Zones on This
Display…** opens the editor on the display whose menu bar you clicked, for
that desktop's layout. **Workspaces & Zones…** is there too. Both are
available while window command hotkeys are on.

| To | Do this |
| --- | --- |
| Add a divider | Click a zone. The line is vertical, hold Shift for horizontal. It snaps to nearby existing lines. |
| Move a divider | Drag its handle. Every zone along that divider moves with it. |
| Delete a divider | Hover it and click its ×, double-click it, or press Delete. Zones facing each other across it merge; crossing dividers stay. |
| Merge | Drag from one zone across others. The result is the smallest rectangle that cuts no zone in half. |
| Undo | `⌘Z` or the undo button |
| Save or cancel | `Return` or **Save**, `Esc` or **Cancel** |

The toolbar names the display you are editing (its number matches **Identify**
in Settings). When several displays are connected, their numbers flash on each
screen as the editor opens. **Layout for This Display** switches to another
saved layout or starts **New Layout for This Display** from the current zones,
so other displays keep theirs. **Save** makes the edited layout this display's
default; a desktop with its own layout keeps that choice. If the layout is also
used elsewhere, the toolbar says where.

The toolbar also sets the gap between zones and the span distance. Zones keep
at least 100 pt plus both gaps.

Windows on that display appear as outlines in their zones. With **Snap N
windows live** on, they move into their zones after each edit, so you see the
real arrangement. **Cancel** moves them back.

Layouts saved by earlier builds are converted automatically.

### Layouts per display

**Workspaces & Zones…** lists the connected displays with a layout picker for
each, an **Edit…** button that opens the editor on that display, and
**Identify Displays**.

## Workspaces

**Save window positions** attaches the current arrangement of windows to the
selected layout. **Restore** moves open windows back on connected displays and
skips apps it cannot match with certainty. **Open missing apps when restoring**
optionally launches absent apps in the background. Each app decides which
windows it reopens, and undo does not quit apps that restore opened.

## Desktop layouts

Each bar can show the current desktop number and layout name. Click it to:

- choose the layout for this desktop or set a default for the display,
- rename a desktop (the name is stored in LiquidBar only),
- assign layouts to inactive desktops under **Layouts by Desktop**,
- edit the current layout on this display.

A desktop's choice overrides the display default, which overrides the global
layout. Switching desktops changes which zones Shift-drag shows. It never moves
windows. Turn the label off with **Show desktop and layout on the bar** in
Workspaces & Zones.

Desktops are identified from the macOS Spaces preferences. Their format is
undocumented and can lag behind a transition. When it is unavailable, the
display default applies.

## Files

Layouts, desktop names and saved window positions live in
`~/Library/Application Support/LiquidBar/workspaces.json`. Saved positions
keep bundle identifiers and window IDs, never window titles or document paths.

## Commands from other apps (QuickHUD)

Since 2026-12-16 LiquidBar also runs window commands sent as a distributed notification named `com.gradigit.LiquidBar.windowCommand` whose object is a `WindowCommand` raw value (`left_third`, `bottom_right_quarter`, `center`, …). It is delivered immediately even while LiquidBar is inactive, needs no permission, and is ignored when window commands are off. QuickHUD lists these as typed rows (`l23`, `tl`, `left third`). Thirds, two-thirds, quarters, fourths and center are fixed placements without default hotkeys; bind them in `window_command_hotkeys` if wanted.
