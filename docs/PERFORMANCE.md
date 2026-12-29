# Performance Testing

LiquidBar performance work should be measured before and after code changes.
Generated logs, samples, summaries, and ledgers belong under
`build/artifacts/perf/`, which is ignored by git.

## When To Use This

Use this workflow for changes touching:

- event-loop cadence or polling
- window inventory, focus, or display assignment
- thumbnail capture or caching
- retained rendering and layer updates
- previews, switcher UI, panels, or multi-display behavior

## Measurement Layers

A performance claim is stronger when it covers all affected layers:

1. **LiquidBar internals:** poll, render, switcher, animation, and thumbnail
   timings emitted by `PerformanceMonitor`.
2. **LiquidBar process:** sustained CPU and resident memory, including idle and
   interaction phases.
3. **System impact:** correlated `WindowServer` and capture-service load while
   LiquidBar enumerates windows, composites panels, or captures thumbnails.
4. **User-visible behavior:** frame cadence, thumbnail availability, input
   latency, and correctness on the same display topology.

The checked-in comparator currently gates the first layer. It can optionally
gate logged FPS and frame-line churn, and `benchmark_performance.sh` records a
five-second post-capture process sample for diagnosis. It does **not** currently
calculate or A/B-gate sustained LiquidBar CPU/RSS, `WindowServer` CPU, capture
service CPU, or system screenshot activity. An internal benchmark `PASS` alone
therefore does not prove low machine-wide overhead.

## Preflight

Start from a known source state:

```sh
git status --short --branch
swift test -c debug
```

Enable performance logging in the config used by the app:

```json
{
  "performance_logging_enabled": true,
  "performance_log_interval_ms": 1000
}
```

Use `LIQUIDBAR_CONFIG_DIR` for benchmark runs so measurement config does not
touch the real user profile.

For developer-only hang diagnosis, turn on Preferences -> Advanced ->
Diagnostics -> Hang diagnostics. If preferences are inaccessible, launch the app
with:

```sh
launchctl setenv LIQUIDBAR_DEV_DIAGNOSTICS 1
```

This keeps normal release logging quiet, but adds local-only `perf` lines for:

- per-segment aggregate timings (`segment name=...`)
- rate-limited stall warnings (`stall name=...`)
- occasional privacy-safe state snapshots (`diag name=poll_state ...`)

The diagnostics intentionally avoid window titles, URLs, and per-window dumps.
Manual unified-log checks need `--info` to include aggregate `Logger.info`
diagnostics:

```sh
log show --last 2m --info --predicate 'subsystem == "com.liquidbar" AND category == "perf"'
```

Clear the variable after the run:

```sh
launchctl unsetenv LIQUIDBAR_DEV_DIAGNOSTICS
```

## Capture A Run

Run the app, exercise the behavior under test, then collect a perf capture:

```sh
LIQUIDBAR_PERF_LABEL=window-churn \
LIQUIDBAR_PERF_PHASE=baseline \
./scripts/benchmark_performance.sh 60
```

If more than one `LiquidBar` process is running, set `LIQUIDBAR_PERF_PID` to
the process under test.

The capture script writes a run directory under:

```text
build/artifacts/perf/<run-id>/
```

Typical artifacts include:

- `perf-stream.log`
- `summary.json`
- `summary.md`
- `metadata.json`
- `run.md`
- `sample.txt`
- `liquidbar.logarchive`

When developer diagnostics are enabled, `summary.json` and `summary.md` also
include segment, stall, and diagnostic-line counts.

When thumbnail capture runs during the sample, summaries also include
privacy-safe thumbnail counts and p95 timings for queue wait, ScreenCaptureKit
capture, and total delivery latency. These lines are grouped only by producer,
size tier, and outcome; they do not include window titles or URLs.

When the window switcher scrolls during a sample, summaries also include
privacy-safe animation telemetry: animation kind, duration, frame interval p50,
p95, max, retarget count, and travel distance. These rows are emitted only when
performance logging or developer diagnostics collection is active.

The privacy-safe poll-state diagnostic also reports whether a poll enumerated,
its trigger reason, window/item/display counts, RSS, and thumbnail cache/queue
counts. These diagnostic lines are useful for investigation, but the current
analyzer does not turn them into comparator metrics.

It also appends a compact local record to:

```text
build/artifacts/perf/performance-ledger.jsonl
```

Do not commit raw generated artifacts. Include only concise findings in PR
descriptions or tracked docs.

## Analyze Existing Logs

Analyze a captured log directly:

```sh
./scripts/analyze_perf_log.sh \
  --json-out build/artifacts/perf/manual-summary.json \
  --markdown-out build/artifacts/perf/manual-summary.md \
  build/artifacts/perf/<run-id>/perf-stream.log
```

Use `--no-thresholds` when you need a summary without pass/fail enforcement.

## Compare Baseline And Candidate

Capture a baseline, make the code change, rerun `swift test -c debug`, then
capture a candidate using the same duration, display layout, config, and user
interaction pattern.

Compare two run directories or two `summary.json` files:

```sh
./scripts/compare_perf_runs.py \
  build/artifacts/perf/<baseline-run-id> \
  build/artifacts/perf/<candidate-run-id> \
  --json-out build/artifacts/perf/<candidate-run-id>/ab-comparison.json \
  --markdown-out build/artifacts/perf/<candidate-run-id>/ab-comparison.md
```

The comparator fails when the candidate fails absolute thresholds or when a
tracked sustained metric regresses beyond the allowed relative threshold.

Default relative regression tolerance is 5%, with a 0.5 absolute metric-unit
floor so tiny sub-millisecond noise does not fail a run by percentage alone.
Override those only with an explicit reason:

```sh
./scripts/compare_perf_runs.py \
  --max-regression-percent 3 \
  --min-regression-absolute 0.25 \
  <baseline-summary-or-dir> \
  <candidate-summary-or-dir>
```

For active-animation benchmarks, include FPS in the comparison:

```sh
LIQUIDBAR_PERF_FPS_MIN=58 ./scripts/benchmark_performance.sh 60

./scripts/compare_perf_runs.py \
  --include-fps \
  build/artifacts/perf/<baseline-run-id> \
  build/artifacts/perf/<candidate-run-id>
```

For idle or cursor-churn work where the desired result is fewer display-link
frames, compare frame log count explicitly:

```sh
./scripts/compare_perf_runs.py \
  --include-frame-lines \
  build/artifacts/perf/<baseline-run-id> \
  build/artifacts/perf/<candidate-run-id>
```

For soak-style investigations where the worst interval should also be a
relative regression gate, add `--compare-worst`.

## Windowless before-and-after comparison

Run this from the checkout containing the candidate. The reference below
is the 2.2.1 source tree. Both versions must support the replay entry
points. Use the same reference for repeat runs.

```fish
cd (git rev-parse --show-toplevel)
python3 scripts/compare_replay.py --base v2.2.1 --pairs 12 --live --paced
./scripts/check_headless.sh --windowless
```

The comparator freezes the two source trees, builds optimized Swift console
programs, checks deterministic fixture output, then alternates A/B and B/A.
It never installs or launches an app bundle. The console programs have separate
profiles, use no AX requests, and create views in memory without opening
windows, capturing images, or sending input. The checks script's
`--windowless` option exits before the panel and image checks.

- Omit both optional flags for synthetic fixtures only. The three-display
  cases use 19 windows, one pin and four indicators. The two usage providers
  supply preformatted tooltips, as they do in the app. Cases cover repeated
  readings, changing readings, unchanged content, no indicators, automatic
  widths and overflow. The automatic-width cases include stable titles,
  one rename per update, all titles changing, and 48 windows on a narrow
  bar. First render starts after view construction.
- `--live` requires a logged-in desktop. It checks visible IDs between two
  reference reads, compares surfaces and owners on the same window list,
  and checks both parsers and rankings on one process sample. Process names
  and window data stay in memory. Separate timed samples query the current
  desktop, which can change between runs.
- `--paced` adds ambient/A/B/B/A/ambient blocks. Each four-second replay after
  warm-up makes 40 visibility queries, 8 on-screen enumerations, 4 all-Space
  observer inventories and 4 synthetic bar updates. Active wall time excludes
  the deliberate waits. The mix is a repeatable stress test.

Use the printed run folder under `build/artifacts/perf`. The JSON summary
reports medians, paired ratios and how often B used less time. Timings are in
microseconds per operation or per paced batch. Total CPU includes child
processes. Peak RSS is for the console process. The separate host counters
include any already-running copy of LiquidBar. They are affected by all
desktop activity. For another pass, use `--binaries <run>/A <run>/B` in
place of the reference argument. Keep the original run directory with its
source hashes. New runs using those binaries record their binary hashes.

This measures the work before screen presentation. Visible close latency,
actual launches, idle CPU, battery use, Accessibility replies and thumbnail
capture still need separate app-level measurement.

## Host-Impact A/B

Add a host-impact pass whenever a change can alter inventory frequency,
Accessibility work, panel compositing, thumbnail capture, or multi-display
behavior. Use the same app build mode, config, window set, interaction script,
display topology, duration, and settling time for baseline and candidate.

Record at minimum:

- LiquidBar CPU and RSS over time, separating idle and interaction phases;
- `WindowServer` CPU over the same interval;
- capture-service CPU and thumbnail event counts for preview/switcher work;
- display count, scaling, refresh rate, and whether windows were moving;
- screenshot permission state and whether caches started cold or warm.

Activity Monitor, Instruments, or a reviewed local process sampler can provide
the process-level series. Store raw samples under the ignored run directory and
summarize only aggregate, privacy-safe values in a PR or tracked research note.
Do not record window titles, URLs, screenshots, or unrelated process details.

Interpret system processes carefully. `WindowServer` is shared by every visible
application and display, while capture services are shared system components.
Higher load that lines up with LiquidBar activity is evidence of correlation;
attribute it to a specific LiquidBar path only after an A/B toggle or source
instrumentation changes that path while the rest of the workload stays stable.

For a headless capture comparison use two optimized checks binaries from
`scripts/check_headless.sh --impact` that support `--capture-bar`. Pass their
paths as A and B to `python3 scripts/compare_thumbnail_capture.py`. This
opt-in check requires existing capture permission and a visible horizontal
LiquidBar. It cycles ambient/A/B/B/A/ambient, targeting only the bar. It
stores no frames. Compare the resulting samples.jsonl and summary.json
under build/artifacts/perf. A missing process metric is unavailable.
Use `scripts/check_scope_view.sh --live` for the inspector and add
`--apps --details` to exercise the optional samplers and app icons.

A preview needs the window's entry from ScreenCaptureKit. For a window on screen LiquidBar
lists only on-screen windows, and lists every window for the rest or when the short list
lacks it. Use the optimized checks binary with `--capture-latency --hidden` to time a first
preview, a repeat and an off-screen window. It captures only the installed bar's windows.

For thumbnail investigations, compare cold and warm phases separately. A cache
hit should not call `SCScreenshotManager.captureScreenshot`; a miss can involve both
the capture service and `WindowServer`. Include capture counts alongside latency
so a faster p95 cannot hide a much higher request rate.

### Switcher Thumbnail Cache A/B

The switcher uses an in-memory thumbnail cache with idle prewarm. To measure
that policy against a cold no-prewarm baseline, run the same switcher benchmark
twice:

```sh
LIQUIDBAR_DISABLE_SWITCHER_THUMBNAIL_PREWARM=1 \
LIQUIDBAR_SWITCHER_RUN_ID=<baseline-run-id> \
./scripts/benchmark_switcher.sh

LIQUIDBAR_SWITCHER_RUN_ID=<candidate-run-id> \
./scripts/benchmark_switcher.sh

./scripts/compare_perf_runs.py \
  build/artifacts/perf/<baseline-run-id> \
  build/artifacts/perf/<candidate-run-id>
```

Do not use disk thumbnail caches in benchmark or product builds. Window
thumbnails can contain private user content; keep this cache memory-only.

### Switcher Scroll Animation A/B

The switcher scroll animation can be compared in the same built app by toggling
the animation mode at launch. The default product path is `displaylink_spring`,
because live hotkey A/B showed the most stable frame cadence once thumbnail
capture was kept out of the held Cmd-Tab path. Use the native path as the
baseline when testing changes:

```sh
LIQUIDBAR_SWITCHER_APP_SETTLE_SECONDS=8 \
LIQUIDBAR_SWITCHER_SCROLL_ANIMATION=legacy \
LIQUIDBAR_SWITCHER_RUN_ID=<baseline-run-id> \
./scripts/benchmark_switcher.sh

LIQUIDBAR_SWITCHER_APP_SETTLE_SECONDS=8 \
LIQUIDBAR_SWITCHER_SCROLL_ANIMATION=displaylink_spring \
LIQUIDBAR_SWITCHER_RUN_ID=<candidate-run-id> \
./scripts/benchmark_switcher.sh

./scripts/compare_perf_runs.py \
  --compare-worst \
  build/artifacts/perf/<baseline-run-id> \
  build/artifacts/perf/<candidate-run-id> \
  --json-out build/artifacts/perf/<candidate-run-id>/ab-comparison.json \
  --markdown-out build/artifacts/perf/<candidate-run-id>/ab-comparison.md
```

`displaylink_spring` coalesces rapid selected-window changes onto the next
main-actor turn and drives the scroll position with a high-damping display-link
spring. `legacy`, `native`, and `native_scroll` use the AppKit clip-view
animation path for baseline comparisons. `spring` uses the compositor transform
path and remains an explicit experimental mode until it is stable across
repeated live runs.

Cmd-Tab opens from memory-only cached or prewarmed thumbnails. The default
grid uses app icons while previews load. After 450 ms without traversal or
scrolling it requests missing visible thumbnails, prioritizing the selection
and limiting the batch to 24. Closing invalidates pending work. The compact
shelf keeps its cache-only behavior while the modifier is held.
After the close delay, the last selected window gets one opportunity to
fill a missing thumbnail, even outside the normal first eight. Requests for
the same window and tier coalesce. There is no periodic retry for idle windows.

Prewarm cadence controls background ScreenCaptureKit load (visible as
`replayd` CPU). A
prewarm pass runs immediately when the set of switchable windows changes, and at
most every 15 seconds when only focus order, selection, or window sizes change;
it does nothing while the window set is idle. Each pass re-captures a window only
when its retained image is older than the prewarm reuse age (half the last-good
retention, capped at 45 seconds). Last-good images of windows that are still open
are exempt from the age sweep, so the switcher keeps showing a thumbnail after a
long stretch in one window; closed windows are pruned and the per-preset entry and
byte budgets still bound memory.

Hidden switcher layout does not load images. A change in order or selection
alone can refresh the thumbnail cache without laying out the hidden panel.
The existing 30-second memory check releases expired ScreenCaptureKit window
references and short-lived images. It retires an old live fallback only if
a higher tier for that window is at least as recent, wide and tall. The two
cache maps can share an image, so their byte estimates must not be added to
estimate process memory.
`LIQUIDBAR_DISABLE_SWITCHER_THUMBNAIL_PREWARM=1` turns prewarm off entirely.

The 8-second settle window gives switcher thumbnail prewarm time to populate
memory caches before the timed interaction begins; keep it for scroll-only A/B
unless the change under test is thumbnail loading itself.

For live hotkey validation, use the same `LIQUIDBAR_SWITCHER_SCROLL_ANIMATION`
toggle with `./scripts/benchmark_switcher_live_hotkey.sh`. Live hotkey runs are
closer to the real input path, but can be affected by Input Monitoring
permission state and foreground app focus; keep the synthetic switcher benchmark
as the repeatable gate.

## Thresholds

`scripts/analyze_perf_log.sh` and `scripts/benchmark_performance.sh` use these
environment variables:

```text
LIQUIDBAR_PERF_FPS_MIN=<disabled by default; set for active-animation runs>
LIQUIDBAR_PERF_CALLBACK_P95_MAX=12
LIQUIDBAR_PERF_RENDER_P95_MAX=8
LIQUIDBAR_PERF_DRAWABLE_MISS_MAX=3
LIQUIDBAR_PERF_POLL_P95_MAX=40
LIQUIDBAR_PERF_SWITCHER_OPEN_P95_MAX=<disabled by default>
LIQUIDBAR_PERF_SWITCHER_CYCLE_STEP_P95_MAX=<disabled by default>
LIQUIDBAR_PERF_SWITCHER_ANIMATION_FRAME_P95_MAX=<disabled by default>
LIQUIDBAR_PERF_THUMBNAIL_CAPTURE_P95_MAX=<disabled by default>
```

The absolute thresholds are local gates. The A/B comparator is a relative gate.

## Tooling Self-Test

### In-process measurements

Run the same fixture on each revision with a quiet host, after the build has
settled. Set `LIQUIDBAR_CONFIG_DIR` to an isolated directory as above.

```sh
LIQUIDBAR_BENCH_HOT_PATHS=1 swift test -c debug --filter benchmarkHotPaths
```

The test prints median microseconds per operation across 11 batches. It uses
100 synthetic WindowServer rows, 48 mixed-app windows for identity and state,
and 24 windows for order and thumbnail measurements. The cache fill updates
both stores with preconstructed images through the debug helpers. It measures
bookkeeping only. Use the switcher and host-impact runs above for rendering,
capture and end-to-end behavior.

### Parser and comparator

Run the synthetic parser/comparator self-test after changing performance
scripts:

```sh
./scripts/perf_pipeline_selftest.sh
```

The self-test writes generated evidence under `build/artifacts/perf-selftest/`.
Do not commit that output.

## Reporting

When reporting a performance change, include:

- baseline run id
- candidate run id
- command used for capture
- interaction pattern or automation used
- relevant threshold overrides
- A/B comparison result
- process and system-impact aggregates when the changed path affects them
- any remaining uncertainty, such as display layout or manual timing variance

### Close feedback

The console check in `scripts/check_headless.sh` reflows a two-window
bar to one window with and without animation in A B B A order, 30 cycles
per block. It checks the outgoing icon, slide of the remaining item,
unchanged and unknown IDs, replacement during rapid closes and cleanup.
Use a fresh profile for each run.

On 2026-12-13 three runs gave paired CPU costs in milliseconds per cycle
of 0.027/0.069, 0.044/0.078 and 0.076/0.136. These replace an earlier
outline-only test that never removed a window. The measurement excludes
actual window closure, screen presentation, inventory and WindowServer CPU.

Middle-click uses the existing immediate removal path. Ordinary closes
require a missing window to be absent from an all-Spaces inventory from
the current poll. A fresh inventory is requested only for eligible removals
when the poll has no current result. A standalone process on the same Mac
took 94 ms on its first query and 6.8 and 6.3 ms on subsequent queries
for 265 IDs. This is a separate measurement of potential latency, not an
end-to-end close benchmark. A failed inventory skips the effect.

The 2026-12-13 focus regression check uses two labeled windows. The
previous build failed because the surviving item had a position animation
and the focus tile had none. The check inspects the pending Core Animation
transaction, including a focus update that replaces the tile with a dot,
a background window close and expansion of a collapsed tab. It verifies
the original and final centers, shared timing and cleanup. This checks
animation parameters without presenting a window.

With labeled windows and focus changes, three paired CPU measurements
were 0.099/0.137, 0.173/0.425 and 0.112/0.154 ms per cycle without/with
animation. The fixture and timing boundaries changed from the icon-only
runs above, so compare only within each pair.

### Opening feedback

On 2026-12-13 the headless one-to-two window simulation measured CPU
milliseconds per cycle without/with opening motion of 0.119/0.142,
0.112/0.151 and 0.111/0.152 in three A B B A runs of 30 cycles per block.
Each cycle includes resetting the initial layout. Checks cover a new
window, the displaced neighbor, late focus, duplicate suppression and
cleanup. They do not measure visible compositing or app launch latency.

The previous window order excludes remembered IDs before reconciliation.
Initial inventory, recent Space or display changes, dragging, Reduce Motion
and Low Power Mode skip the effect. Removals take priority in mixed polls.
Only a new individual window tile animates. A change to a group count
does not replay an entrance.

### Window creation latency

On 2026-12-13 three headless runs measured 54.48/0.85, 58.58/0.53 and
58.10/0.46 ms from synthetic notification to queued refresh. The first
number replays the former 20 ms AX delay plus 30 ms workspace delay in
quiet conditions. The second exercises creation arriving behind a title
change in the revised AX service and a next-turn workspace callback.
These figures exclude delivery from macOS, finding the window, rendering
and display latency. The same check covers title throttling, cancellation,
batched creation and the initial opacity of the incoming item.

Creation can advance an existing deadline. Creation bursts use an 80 ms
interval while ordinary AX traffic retains the 250 ms limit. Launch and
activation refreshes run on the next main queue turn. When a foreground
app activates without a visible inventory entry, LiquidBar checks once
after 80 ms and only requests another refresh if that app is still
frontmost and missing. Idle polling cadence is unchanged.

### Finder window discovery

On 2026-12-13 the installed build logged event inventories taking 119 and
198 ms and AX registration calls taking 156–575 ms on the main thread.
The logs do not identify these as specific Finder opens. Registration now
runs one app at a time on a utility worker. Only the main actor installs
the completed observer source. Finder stays eligible without a folder
window, and its focus signal no longer delays a following creation.

The headless checks binary accepts an explicit `--finder-inventory` option
when Finder is running and accessibility permission already exists. Run it
outside the default AX-disabled harness. It observes registration, compares
production window enumeration with full versus source-specific invalidation
in A B B A A B B A order, and prints counts or timings without titles.
Three comparisons returned matching window IDs in all 24 reads. Median
wall times in milliseconds were 1.23/0.55, 1.91/1.20 and 3.67/1.34.
These were existing windows. The probe neither opens a window nor measures
when the first frame reaches the display. Finder creation has one bounded
35 ms follow-up if a new Finder ID has yet to appear and Finder stays active.
