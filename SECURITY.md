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

- Accessibility: focusing, hiding, minimizing, closing, and resizing windows,
  including window commands, zone snapping, the zone editor's live snapping
  and workspace restore. While zones are enabled, a global monitor observes
  left mouse button and modifier-key changes to detect a Shift-drag. It reads
  no other keys, and it identifies the dragged window from the WindowServer
  window list. For running pinned apps, LiquidBar also reads the unread badge
  shown on their Dock icons. Badges stay in memory and are not logged. When you
  rest the pointer on an item or click it, LiquidBar can read that app's menu
  titles to find its New Window command, and it presses the command only when
  you ask for a new window. Menu titles are not logged. **Quit** in an item's
  menu asks the app to quit normally and never forces it.
- Screen Recording: capturing static window thumbnails for previews and the
  keyboard switcher. With previews enabled and existing permission, moving
  toward a visible window item can prepare one missing thumbnail in memory.
  The opt-in headless capture benchmark targets the installed bar itself.
  It writes numeric diagnostics only, never the captured images.
- Input Monitoring: intercepting Cmd-Tab style shortcuts before macOS handles
  them.
- Automation: optional provider or media-control actions that need to control
  another app. The bundled LiquidScope helper carries the Apple Events
  entitlement only to select an agent session's tab in Ghostty, Terminal or
  iTerm2 when asked. The device path is passed as a script argument.

Update checks are network calls to the canonical GitHub release namespace.

CPU and RAM hover details sample process names, PIDs, parent links, terminal
devices, CPU and resident memory on approach and while the tooltip is open. Session labels
come from local Claude session metadata and Codex managed-process records.
Attribution checks process birth times. These details are displayed locally.

LiquidScope is a separately signed companion. Its only URL inputs select
the CPU, GPU or memory view. No URL can initiate a process action. While open,
it reads user process counters, GPU client times from the I/O Registry and
parent links. For likely agent workers
and browsers it inspects a transient argument and environment buffer for
the two session UUID variables, then wipes the buffer. It reads bounded
launch records and can look up those thread titles and recorded working directories in local Codex SQLite
stores read-only. Titles may contain private content. The inspector does
not log or upload these details. Session labels indicate possible origin,
never authority to terminate a process.

A session's overview reads more from the same local records: Claude Code's
status, version and start time, and from Codex's store the model, reasoning
effort, token count, Git branch and transcript path. It reads a transcript's
size with one `lstat`, never its contents. While the overview is open it lists
the session processes' listening TCP ports from kernel socket metadata only, no
traffic. It runs `git status` and `git log -1` in the session's recorded folder
with optional locks off, the repository's file-system monitor hook disabled,
`GIT_*` variables removed and an 8 second limit. A repository's other
configured filters can still run, as in any `git status`. **Check Disk Usage**
runs `du` on that folder and fixed subfolders only when asked, and only inside
the home folder. Stop actions on a session's detached processes use the same
confirmation and preflight as any stop.

Storage reads local volume capacity. Check Folders runs the system du tool
directly on fixed developer and agent directories, one at a time. It skips
linked roots, avoids following nested symlinks and stays on each filesystem.
Only summary sizes are displayed. The companion can reveal a result in Finder
and has no file deletion action.

Stop requests require local confirmation. Stop and Stop Tree send SIGTERM to
a fixed preview of processes. Force Quit and Force Quit Tree send SIGKILL and
are separate, explicitly labeled actions. The
companion checks process identity, ownership and parent before signaling
without elevated privileges. PID-based signaling still carries a narrow
race if the process exits and its PID is recycled between checks and delivery.

Terminal tab selection uses the existing Accessibility grant to list native
tab buttons and press the selected button in the requested window.

The Claude bridge caches quota windows and a display label per profile. When a
status line identifies a transcript under its own settings directory, the
bridge checks a bounded prefix for a matching session-owner header and hashes
the account identifier for the cache directory. The search is limited to
the first 16 complete lines within 8 KiB. The optional local file
`usage-profiles/claude/names.json` maps hashed account directory names to
display names. Named accounts use their own readings and ignore the old
unattributed shared reading. An alias can supply a label
with `LIQUIDBAR_USAGE_PROFILE`. For a separate `CLAUDE_CONFIG_DIR`, connect
the bridge with that environment so it preserves that profile's status line.
Codex hover queries use the local CLI's account and rate-limit methods with
each named profile's `CODEX_HOME`. Discovery checks for auth-file existence.
Credentials are handled by the CLI.
The Codex tile also watches `~/.codex/sessions` with FSEvents. On a change it
reads at most the last 256 KiB of the newest session file and decodes only
lines containing a `rate_limits` record. Prompts, replies and paths in those
files are skipped, and nothing from them is stored except the usage
percentages and reset times.
Desktop layouts read the macOS Spaces preferences to tell desktops apart.
Saved workspaces store bundle identifiers, window IDs and frames, never window
titles or document paths.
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

Releases from `v2.0.3` are signed with LiquidBar's own self-signed certificate
(SHA-1 `D07D3875C3A0BD3DD9E5E668AAE7B16BF2058839`), which gives every version
the same identity. They are not notarized. LiquidBar installs an update only
when the user asks, and only if:

- the archive comes from this repository's release downloads and matches the
  SHA-256 GitHub reports for it;
- every file in the unpacked app passes a strict signature check, and the signer
  is that certificate;
- the app inside has the version that was announced.

A failed check leaves the installed app unchanged. The private key is held by the
maintainer and is never stored in the repository or in CI. Anyone holding it
could sign a build that macOS treats as LiquidBar, so report a suspected leak
privately.

GitHub
Actions used for CI or release automation should be pinned to reviewed commit
SHAs, and any workflow that publishes artifacts should document who can approve
or trigger that release path.

Do not publish `LiquidBar Test.app` or any bundle using the
`com.liquidbar.test` identifier as an official artifact.
