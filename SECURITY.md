# Security Policy

## Supported Version

Security fixes target the current `main` branch.

## Reporting

If you find a vulnerability, use GitHub private vulnerability reporting when it
is enabled for the repository. If that is not available, open a minimal issue
that states there is a security concern without publishing exploit details.

## Project Boundaries

LiquidBar uses macOS Accessibility, Core Graphics, AppKit, and
ScreenCaptureKit capabilities. Changes that expand permissions, add new
interprocess communication, or capture additional window data should include
tests and documentation describing why the permission is needed.

## Permission Model

LiquidBar asks for powerful macOS permissions only for features that need them:

- Accessibility: focusing, hiding, minimizing, closing, and resizing windows.
- Screen Recording: capturing static window thumbnails for previews and the
  keyboard switcher.
- Input Monitoring: intercepting Cmd-Tab style shortcuts before macOS handles
  them.
- Automation: optional provider or media-control actions that need to control
  another app.

Update checks are network calls to the canonical GitHub release namespace.

CPU and RAM hover details sample process names, PIDs, parent links, terminal
devices, CPU and resident memory while the tooltip is open. Session labels
come from local Claude session metadata and Codex managed-process records.
Attribution checks process birth times. These details are displayed locally.
Terminal tab selection uses the existing Accessibility grant to list native
tab buttons and press the selected button in the requested window.

The Claude bridge caches quota windows and a display label per profile. When a
status line identifies a transcript under its own settings directory, the
bridge checks a bounded prefix for a matching session-owner header and hashes
the account identifier for the cache directory. An alias can supply a label
with `LIQUIDBAR_USAGE_PROFILE`. For a separate `CLAUDE_CONFIG_DIR`, connect
the bridge with that environment so it preserves that profile's status line.
Codex hover queries use the local CLI's account and rate-limit methods with
each named profile's `CODEX_HOME`. Discovery checks for auth-file existence.
Credentials are handled by the CLI.
Launch at Login and Dock auto-hide are user-visible system settings, not TCC
privacy permissions.

The code is open source so users can audit the permission-sensitive paths,
build the app themselves, and disable features they do not want in
`config.json`. Do not add opaque network services or background capture loops
without documenting the data flow and adding tests.

## Release Trust Model

Official update metadata must come from the project-owned
`gradigit/LiquidBar` GitHub repository. The app should only present or open
release URLs under `https://github.com/gradigit/LiquidBar/releases/tag/...`.

Release builds should be signed and notarized before distribution. GitHub
Actions used for CI or release automation should be pinned to reviewed commit
SHAs, and any workflow that publishes artifacts should document who can approve
or trigger that release path.

Do not publish `LiquidBar Test.app` or any bundle using the
`com.liquidbar.test` identifier as an official artifact.
