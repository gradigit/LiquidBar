# Window previews, terminal tabs, and agent usage

December 2, 2026. The target is fast window selection on macOS, including a way to run the switcher without capturing window contents. The implementation retains the macOS 26 deployment target. The measurements below used macOS 27.2.1 and the Xcode 26.2 SDK.

## Getting a window preview

| Approach | What it can supply | LiquidBar decision |
| --- | --- | --- |
| ScreenCaptureKit one-shot screenshot | Pixels for a shareable window, scaled to the configured output, with explicit SDR and cursor settings | Capture directly into the card's pixel budget. Cache in memory and use the existing icon fallback on misses. [Apple screenshot configuration](https://developer.apple.com/documentation/screencapturekit/scscreenshotconfiguration) |
| ScreenCaptureKit stream | Frames as a window changes | Suitable for live video. A stream per candidate would add idle work to a static switcher. [Apple capture example](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) |
| System sharing picker | A user-driven selection of capture content | Appropriate for a sharing workflow. It does not provide an app with a reusable gallery of arbitrary windows. [Apple sharing picker](https://developer.apple.com/documentation/screencapturekit/sccontentsharingpicker) |
| Quick Look | A thumbnail generated for a file URL | A document thumbnail cannot represent current terminal output, an arbitrary browser tab, or unsaved window contents. [Apple thumbnail generator](https://developer.apple.com/documentation/quicklookthumbnailing/qlthumbnailgenerator) |
| App icon and window title | Window selection without pixel access | Available through General preferences. Disabling switcher thumbnails suppresses its prewarming, capture requests, and cached window imagery. Taskbar hover previews are independent. |

The public APIs reviewed did not expose Mission Control's cross-app thumbnail cache. The AltTab maintainer reported different WindowServer behavior for the older and newer ScreenCaptureKit screenshot calls. That is a single-project observation. LiquidBar's short measurements establish latency under the tested workload only. [AltTab maintainer investigation](https://github.com/lwouis/alt-tab-macos/issues/5786)

## Measurements

| Measurement | Previous implementation | Candidate |
| --- | ---: | ---: |
| One-shot capture median | 27.81 ms | 27.38 ms |
| One-shot capture p95 | 41.50 ms | 39.06 ms |
| Switcher open p95 | 18.17 ms | 10.93 ms |
| Switcher animation frame interval p95 | 16.67 ms | 16.67 ms |

The capture experiment alternated API order in blocks of four, discarded the first block, and collected 20 samples per API. Both captured the same 320 × 200 fixture into an in-memory 160 × 100 image. The switcher figures come from two runs of `scripts/benchmark_switcher.sh` with 11 windows and 10 opens per run. Both recorded 40 successful actions. The candidate's timed switcher interval had zero capture events, so capture latency in the first two rows comes exclusively from the separate fixture. A larger workload, repeated runs, a visual quality check across mixed-scale displays, and a long WindowServer/energy sample remain important before generalizing these figures.

## Native controls and glass

Window switcher cards already use AppKit glass, retained layers and a shared effect container where appropriate. The resource details use the existing glass tooltip and respect Reduce Motion for its fade. Apple's macOS 27 AppKit update adds corner concentricity and changes the appearance of system controls. Explicit adoption of those newer APIs should be evaluated with the newer SDK and visual checks in both appearance modes. A language rewrite would leave the screen-capture, compositing and Accessibility boundaries in place. [Apple glass container](https://developer.apple.com/documentation/appkit/nsglasseffectcontainerview) · [Modernize your AppKit app](https://developer.apple.com/videos/play/wwdc2026/289/)

Ghostty exposes native tab buttons through Accessibility. A read-only probe retrieved their labels and selected state from the targeted window. The picker holds button references so a reordered tab can still be identified when selected. Ghostty also publishes an AppleScript interface for richer terminal and split management. Native tab selection fits LiquidBar's existing Accessibility grant. Apps that draw their own tab bars may need a separate adapter. [Ghostty scripting interface](https://ghostty.org/docs/features/applescript) · [Apple Accessibility actions](https://developer.apple.com/documentation/applicationservices/axuielementperformaction(_:_:))

## Which session owns a process?

CPU/RAM hover takes a local process snapshot and groups descendants by the nearest known agent or managed-command ancestor. Local session records can connect several command roots to the same conversation. A birth-time check reduces PID reuse errors. These CLI record formats are implementation details. A shared broker or reparented process without a matching record can leave ownership unresolved. The UI then shows a process name, PID and, for an agent, its available project and terminal context. CPU is expressed per core. Memory is summed RSS and may include pages shared between processes.

Claude Code supplies usage windows to its status line. LiquidBar keeps one small snapshot per observed identity. Some versions expose a session-owner header in the local transcript. The implementation validates the path, session ID and header type before using the account ID. This header is an observed implementation detail. An alias can supply a profile label for sessions without it. Codex exposes account state and rate limits over its app-server protocol. Each secondary profile gets a separate query and status on hover, with a five-minute cache. A profile label alone cannot establish which account currently owns a rotating token. [Claude status-line reference](https://code.claude.com/docs/en/statusline) · [Codex app-server protocol](https://developers.openai.com/codex/app-server/)

## Further experiments

- Measure sustained WindowServer CPU, energy and memory pressure with identical windows and display scaling across runs. Compare cold capture, warm traversal and icon-only mode separately.
- If an attention signal is warranted, test a quiet, opt-in badge for an attributed session that sustains high usage across several samples. Measure false positives during legitimate builds and test runs before enabling background sampling.
