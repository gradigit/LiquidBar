# Testing

## Fast Test Loop

For background verification while the desktop is in use, run:

```sh
./scripts/check_headless.sh
```

This builds a separate low-priority, single-threaded console program with
the app entry point excluded. It uses a temporary config directory, synthetic
window lists and intercepted capture requests. It checks snapshot invalidation,
focus selection, queue priority, eviction, stale requests, cache delivery,
quiet polling thresholds and idle thumbnail retention
without starting XCTest, launching panels or taking screenshots. Logs are
under the printed directory in `build/artifacts/perf/`. Native layout, input
handling, permissions and actual screenshot latency require separate evidence.

The headless script also draws synthetic metric drawers into a hidden window,
checks hover dispatch and cancellation without mouse movement and records
warm drawing CPU time. This timing excludes window presentation and sampling.

Run `./scripts/check_new_window.sh` after changing the New Window command. It reads
and presses the menus of helper apps that have no windows, so nothing appears on screen.

Full screen cannot be reproduced without taking over the desktop, so its rules are pure
types tested as sequences. After changing them, extend the walk-throughs in
`FullscreenPagesTests.swift`, `FullscreenVideoSignalTests.swift` and
`WindowListStabilizerTests.swift`: entering, the menu bar sliding in, swiping away and
back, changing tabs, leaving, closing, and an app too busy to answer. Include looks taken
mid-animation, where both windows or neither can be listed.

Run `./scripts/check_scope.sh` for the optimized LiquidScopeCore console
checks. It reads real process counters and local session metadata, emits
aggregate timings and counts, and signals only its own disposable children.
It exercises CPU deltas, memory allocation, session conflicts, process
identity, tree preflight and separate stop and force actions. It does not
launch the UI. Add `--extended` to collect 32 warm samples at one-second
intervals and check the harness footprint across metadata refreshes.

Run `./scripts/check_scope_view.sh` to exercise the actual inspector model
with synthetic sessions and render a regular window, compact detached tree,
storage and unavailable inventory offscreen. It drives the native table sort
descriptors in both directions, checks selected identities and exercises
folder estimates on temporary fixtures with symlinks. The window stays hidden. The PNGs do
not capture the desktop or use real process details. Native material effects,
pointer interaction and focus still need interactive verification.

Use `swift build -j 1` to compile both products. To verify
packaging, inspect the nested app in `Contents/Helpers` and check both
signatures. URL delivery, native table layout and visible resource use
require separate interactive verification.

Run the SwiftPM suite:

```sh
swift test -c debug
```

This is the default local and CI gate.

## UI Tests

UI tests are driven by an Xcode project generated from `XcodeGen/project.yml`.

Install XcodeGen:

```sh
brew install xcodegen
brew install jq
```

Generate the project:

```sh
./scripts/generate_xcodeproj.sh
```

Run UI tests:

```sh
./scripts/run_ui_tests.sh
```

Results are written under:

```text
build/artifacts/
build/DerivedData/
```

## App Bundles

Build the release-mode app bundle for release-candidate checks:

```sh
./scripts/build_release_app.sh
open build/release/LiquidBar.app
```

The script ad-hoc signs by default. Set `LIQUIDBAR_CODESIGN_IDENTITY` for a
stable local or Developer ID identity.

Build the developer test bundle when you need a separate stable identity for
TCC permission reset/regrant loops:

macOS privacy settings work best with a stable app bundle:

```sh
./scripts/build_test_app.sh
open -a "$HOME/Applications/LiquidBar Test.app"
```

If unset, `scripts/build_test_app.sh` uses the first available Apple Development
identity and falls back to ad-hoc signing.

## Visual Regression

Compare screenshots:

```sh
LIQUIDBAR_SNAPSHOT_MODE=compare ./scripts/run_ui_tests.sh
```

Record/update baselines deliberately:

```sh
LIQUIDBAR_SNAPSHOT_MODE=record ./scripts/run_ui_tests.sh
```

Baselines live under:

```text
UITests/Baselines/
```

Use `LIQUIDBAR_BASELINE_FLAVOR` for separate display classes when needed.

## WindowServer Crash Gate

`scripts/run_ui_tests.sh` runs through `scripts/windowserver_crash_gate.sh` by
default. The gate fails the run if a new WindowServer crash report appears
during UI automation.

Disable only when isolating tooling issues:

```sh
LIQUIDBAR_CRASH_GATE_WINDOWSERVER=0 ./scripts/run_ui_tests.sh
```

If Xcode cannot initialize UI automation, `scripts/classify_ui_results.sh`
reports `INFRASTRUCTURE_BLOCKED` and exits 87. Treat this as a local automation
environment blocker, not as product correctness evidence.

`scripts/classify_ui_results.sh` also reports `PASS_WITH_HARDWARE_GATE` for
known hardware-dependent failures when strict mode is not enabled. Set
`LIQUIDBAR_UI_GROUND_TRUTH_STRICT=1` to make every UI test failure fail the
classification step.

## Full Local Run

Run SwiftPM tests, UI tests, result classification, and log collection:

```sh
./scripts/run_all_tests.sh
```

Use this before release-oriented changes or broad UI/windowing refactors.
For packaging and notarization checks, use `docs/RELEASE.md`.

## Performance Capture

Capture performance logs while the app is running:

```sh
./scripts/benchmark_performance.sh 30
```

Artifacts are written under:

```text
build/artifacts/perf/
```

Use this when changing event processing, thumbnail capture, rendering, or
multi-display behavior.

For optimization work, use the full baseline/candidate comparison workflow in
`docs/PERFORMANCE.md`. The performance scripts produce parsed summaries,
metadata, run notes, and local ledger entries under `build/artifacts/perf/`.

Validate parser/comparator changes with:

```sh
./scripts/perf_pipeline_selftest.sh
```
