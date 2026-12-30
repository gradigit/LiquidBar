# Architecture

LiquidBar is a native macOS window bar. The package builds one executable target
and one Swift Testing target.

## Package Shape

- `Package.swift`: SwiftPM package definition.
- `Sources/LiquidBar`: app source.
- `Sources/LiquidScope` and `Sources/LiquidScopeCore`: the bundled process
  inspector app and its collector, attribution and tree logic.
- `Tests/LiquidBarTests`: unit and integration tests.
- `UITests`: XCUITest suite and screenshot baselines.
- `XcodeGen/project.yml`: generated Xcode project spec for UI tests.
- `scripts`: build, UI test, screenshot, and performance helpers, plus the
  windowless console checks `check_headless.sh`, `check_scope.sh` and
  `check_scope_view.sh`.
- `docs`: public-safe contributor, architecture, testing, and maintainer docs.

## Runtime Flow

1. `LiquidBarApp` handles CLI-only invocations before starting AppKit.
2. `AppDelegate` loads config, creates panels, starts the event loop, installs
   screen-change observers, and owns menu/status integration.
3. `Config` loads user settings and persisted state from the config directory.
4. `WindowManager` and `WindowStateStore` build the current window inventory,
   display assignment, ordering, hidden/minimized state, and tab group state.
5. `EventLoop` coordinates state updates, focus changes, thumbnails, plugins,
   hotkeys, and UI refreshes.
6. `UI` owns panels, overlays, previews, plugin cards, tab group overlays, and
   the optional keyboard switcher.
7. `Renderer` turns bar data into retained AppKit/Core Animation state.
8. `Services` wraps system integration such as accessibility, hotkeys, icons,
   login items, plugins/providers, thumbnails, logs, updates, and performance
   metrics.

The normal direction is system events and user commands -> `EventLoop` state
and update decisions -> renderer snapshot -> `PanelManager`/`NativeBarView`
application. UI interactions should return through `Command` instead of making
independent mutations to window or rendering state.

## Source Responsibilities

- `Sources/LiquidBar/App`: lifecycle, status/menu actions, and CLI helpers such
  as `--print-default-config`.
- `Sources/LiquidBar/Config`: config schema, custom item schema, tab groups, and
  persisted user state.
- `Sources/LiquidBar/EventLoop`: command handling, switcher sessions, thumbnail
  capture policy, plugin/provider refresh, and UI synchronization.
- `Sources/LiquidBar/Renderer`: retained native rendering snapshots and layer
  updates.
- `Sources/LiquidBar/Services`: macOS integration, plugin discovery, provider
  runtime, release update checks, performance logging, and test-control support.
- `Sources/LiquidBar/Settings`: AppKit settings window and live-apply behavior.
- `Sources/LiquidBar/UI`: panels, native bar views, previews, popovers,
  switcher UI, glass styling, and item composition.
- `Sources/CWindowList`: a C header for the on-screen window ID list, which Swift
  cannot call directly.
- `Sources/LiquidBar/Window`: CGWindow/AX-backed inventory, state store, display
  assignment, and stable test window lists.

## Change Guide

Use this as a starting map, then inspect the implementation and focused tests
before editing. A filename is not a complete ownership boundary.

| Change | Start with | Focused tests |
| --- | --- | --- |
| Startup, shutdown, permissions, menu/status integration | `App/AppDelegate.swift` | `AppDelegatePermissionTests.swift` |
| Config, persisted state, custom items | `Config/` | `ConfigTests.swift`, `UserStateTests.swift`, `CustomItemTests.swift` |
| Commands, refresh cadence, focus, switcher sessions | `EventLoop/EventLoop.swift`, `Command.swift`, `SwitcherHotkeySession.swift` | `EventLoop*Tests.swift`, `SwitcherSessionStateTests.swift` |
| Window inventory, filtering, identity, retained state | `Window/WindowManager.swift`, `WindowServerSurface.swift`, `WindowSurfaceClassifier.swift`, `WindowLogicalIdentity.swift`, `WindowStateStore.swift` | `WindowManagerAXGatingTests.swift`, `WindowServerSurfaceTests.swift`, `WindowStateStoreTests.swift` |
| Accessibility actions, observers, Spaces | `Services/AccessibilityService.swift`, `AXObserverService.swift`, `SpacesService.swift` | `AccessibilityService*Tests.swift`, `AXObserverServiceTests.swift`, `SpacesServiceCurrentSpaceInfoTests.swift` |
| Experimental display-layout recovery | `Services/WindowLayoutMemoryService.swift`, `Services/AccessibilityService.swift`, `EventLoop/EventLoop.swift` | `WindowLayoutMemoryServiceTests.swift`, `DisplayChangeHygieneTests.swift`, `AppDelegatePermissionTests.swift` |
| Window commands, hotkeys, display numbering | `Services/WindowCommandService.swift`, `Services/HotkeyRegistry.swift`, `Window/WindowCommand.swift`, `Window/DisplayNumbering.swift`, `UI/DisplayIdentifyOverlay.swift` | `WindowCommandTests.swift` |
| Full screen, video hiding, items of full-screen windows | `Window/FullscreenPages.swift`, `Services/FullscreenProbe.swift`, `FullscreenPageHandles.swift`, `DisplayAwake.swift`, `UI/PanelManager.swift`, `Window/WindowListStabilizer.swift` | `FullscreenPagesTests.swift`, `FullscreenVideoSignalTests.swift`, `FullscreenStripTests.swift`, `PanelManagerSpaceVisibilityTests.swift`, `WindowListStabilizerTests.swift` |
| Taskbar item order | `Window/WindowOrderBook.swift`, `Window/WindowStateStore.swift`, `EventLoop/EventLoop.swift` | `WindowOrderBookTests.swift`, `WindowStateStoreTests.swift` |
| New Window command | `Services/NewWindowCommand.swift` | `NewWindowCommandTests.swift`, `scripts/check_new_window.sh` |
| Right-click menus | `UI/NativeBarView.swift` (Context Menu), `EventLoop/EventLoop.swift` | `NativeBarViewContextMenuTests.swift` |
| Panels, drag, previews, switcher UI | `UI/PanelManager.swift`, `NativeBarView.swift`, preview and switcher panels | `PanelManager*Tests.swift`, `NativeBarView*Tests.swift`, `DragLifecycleTests.swift`, `WindowSwitcherPanelTests.swift` |
| Retained layout and rendering | `Renderer/NativeBarRenderer.swift` | `NativeBarRenderer*Tests.swift` |
| Thumbnail capture, scheduling, and retention | `Services/WindowThumbnailService.swift` | `WindowThumbnail*Tests.swift`, `EventLoopThumbnailIntegrationTests.swift` |

## Rendering Model

The production surface is retained AppKit/Core Animation. LiquidBar avoids a
permanent full-surface GPU render loop. This keeps idle work low and makes UI
updates event-driven where system APIs allow it.

Rendering-sensitive code lives primarily in:

- `Sources/LiquidBar/Renderer/NativeBarRenderer.swift`
- `Sources/LiquidBar/UI/NativeBarView.swift`
- `Sources/LiquidBar/UI/LiquidBarPanel.swift`
- `Sources/LiquidBar/UI/PanelManager.swift`

Rendering changes should preserve stable dimensions for bar items, avoid layout
churn when only runtime state changes, and keep idle display-link work low.

Window thumbnails are static, memory-only ScreenCaptureKit images. Requests are
keyed by window and size tier, coalesced through a priority scheduler, and
bounded to two in-flight captures and 24 queued requests by default. Larger
cached tiers may satisfy smaller requests; stale and last-known-good images can
be shown while an asynchronous refresh runs. Memory pressure removes large
entries and queued prewarm work. Do not add disk thumbnail persistence because
captured windows can contain private content.

ScreenCaptureKit needs its own entry for a window before it can capture it, and
listing every window is slow on a busy Mac. A window that is on screen is looked
up in a list of only the on-screen windows. Hidden windows, other desktops and
anything the short list lacks use the full list.

Prewarm keeps the eight most likely Cmd-Tab windows fresh. The rest of the
grid's first page gets one image each, at the size it is shown: one capture at a
time, at most one every half second, tried once per window. These images can be
old. Filling stops in Low Power Mode, while polling is paused and under memory
pressure, and never displaces a retained image.

An open switcher can display prewarm results that arrive after its first
paint. The session token and producer generation guard delivery. The grid
can also fill missing visible previews after traversal pauses. Cache insertion checks the affected
tier and last-good budgets, sorting only when eviction is necessary. Stable
inventory polls skip pruning unless new work arrived outside the live set.
The event loop's live inventory controls image eviction. A window can disappear
from ScreenCaptureKit's shareable list while remaining open. That lookup can
fail without dropping the consumer callback or the window's retained image.
When a window ID returns during a retired capture, a new request for that ID
gets a fresh capture before delivery.

## Windowing Model

LiquidBar creates per-display panels and keeps app/window state separate from
rendering state. Window movement, display changes, fullscreen transitions, and
screen parameter changes are handled as state changes first, then rendered from
a fresh snapshot.

Windowing-sensitive code lives primarily in:

- `Sources/LiquidBar/Window/WindowManager.swift`
- `Sources/LiquidBar/Window/WindowStateStore.swift`
- `Sources/LiquidBar/Services/AXObserverService.swift`
- `Sources/LiquidBar/Services/AccessibilityService.swift`
- `Sources/LiquidBar/Services/SpacesService.swift`

The user's taskbar order is kept by `WindowOrderBook`. The bar lists only
windows on the current Space, and a window can drop out of that list without
closing (another Space, a background native tab, a reconnecting display, a
poll that sees no windows). Such a window keeps its slot while it still exists
anywhere; existence is checked against the full window list at most every 10
seconds. A closed window's slot is held for 10 minutes so a window its app
recreates (same app and title, or the app's single new window within 60
seconds) takes it over. Genuinely new windows are appended in creation order,
not focus order.

macOS gives every native tab its own window and lists only the front one.
`WindowOrderBook.followTabs` gives a tab that replaces another in the same place
the slot of the tab it covers, so the item stays put. Tabs of one window can
differ by a few points, and in height by a tab bar when the second tab opens or
closes. A desktop switch looks similar, so it only resets what is remembered.
The state file also keeps the IDs of the windows in view. At launch a remembered
window that is now covered passes its slot to the tab in front. Unclear cases,
such as a display where no other window stayed in view, change nothing.
Place changes are logged under the `ui` category by window number only.

### Bar Level

The bar sits one level below `.floating`, whether or not it shows in full screen, so
other apps' menus, popups, screenshot thumbnails and floating panels draw over it.
Joining full-screen Spaces is up to the collection behavior, not the level. Only when a
visible Dock shares the bar's edge does the bar go above the Dock. AppKit keeps
reporting the pointer to a covered window, so hover first checks which window is on top
when the item under the pointer changes.

### Full Screen

Full screen is treated as a window on the same desktop. The bar keeps the desktop's
items behind a full-screen window, and that window keeps its own item on the desktop.
[Full screen and window levels](research/2026-12-31-full-screen-and-window-levels.md)
has the evidence behind these rules.

- **What counts.** A window that covers the display counts by its frame. One that starts
  below a camera housing or browser toolbar can look exactly like a maximized window, so
  it needs more: toolbar strips of its app on that display, or no menu bar there
  (`FullscreenGeometry`). The app is asked only as a fallback, and no answer is not a no.
- **Strips.** Chrome draws its full-screen tabs and toolbar as separate windows.
  `WindowManager.enumerate` drops them before titles are filled in, and a strip in front
  stands for its page wherever the window in use is looked up.
- **Items on the desktop.** `FullscreenPages` keeps only windows proven full screen one
  by one, never every window on a covered display. The background off-screen read drops
  those that closed or left full screen, and ignores reads that began before the window
  was last seen. A native tab that takes another's place replaces its item, unless the
  desktop turns out to have changed.
- **Click and close.** `FullscreenPageHandles` keeps the Accessibility element taken while
  the window was visible. Matching by title or position from another desktop could reach
  a different window, and Cmd+W would close whichever one is in front.
- **Minimized guesses.** A window that vanishes while its app is too busy to answer is
  taken as minimized. That guess is not made right after a Space change or for a
  full-screen window, and a Space change withdraws it.
- **Video.** With **Hide only for full-screen media**, the bar hides for known players,
  separate browser player surfaces, an `AXVideo` that fills the window, or a group that
  fills the screen while its app keeps the display awake (`DisplayAwake`). A confirmed
  video stays confirmed while paused and across Space changes. The other settings hide the
  bar on every covered display, or reveal it at the screen edge.

The menu bar is not used as proof where it always hides or where displays share Spaces,
and it never hides the bar on its own.

### Right-Click Menus

An item's menu holds commands for its window and app. The bar's own menu, with
LiquidScope, zones, updates and preferences, opens on empty space, the launcher, the
overflow item and the readings. When the menu bar icon is off, item menus end with a
way to the preferences, because a full bar has no empty space. Commands carry the item
that was clicked, never its position, since the bar can change while a menu is open.

`NewWindowCommand` finds an app's New Window menu item by name and presses it. Menus
are read off the main thread, when the pointer rests on an item or someone asks. The
item is remembered, and its title is checked again before it is pressed. A request that
times out is never repeated, because the first may still open a window.

### Pinned Apps

`pinned_apps` decides which apps are pinned. `pins` adds each pin's display,
label and all-displays choice, and `pinned_app_order` the order per display UUID.
`Config.reconcilePins` joins them on load, so older configs and hand edits work.
`PinnedAppsComposer` places pins on displays, moves those of a missing display to
the main one without changing their saved display, and gives each pin one of its
app's windows. A held window is an ordinary `.window` item that carries a
`PinState`, so clicks, previews and focus need no special case. The app's other
windows stay in the window area, and pin widths do not depend on what they hold,
so pins never move when windows open or close.

`DockBadgeReader` reads unread badges from the Dock's Accessibility tree. The Dock
does not announce changes, so running pinned apps are read every two seconds, off
the main thread. Badges are drawn in the text layer, because decorations sit
under icons.

`WindowStateStore` shares ordered and logically deduplicated snapshots across
readers. Changes to the window map or order invalidate both, including geometry
updates that alone do not trigger a bar repaint. The switcher reuses views
by window ID. `UI/SwitcherGrid.swift` lays out the default overview in MRU
order. It sizes the panel to the rows and columns in use, up to 87% of the
visible width and 82% of the visible height. Each visible preview and caption
sit on their own untinted, regular AppKit glass surface, independent of the bar's
glass style. The grid follows the configured appearance and uses system label
colors. The outer corner radius is the preview radius plus the 7-point inset.
Reduce Transparency retains the standard material fallback.
The grid centers each row with 12-point transparent gaps. Cards share a height
and fit their window proportions, with a 144-point minimum for captions. Only
the widest cards shrink on overflow. The preview stays uncropped, and vertical
arrows follow the nearest center. Layout is reused until the screen frame or
ordered window aspect ratios change, including when thumbnails arrive. A glass
container batches the backgrounds at zero spacing. Scrolling only updates the
glass pool when the intersecting rows change. Detach unused surfaces because
hidden surfaces can still contribute to the composite. The accent ring frames
the selected card. One accent glow sits behind the glass, outside the scroll view
so edge cards are not clipped, and moves with the selection. A position indicator appears in the right margin on overflow.
Run `scripts/check_headless.sh --switcher-perf` for optimized AppKit timings
with synthetic cached previews. These exclude window lookup, capture and
onscreen compositing.

General preferences expose three `switcher_layout_style` choices. The default
`overview_grid` is the grid. The original `hero_carousel` value selects the
horizontal Classic Carousel with aspect-sized previews, centered scrolling
and 1.07x selection zoom. The `compact_shelf` layout retains its shared
background. Changing layouts invalidates the panel and prewarm state.

Accessibility APIs are used for permission-gated window focus, close, minimize,
unminimize, and window adjustment operations. Core Graphics is used for window
inventory. ScreenCaptureKit is used for static preview thumbnails.

### Experimental Display-Layout Recovery

`WindowLayoutMemoryService` is active only when **Remember window layouts after
display changes** is enabled; applying a saved frame requires Accessibility
access. It keeps a memory-only baseline of eligible windows on stable
multi-display topologies. When display reconfiguration begins, the baseline
becomes recovery-pending and cannot be replaced by transient single-display or
partially connected states.

After the original display UUIDs and compatible geometry return and remain
stable, `EventLoop` schedules bounded restore passes. Window matching prefers
the captured process and window identifier, then a unique same-process title.
A unique bundle-and-title match may bridge an app process restart only during
the first 30 minutes; the stricter original-process matches and the pending
topology baseline remain eligible across longer disconnects. Restored frames
are translated relative to the target display and clamped to its current
bounds; when taskbar adjustment is on, they are clamped to the area between the
menu bar and LiquidBar's panel instead, so adjustment does not shrink them
again. Frames are written size, then position, then size again, because the
first size write happens on the old display and may be clamped there. A
physical user window drag cancels an active recovery sequence so stale frames
cannot override the new placement; the snapshot itself is discarded only when at
least as many displays are connected as it was captured on, so a drag on the
laptop just after undocking does not lose the layout for the next reconnect. If
the final restore pass finds that many displays but not the snapshot's UUIDs or
geometry, the snapshot is discarded so stable captures can resume. A submitted frame mutation is
also not repeated solely because immediate Accessibility verification was
unavailable or the target app applied the frame asynchronously.

The stable refresh also asks each app for its window's Accessibility size and
skips frames whose WindowServer size differs by more than 2 points (a window
mid-minimize, mid-Exposé or still resizing), keeping that window's previous
frame instead. The display-change capture skips this check because WindowServer
waits only about 0.25 seconds for it. Forty seconds after a display change,
when taskbar adjustment or layout memory is on, windows whose centre is on no
display are moved onto the nearest display, inside the area above the panel.

Taskbar adjustment writes a window only when WindowServer and Accessibility
agree on its frame and it is not minimized, because WindowServer reports the
animated shape while a window minimizes. It considers only the panel's own edge.
A window inside the display gives up the strip under the panel; one dragged past
that edge moves back at its full size. Windows with only a sliver on screen are
left alone, since window managers park them there.

The baseline is not written to disk. It cannot survive a LiquidBar relaunch,
recreate closed windows, or restore a window whose original display is still
missing. Diagnostic events record aggregate snapshot identifiers, ages,
outcomes, and fallback policy without window titles or application content.

## Runtime Cadence And Expensive Boundaries

`EventLoop` is main-actor isolated. Its timer normally wakes every 0.2 seconds
and every 0.1 seconds while dragging. A full inventory runs when forced, while
dragging, after an event marks the inventory dirty, or at the next tick after
the 0.8-second fallback interval. After ten quiet seconds with AX observers
installed, the tick slows to 0.5 seconds and the fallback to two seconds.
Vertical bars, detected fullscreen windows and subsecond indicator refreshes
keep the normal cadence. A missed notification can therefore take longer to
recover in quiet mode. AX and workspace events still request an immediate
refresh. If a timer already handled it, the delayed callback skips the work.

Display sleep and session inactivity independently suspend polling, AX
observation and switcher prewarming. When both conditions clear, a forced
inventory refresh precedes the return to normal polling.

`WindowManager.enumerate` performs an on-screen WindowServer pass and may
perform a separately cached off-screen pass for hidden or minimized windows.
Off-screen candidates require reliable Space information and AX confirmation
where ambiguity would otherwise include compositor surfaces. The result then
passes through title completion, surface classification, logical identity
deduplication, and retained state.

Some correctness paths add more system work around that inventory:

- full-screen detection reuses the raw on-screen WindowServer snapshot from normal
  enumeration instead of issuing the same query twice, and the retained desktop is
  checked against a cached all-Spaces list. Its Accessibility and display-awake
  questions run off the main thread, only while a window fills a display or nearly
  does. See [Full Screen](#full-screen);
- taskbar window adjustment can perform another WindowServer/AX scan when the
  feature is enabled and its trigger interval is due;
- switcher prewarm is considered after each inventory, although a content
  signature prevents unchanged window sets from scheduling new thumbnail work;
- an actual thumbnail miss reaches `SCScreenshotManager.captureScreenshot`, which can
  add work in system capture and compositing processes even when LiquidBar's own
  callback is asynchronous.

These paths favor correctness under Spaces, fullscreen, hidden-window, and
display-transition edge cases. Changes must measure call frequency and host
impact, not only the duration of one LiquidBar callback. See
`docs/PERFORMANCE.md`.

## Interaction Model

Bar commands are routed through `Command` and handled by `EventLoop`. Clicks,
context actions, reorder gestures, config reloads, switcher actions, and plugin
provider actions should update state first and then request a renderer sync.

Global keyboard shortcuts use Carbon hotkeys when possible. Cmd-Tab style
shortcuts require a CGEventTap because macOS intercepts them before Carbon
hotkeys fire. Carbon hotkey handlers return `eventNotHandledErr` for hotkeys
they did not register, so the switcher's `HotkeyMonitor` and the window
commands' `HotkeyRegistry` can coexist.

Window commands (`window_commands_enabled`, on by default) are run by
`WindowCommandService.perform(_:)`, which hotkeys and any future command
surface share. Frames are computed inside the area between the menu bar and
LiquidBar's panel, written size, then position, then size with the app's
`AXEnhancedUserInterface` turned off, and read back. A repeated press counts as
a repeat only when the window still has the frame read back after the previous
command. Send left/right uses the per-display table in `display_send_rules`,
keyed by the display numbers in `display_number_assignments`; numbers follow a
display by vendor, model, serial and position relative to the built-in display,
with the UUID as a tie-breaker, and missing rules fall back to position order.

## LiquidScope

LiquidBar routes CPU, GPU and RAM clicks to the embedded LiquidScope application
using an explicit bundle URL and a view-only route. The inspector owns its
window, sampling task and process controls. The host does not import
LiquidScopeCore. The packaging scripts sign the companion inside
`Contents/Helpers` before signing the enclosing app. An unpackaged host
falls back to Activity Monitor.

The inspector uses reusable AppKit cells in a SwiftUI split view. Column
headers sort raw values with PID tie-breaking and missing values last.
CPU shares use active logical processor count. Apps assigns each readable
process to its closest regular running app using validated parent links.
GPU time uses consecutive I/O Registry client counters. Missing readings,
client churn, counter resets and rates above 100% produce a dash. App GPU
estimates cover only reporting clients and may omit work in other processes.
The CPU chart retains 45 readings. Home-volume capacity refreshes on entry
and at most once per minute during live process sampling. Selecting Storage
pauses process sampling. Folder measurements only run on explicit request
and stop when leaving Storage.

The collector enumerates the effective user's processes, caches names by
PID and kernel start time, and reads footprint and cumulative counters.
Parent links refresh every sample. Each process uses the interval between
its own two counter reads in Mach ticks. The indexed tree rejects parent
links to a newer process with a recycled PID. A new identity
or a long gap resets the CPU baseline. Session metadata and inherited tags
can be missing or disagree. A detached tree means a headless or tagged
root under launchd, which may still serve other clients. Activity means
at least 1% of a core or observed disk traffic since the previous sample.
Memory change is measured between readings. The pressure level comes from
a system query and can be unavailable. The process list excludes other users
and protected processes, while the CPU and memory pressure header covers the Mac.
Pausing or fully occluding the inspector cancels its sampling loop. Session
IDs can appear before titles, which refresh at most once every 15 seconds.

`ProcessForest` builds the tree view from the same samples: roots are
processes under launchd or whose parent is not readable, and every row carries
subtree totals so sorting and Stop Tree agree. Session attribution walks down
from each session's root process, keeps the session tag on children whose
parent exited, assigns a nested agent to the inner session, and excludes
regular apps a session merely launched, so each process counts once.

## Zones And Window Commands

`WindowCommandService` owns the hotkeys, the undo history and the zone
controller. Zone layouts (`Window/ZoneModel.swift`, `Window/Workspace.swift`)
store zones as integer rectangles in 1/10 000 of the placement area, so shared
edges land on the same pixel on every display. Hit testing, Shift+Control
spanning and the editor operations (split, splitter drag, merge closure,
magnet) are pure functions covered by `check_headless.sh`.

`ZoneDragController` is event driven. One global monitor delivers left-button
down, drag, up and modifier changes. The dragged window comes from the
WindowServer list, a move is confirmed by reading that one window's bounds,
and the highlight changes only when the selected zone set changes. Overlay
panels are built once per display and layout and then only shown or hidden.
Accessibility is called once, on drop. `ZoneEditorSession` is the full-screen
editor: a key panel per display with layer-backed zones, splitter handles and
window outlines. Live snapping applies frames after each discrete edit, never
during a drag.

## Plugins And Providers

Plugins are opt-in and loaded from `Plugins` under the active config directory
when `plugins_enabled` is true. The manifest API version is currently `1`.
Plugin custom items and tiles are namespaced by plugin id before being rendered.

Provider-backed tiles use `ProviderRuntime`. Provider state is timeout-bounded,
circuit-breaker protected, and normalized before display so untrusted or broken
providers cannot flood the UI with oversized titles, subtitles, or action lists.

XPC providers are supported through declared Mach service names. Changes that
expand provider transport or trust boundaries should update `SECURITY.md`.

## Configuration and State

By default, LiquidBar stores config under:

```text
~/Library/Application Support/LiquidBar/config.json
```

During tests and local development, set `LIQUIDBAR_CONFIG_DIR` to isolate config
and state from the real user profile. Debug test runs that do not set it use a
temporary folder.

CLI helpers:

```sh
swift run LiquidBar -- --print-config-path
swift run LiquidBar -- --print-default-config
swift run LiquidBar -- --write-default-config
```

`ConfigFileWatcher` reloads manual config edits when live apply is enabled.

## Release And Update Model

`Updater` checks GitHub release metadata from `gradigit/LiquidBar` and only
opens trusted release URLs under
`https://github.com/gradigit/LiquidBar/releases/tag/...`. CI uses pinned GitHub
Actions references.

## Design Constraints

- Keep idle CPU low.
- Prefer documented macOS APIs and fail closed when system information is not
  available.
- Avoid broad polling when a notification, observer, or explicit invalidation
  path can drive the update.
- Keep UI tests isolated from real user config.
- Do not commit local machine state or generated test artifacts.
- Keep docs public-safe: no local session transcripts, prompt text, private
  paths, or generated handoff state.
