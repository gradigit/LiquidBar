# Full Screen And Window Levels

- Date: 2026-12-31
- Question: how can the bar tell full-screen video, full-screen pages and maximized
  windows apart, and which level keeps it above windows but below popups?
- Tested on macOS 27.2.1 with Chrome 159, and against Chromium, WebKit and Firefox source
  on their main branches.

## Findings

### Chromium never reports a video

Chromium maps its video role to a plain `AXGroup` with no subrole
([`ax_platform_node_cocoa.mm`](https://github.com/chromium/chromium/blob/main/ui/accessibility/platform/ax_platform_node_cocoa.mm)),
and the string `AXVideo` does not occur in Chrome's framework. Looking for `AXVideo`,
which the [HTML accessibility mapping](https://www.w3.org/TR/html-aam-1.0/#el-video)
describes, cannot work there however deep the search goes. On YouTube the element under
the pointer also sat below more than seven full-size groups.

### Browsers keep the display awake during video

Chromium holds a wake lock while a visible, large enough video plays
([`video_wake_lock.cc`](https://github.com/chromium/chromium/blob/main/third_party/blink/renderer/core/html/media/video_wake_lock.cc)).
Firefox ([`nsAppShell.mm`](https://github.com/mozilla-firefox/firefox/blob/main/widget/cocoa/nsAppShell.mm)) and
WebKit ([`HTMLMediaElement.cpp`](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/html/HTMLMediaElement.cpp))
request the same. `IOPMCopyAssertionsByProcess` lists these requests by process without any
permission, in about 0.2 ms. Pausing releases the request, so it can confirm a video but
not that one has ended. It names the process, not the window, so it needs the second sign:
a group that fills the screen.

### Chrome's full-screen toolbar is separate windows

They are untitled, as wide as the display, and lie at its top edge or just above it. Heights
of 47, 81 and 115 points were seen or derived. With the toolbar always shown, the page
starts below it, 81 points down in one case. The strips move down when the menu bar slides
in. Chrome's "press esc" note is another window, and fades out through zero alpha.

### Frames alone do not prove full screen

A maximized window can have exactly the frame of a full-screen one below a camera housing.
The menu bar's window tells them apart. While it is hidden it can stay listed just above
the display.

### Other limits of the window list

- The `com.apple.spaces` preference lags behind Space changes, so it is only a hint.
- `CGWindowListCopyWindowInfo` with only `.optionIncludingWindow` returned nothing for any
  of 139 off-screen windows. Checking one needs the full list.

### Levels

| Level | Window |
| --- | --- |
| 1000 | Where the bar used to sit when it could show in full screen |
| 101 | Context menus |
| 23 to 27 | Menu bar, Notification Center, status popups |
| 20 | Dock |
| 3 | Floating panels, including a third-party screenshot thumbnail |
| 2 | The bar |
| 0 | Ordinary windows |

A bar at level 2 still shows over full-screen apps with `.canJoinAllApplications` and
`.fullScreenAuxiliary`.

## Decision

Use the window list first, ask the app only as a fallback, and never read a missing answer
as a no. The rules are in [Architecture](../ARCHITECTURE.md#full-screen).

## Open Risks

- Hiding was confirmed live in Chrome on YouTube. Safari and Firefox rest on their source.
- A web app that fills the screen without a toolbar, while a video plays elsewhere in the
  same browser, can hide the bar by mistake.
- macOS usually leaves windows on other Spaces out of an app's window list. Returning to a
  full-screen window through its saved element was checked in code and tests only.
