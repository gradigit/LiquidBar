# LiquidBar

[한국어](README.ko.md)

**An open-source Liquid Glass taskbar and Cmd-Tab window switcher for macOS.**

https://github.com/user-attachments/assets/0a2920ba-e505-45d7-ad98-0cebaaf68f82

<sub>Turn the sound on. LiquidBar's own views, animated in code with demo data.</sub>

## What's New in v2.0

Everything here ships in LiquidBar v2.0. [Download the release](https://github.com/gradigit/LiquidBar/releases/latest)
or build from source.

### LiquidScope: see what is using your Mac, stop it by the tree

<img src="Assets/Screenshots/liquidscope-tree.png" alt="LiquidScope tree view with an agent session selected" width="760">

Click CPU, GPU or RAM in the bar. Switch to **Tree** to see every process
under its parent with subtree totals, then **Stop tree…** ends a runaway
build, browser automation run or agent session in one step. Processes started
by Codex or Claude Code carry their session and project, and a storage view
finds the caches eating your disk.

Agent sessions get a page of their own:
- Whether the session is working or waiting for you.
- Its CPU and memory, Git branch and changes, and the ports its dev servers
  listen on.
- The processes it left behind, and how much disk its folder and transcripts
  use.

Sort sessions by CPU or memory. Press **⌘J** or double-click a session to jump
to the Ghostty, Terminal or iTerm2 tab it runs in. [Read more](docs/LIQUIDSCOPE.md)

<img src="Assets/Screenshots/liquidscope-stop-tree.gif" alt="LiquidScope: searching for a running swift build, selecting its process tree and stopping it" width="760">

### Hover the bar: CPU, memory and your agents' quota

<img src="Assets/Screenshots/hover-drawers.png" alt="The bar's hover drawers: CPU with an agent session's build at the top, memory, and Codex and Claude usage left per profile with reset times" width="640">

Hover CPU or RAM for a live chart and the five largest consumers, with an agent
session's processes grouped under it. Hover Codex or Claude for the usage left
on each profile, weekly and over five hours, with reset times. Codex updates
as soon as a turn finishes, and quotas roll over on time without a refresh.
Click a reading to open LiquidScope or the agent's app.

### Zones: FancyZones for the Mac

<img src="Assets/Screenshots/zones-snap-span.gif" alt="Shift-dragging Terminal into a zone, then Finder across two zones with Shift and Control" width="760">

Hold Shift while dragging a window to snap it into a zone. Add Control to span
several zones. Choose **Edit Zones on This Display…** from the menu bar
icon, or right-click empty space on the bar, to draw zones on the screen itself: click to add a divider, drag it to resize,
use its × or double-click to delete it, and watch the windows on that display
follow every edit. Each display can use its own layout, and the editor shows
which display is which. [Read more](docs/WINDOW_MANAGEMENT.md)

<img src="Assets/Screenshots/zone-editor.gif" alt="The on-screen zone editor: adding a divider, dragging it, deleting it with its ×, windows following live" width="760">

<sub>Recorded from the real app.</sub>

### Also new

- **New windows from the bar.** Right-click an item and choose **New Window**, or
  Shift-click it. Middle-click can do it too, if you turn that on.
- **Shorter right-click menus.** An item's menu is about its window and app. Right-click
  empty space for LiquidBar's own.
- **Window commands and workspaces.** Hotkeys for halves, maximize and sending
  windows between displays, with undo. Save a workspace and keep one layout
  per desktop. On by default; turn it off in **Preferences → Windows**.
- **Instant closing animations.** The bar animates a closed window right away,
  whether you middle-click it, press Cmd-W or quit the app with Cmd-Q.
- **A bar sized for 4K.** On dense external displays the bar grows to the same
  physical size as on a 27" QHD, or set a scale per display.
- **Terminal tabs.** Option-click a Ghostty or Terminal window to pick a tab.
- **Full-screen control.** Hide the bar only for full-screen media, or reveal
  it at the edge, per your choice.
- **Sturdier window tracking.** Chrome web apps (PWAs) are detected
  reliably, bar clicks keep working after a display wakes, and layouts survive
  display reconnects.

## About

![LiquidBar wordmark](Assets/Brand/liquidbar-brand-bar-transparent.png)

LiquidBar gives Mac power users the window control they keep missing: a real
taskbar, large window thumbnails, Windows Alt-Tab style switching, system
indicators, and deep configuration without taking over macOS.

## Open By Design

Many macOS taskbar utilities are closed source while asking for Accessibility,
Screen Recording, or Input Monitoring permissions. LiquidBar takes the opposite
approach: the code is inspectable, the release path is documented, and the
permission-sensitive pieces are kept small enough to review, build, and disable.

LiquidBar is for users who want:

- a real taskbar on macOS, including hidden and minimized windows
- a Windows Alt-Tab style switcher with macOS Cmd-Tab muscle memory
- large window thumbnails and click-to-select switching
- a bar that visually belongs on modern macOS instead of fighting it
- configuration that can be edited, tested, and extended
- an open foundation for future plugins such as media controls

## Highlights

### Cmd-Tab, But Window-First

Hold Cmd and press Tab to see up to 24 window previews in a grid sized
to your display. Tab follows recent use, Shift-Tab reverses direction, and
the arrow keys move between previews. Release Cmd or click to switch.
The grid scrolls vertically when more windows are open.

In **Preferences > General > Switcher Layout**, choose **Classic Carousel**
for the original horizontal row with a larger selected preview. Choose
**Overview Grid** to return to the grid or **Compact Shelf** for small cards.

![The Classic Carousel layout of the LiquidBar Cmd-Tab switcher](Assets/Screenshots/cmd-tab-switcher.gif)

### A Taskbar That Belongs On macOS

![LiquidBar taskbar modes](Assets/Brand/liquidbar-taskbar-showcase-zoom.png)

LiquidBar supports labeled windows, icon-only mode, app grouping, pinned apps,
custom items, launcher/search entries, and per-display panels. The default is
a full-width 32 px bottom bar with window titles, clear Liquid Glass, outlined
app stacks and compact CPU and RAM readouts.

### Right-Click Controls

<img src="Assets/Screenshots/taskbar-context-menu.png" alt="Right-click menus: a Safari window with its Options, and the bar's own menu" width="640">

Right-click a window to open another window of its app, rename it, apply a color,
close it or quit the app. **Options** pins the app or hides it from the bar.
Right-click empty space, the launcher or a reading for LiquidBar's own menu:
LiquidScope, zones, updates and preferences.

### System Indicators

![LiquidBar system indicators](Assets/Brand/liquidbar-system-indicators-showcase.png)

CPU, GPU, memory, thermal, Codex, and Claude Code indicators can live inside the
bar. Codex and Claude are independent, reorderable app-icon tiles that show the
remaining percentage at a glance, reveal quota windows and reset times on hover,
and open their app when clicked. Connect Claude in **Preferences →
Appearance → System Indicators → Claude Bridge** without discarding an
existing Claude Code status line. See
[AI Usage Indicators](docs/AI_USAGE_INDICATORS.md).

### Preferences

<img src="Assets/Screenshots/preferences-appearance.png" alt="LiquidBar appearance preferences" width="560">

Most v1 behavior can be tuned without editing JSON by hand: bar size, icon
size, glass style, hover intensity, visual depth, animations, indicators,
multi-monitor behavior, language, previews, permissions, diagnostics, and plugins.
Rest the pointer on any setting to see what it does, or use the **?** button at
the bottom of each tab for an overview of that tab.

## Features

- **Native taskbar:** bottom, top, left, and right AppKit panels with retained
  Core Animation rendering rather than a permanent full-surface render loop.
- **Window control:** focus, hide, minimize, close, cycle, group, and show
  hidden/minimized windows from the bar.
  Closing animations play as soon as a window closes,
  whether you middle-click it, press Cmd-W or quit the app with Cmd-Q.
- **New windows:** right-click an item and choose **New Window**, or Shift-click it.
  Middle-click can do the same instead of closing (**Preferences > General**). It uses
  the app's own New Window command, so apps without one just come to the front.
- **Context menus:** right-click an item for its window and app, or empty space for
  LiquidBar itself.
- **Keyboard switcher:** Cmd-Tab by default, Cmd-Shift-Tab for reverse
  traversal, click-to-select thumbnails, all-display scope, and MRU-style
  back-and-forth switching.
- **Large thumbnails:** static ScreenCaptureKit thumbnails optimized for quick
  switcher open time without continuous background capture.
- **Icon-only switcher:** turn off **Show window thumbnails in the switcher**
  in General preferences to use app icons and window titles. Hover previews
  have a separate setting.
- **Liquid Glass appearance:** native vibrancy/material backdrops, glass tile
  treatments, hover states, and focus indicators tuned for modern macOS.
- **System indicators:** CPU, GPU, RAM, optional temperature, and independent
  Codex and Claude Code usage-left tiles with compact presentation modes.
  Hover a system puck for a live chart and nearby readings. CPU and RAM add
  the five largest consumers from one shared sample, requested on approach.
  Where local session records identify an agent, the row includes its session
  and descendant processes. Hover Claude or Codex for per-profile usage. See
  [AI Usage Indicators](docs/AI_USAGE_INDICATORS.md).
- **LiquidScope**: click CPU, GPU or RAM to open a process
  inspector with app grouping, a **Tree** view with subtree totals,
  **Stop Tree**, agent sessions and storage checks. Each Codex or Claude Code
  session has an overview with its status, resources, Git state, listening
  ports, leftovers and disk use, and a jump to its terminal tab. See
  [LiquidScope](docs/LIQUIDSCOPE.md).
- **Multi-monitor support:** choose all displays, main display only, or
  per-display window behavior. On dense external displays,
  such as a 32" 4K at native resolution, the bar grows to about the same
  physical size as on a 27" QHD. Turn off **Enlarge bar on dense external
  displays (e.g. 4K)** in **Preferences → General**, or set a scale per display
  name with `display_bar_scales`, for example
  `[{"name": "Studio Display", "scale": 1.25}]`.
- **Window management** *(on by default)*: hotkeys for halves,
  maximize and sending windows between displays, Shift-drag snapping into
  zones with Shift+Control to span zones, a full-screen zone editor (open it
  from the menu bar icon with **Edit Zones on This Display…**), saved
  workspaces and a layout per desktop. See
  [Window Management](docs/WINDOW_MANAGEMENT.md).
- **Full Screen** in **Preferences → General** hides the bar on the covered
  display by default. Choose edge reveal for regular apps while protecting
  browsers and players, or enable edge reveal everywhere. Browser protection
  covers full-screen browsing as well as video. Choose **Hide only for
  full-screen media** to keep the bar visible in ordinary full-screen apps
  and browsers. This recognizes dedicated players, separate browser player
  surfaces, and a video that fills the screen on any site. If you go full
  screen while the video is paused, the bar hides once it plays.
  Each display keeps its last desktop window list during fullscreen, and a
  full-screen window keeps its item on the desktop: click it to return. To restore
  that list after a relaunch, LiquidBar saves window IDs and bundle identifiers
  locally and checks them against live windows. It needs to have seen the
  desktop first. macOS still manages the underlying Spaces. A maximized window
  below the menu bar alone does not trigger the full-screen policy.
- **Custom items:** pinned apps, files, folders, URLs, spacers, launcher items,
  and user-defined tab groups.
- **Stable pinned apps:** pinned apps sit together at the left end of the bar (or
  the right, in **Preferences > Apps**) as icons, on every desktop, whether or not
  they are running. A dot marks the ones that are, and a red badge shows the
  same unread count as the Dock. When its app is open, a pin
  holds one of its windows; any others stay in the bar as usual. Each pin stays on the display
  where you added it, in the order you drag it to. Right-click a pin and
  choose **Options** to show its name or to show it on every display. If its display is disconnected, a pin waits
  on the main display until it returns.
- **Plugin groundwork:** experimental provider/plugin runtime for future
  extensibility, including media-control style tiles.

## Default Hotkeys And Controls

| Action | Default |
| --- | --- |
| Open switcher / next window | `Cmd-Tab` |
| Previous window in switcher | `Cmd-Shift-Tab` |
| Select hovered/clicked switcher item | Mouse click |
| Cycle windows from taskbar | Scroll wheel over the bar |
| Choose a tab in Ghostty or Terminal | Option-click the window or app group, or right-click and choose **Choose Terminal Tab…** |
| Close a taskbar window | Middle-click its taskbar item |
| Open a new window of an app | Shift-click its taskbar item, or right-click and choose **New Window**. Middle-click a pin without a window |
| Open preferences | Menu bar icon, or right-click empty space on the bar |
| Snap a window into a zone | Hold Shift while dragging its title bar |
| Span several zones | Hold Shift and Control while dragging |
| Window commands | `⌃⌥←/→/↑/↓`, `⌃⌥⇧` + arrows, undo `⌃⌥⌘Z`. See [Window Management](docs/WINDOW_MANAGEMENT.md#window-commands) |
| Jump to an agent session's terminal tab | In LiquidScope, `⌘J` or double-click the session |

The switcher hotkey is configurable. If you do not want LiquidBar to intercept
Cmd-Tab, change `switcher_hotkey` or disable `switcher_enabled` in config.

## Permissions And Trust

LiquidBar can run with different feature sets, but the full taskbar/switcher
experience uses macOS privacy permissions:

- **Accessibility** is used for window actions such as focus, hide, minimize,
  close, and optional window resizing around the bar. Window commands, zone
  snapping and workspace restore also use it to move and resize windows. While
  zones are enabled, LiquidBar watches mouse button and modifier-key events
  globally to detect a Shift-drag. It never records keystrokes.
- **Screen Recording** is used to capture window thumbnails for previews and
  the switcher. LiquidBar uses static thumbnails, not a constant recording loop.
- **Input Monitoring** is used only when a global shortcut needs to intercept
  keystrokes before macOS handles them, especially Cmd-Tab.
- **Automation** may appear for optional provider/media-control actions that
  control another app, and when LiquidScope selects an agent session's tab in
  Ghostty, Terminal or iTerm2.

Other system-facing features are narrower in scope: the Codex and Claude tiles
read only usage percentages (see [AI Usage Indicators](docs/AI_USAGE_INDICATORS.md)),
desktop layouts read the macOS Spaces preferences, update checks read GitHub
release metadata from the canonical `gradigit/LiquidBar` repository, Launch at
Login uses a user-visible LaunchAgent, and Dock auto-hide changes the standard
macOS Dock preference only when that setting is enabled.

These permissions are powerful. The advantage here is that LiquidBar is open
source: you can inspect the code, build the app yourself, verify the release
artifact, and turn off features you do not use. That is a materially better
trust model than a closed-source taskbar requesting the same system access.

## Requirements

- macOS 26 or newer
- Swift 6.2 or newer for source builds
- Xcode command line tools

## Install

Download the latest DMG from
[GitHub Releases](https://github.com/gradigit/LiquidBar/releases/latest), open
it, drag `LiquidBar.app` to Applications, then launch LiquidBar from
Applications.

On first launch, grant only the permissions for the features you use:
Accessibility for window control, Screen Recording for thumbnails, and Input
Monitoring for the Cmd-Tab switcher. See [Permissions And Trust](#permissions-and-trust)
and [Release Trust](#release-trust) before installing.

If macOS says the app cannot be opened because it is from an unidentified
developer, open **System Settings → Privacy & Security**, scroll to the message
about LiquidBar and click **Open Anyway**. LiquidBar is not notarized by Apple,
so this is needed after a manual download.

### Updating

Choose **Check for Updates…** from the menu bar icon, by right-clicking empty space
on the bar, or in Preferences → About.
From `v2.0.3` on, LiquidBar downloads the update, checks it against its own
signing certificate, replaces itself and relaunches, and your permissions stay.

Moving to `v2.0.3` from an older version still takes one manual download, and
macOS asks for each permission once more, because older releases had a different
identity every time. If a permission looks on but does not work, quit LiquidBar,
run the commands below, and open it again:

```sh
tccutil reset Accessibility com.gradigit.LiquidBar
tccutil reset ScreenCapture com.gradigit.LiquidBar
tccutil reset ListenEvent com.gradigit.LiquidBar
```

## Build And Run

Run from source:

```sh
swift build
swift test -c debug
swift run LiquidBar
```

`swift run` starts the bar without the bundled LiquidScope inspector. Build
the app bundle below to include it.

Console checks that open no windows, useful while you keep working:

```sh
./scripts/check_headless.sh      # bar, zones, usage parsing and more
./scripts/check_scope.sh         # LiquidScope collector and attribution
./scripts/check_new_window.sh    # New Window command, against windowless helper apps
./scripts/check_scope_view.sh    # LiquidScope table and tree view, offscreen
```

Build the real release-mode app bundle locally:

```sh
LIQUIDBAR_CREATE_DMG=1 LIQUIDBAR_CREATE_ZIP=0 ./scripts/build_release_app.sh
open build/release/LiquidBar.app
```

The release builder can produce `build/release/LiquidBar-2.3.1.dmg`. Official
releases are signed with LiquidBar's own certificate, not an Apple one, so macOS
Gatekeeper warns about a manual download. See `docs/RELEASE.md`.

The developer test bundle still exists for local TCC reset/regrant workflows,
but it is not a release artifact:

```sh
./scripts/build_test_app.sh
open -a "$HOME/Applications/LiquidBar Test.app"
```

## Configuration

Configuration is stored in:

```text
~/Library/Application Support/LiquidBar/config.json
```

Useful config commands:

```sh
swift run LiquidBar -- --print-config-path
swift run LiquidBar -- --print-default-config
swift run LiquidBar -- --write-default-config
```

The default config enables the labeled full-width taskbar, right-aligned
system indicators (CPU and RAM, plus Codex and Claude tiles when usage data
exists), the Cmd-Tab switcher with all-display scope, window commands and
zones, and clear Liquid Glass styling. Developer performance logging is disabled by default.

Change the app language in **Preferences → General → System → Language**.
Choose System, English, or Korean.

Set `LIQUIDBAR_CONFIG_DIR` during development or tests to isolate config and
state files:

```sh
LIQUIDBAR_CONFIG_DIR="$(mktemp -d)" swift run LiquidBar
```

## Documentation

- `CONTRIBUTING.md`: contribution workflow
- `SECURITY.md`: security reporting, permissions, and release trust model
- `docs/START_HERE.md`: fresh-session onboarding packet
- `docs/WINDOW_MANAGEMENT.md`: window commands, zones, the zone editor and desktop layouts
- `docs/LIQUIDSCOPE.md`: the bundled process inspector
- `docs/AI_USAGE_INDICATORS.md`: Codex and Claude usage tiles and the Claude status-line bridge
- `docs/ARCHITECTURE.md`: source map and runtime flow
- `docs/DEVELOPMENT.md`: local setup and common development commands
- `docs/TESTING.md`: SwiftPM, UI, visual regression, and release-oriented test flows
- `docs/PERFORMANCE.md`: local performance capture and A/B comparison workflow
- `docs/RELEASE.md`: release packaging, signing, notarization, and notes
- `docs/MAINTAINER_NOTES.md`: repository hygiene and documentation policy

## Release Trust

Official update metadata and binary releases must come from:

```text
https://github.com/gradigit/LiquidBar/releases
```

Do not install release assets from similarly named repositories or package
mirrors unless they are explicitly linked from this repository. Official
artifacts should be traceable to the documented release process. From `v2.0.3`,
releases are signed with one self-signed certificate. To check a copy:

```sh
codesign --verify --deep --strict -R='identifier "com.gradigit.LiquidBar" and certificate leaf = H"D07D3875C3A0BD3DD9E5E668AAE7B16BF2058839"' /Applications/LiquidBar.app
```

## Status

The current release is `v2.3.1`, which lets menus and popups draw over the bar and fixes
full screen. See the [v2.3.1 release notes](docs/RELEASE_NOTES_v2.3.1.md).
`v2.3.0` opens new windows from the bar and has shorter right-click menus.
`v2.2.2` uses less CPU, shows window previews sooner and keeps tabbed windows in place
across a restart. `v2.2.1` added unread badges to
pinned apps. `v2.2.0` gave pinned apps their
own end of the bar and keeps items in place when you switch tabs. `v2.1.3` fixed wrong Claude and
Codex usage numbers and lists every Codex account on hover. `v2.1.2` fixed windows that
moved or shrank by themselves, and several window command and zone problems. `v2.1.1` made the selected
window easier to see in the Cmd-Tab grid and shows pinned apps on every desktop. `v2.1.0` added the window grid
and a setting to choose between it and the carousel. `v2.0.5` removes freezes and
lets you reorder a full bar. `v2.0.4` keeps minimized windows on the bar, dimmed. `v2.0.3`
installs updates by itself and keeps your permissions across them. `v2.0.0` added
LiquidScope, window management (commands, zones and the zone editor, workspaces
and desktop layouts), bar scaling for dense displays, instant closing animations
and live Codex usage, and made the labeled full-width bar with window commands
the default. See the [v2.0.0 release notes](docs/RELEASE_NOTES_v2.0.0.md).

Binaries are self-signed and not notarized by Apple. Sidebar mode, provider
plugins, and window layout memory remain experimental.

## License

LiquidBar is released under the MIT License. See `LICENSE`.
