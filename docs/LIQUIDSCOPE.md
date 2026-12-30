# LiquidScope

[한국어](LIQUIDSCOPE.ko.md)

> LiquidScope ships inside the packaged app from v2.0.0. Source builds include
> it with `./scripts/build_release_app.sh` or `./scripts/build_test_app.sh`.
> `swift run LiquidBar` does not include it, and clicks fall back to Activity
> Monitor.

LiquidScope is the process inspector bundled with LiquidBar. Click the CPU, GPU
or RAM indicator on the bar to open it, sorted by that metric, or right-click
empty space on the bar and choose **Open LiquidScope**. It runs only
while its window is open: close the window to quit it.

## Reading the numbers

- **CPU** is a share of total Mac CPU time over the last interval, so 100%
  means every core is busy.
- **Memory** is physical footprint, with a percentage of installed RAM.
- **GPU time** estimates elapsed GPU time for clients that report it. Work
  overlaps, so GPU percentages do not add up. A dash means unavailable.
- **Disk I/O** is traffic per second.

The bar's hover rankings use smoothed CPU and resident memory, so they can
differ slightly from LiquidScope.

## Views

- **Apps** groups each app with the helpers it started. Sort by **Processes**
  to find apps with many helpers, and double-click an app or choose
  **Show Processes** to see its members.
- **My Processes** lists every process you own, including independent workers.
- **Browsers** and **Detached** filter to browser processes and to process
  trees whose parent has exited.
- **Agent Sessions** in the sidebar lists Claude Code and Codex CLI sessions
  with their CPU and memory. A green dot marks a session that is working.
  Use the sort button in the section header, or the context menu, to order
  sessions by name, CPU or memory.
- **Storage** shows home-volume capacity. **Check Folders** estimates the size
  of developer and agent data folders without changing anything. Use the
  magnifying glass beside a result to reveal it in Finder.

Click any column heading to sort, and again to reverse.

## Tree view

Switch the toolbar control from **List** to **Tree**, or press `⌘2` (`⌘1`
returns to List). Processes appear under their parents.

- Each row shows the totals for its whole subtree, and sorting orders siblings
  by those totals, so the heaviest tree is on top.
- Filters and search hide rows but never change totals, so a total always
  matches what **Stop Tree** would stop.
- `←` and `→` collapse and expand. Hold Option to apply that to the whole
  subtree. Expanded rows and the selection survive refreshes.
- App processes show their app name and icon. The top process of each agent
  session is shown in semibold.

## Stopping processes

Right-click a row, in either view, for **Stop Process…**, **Stop Tree (N
Processes)…** and the **Force Quit** versions. Delete asks before stopping the
selection. LiquidScope always shows what it will stop and asks first. A quiet
process may still be needed by something else.

## Agent sessions

A session counts every process it started: its shells, tools, browsers and
their children, including children whose parent has exited. Each process
counts in exactly one session, and an agent started from another agent's
session counts toward the inner session. Apps that a session merely opened,
such as a browser or a password manager, are not counted.

Sessions are identified from Claude Code's local session records and from the
Codex conversation ID on Codex command lines. Some processes cannot be
attributed: the Codex desktop app's shared server and the Codex CLI's main
process carry no conversation ID.

Selecting a session opens its **Overview**; **Processes** shows the process
list. The overview shows:

- Status: Claude Code's own working or waiting state, else recent activity.
- Recent CPU, memory with its peak, process, browser and
  detached counts, and how long the session has run.
- Codex token use, or the size of the Claude Code transcript.
- The session folder with its Git branch, upstream, changed and untracked
  files and last commit.
- TCP ports the session's processes listen on, marked loopback-only or
  reachable from the network. Ephemeral loopback ports, usually agent and tool
  messaging, are grouped.
- The busiest processes, and any detached processes the session left behind,
  with a reviewed **Stop Detached…** action.
- **Check Disk Usage**: a read-only estimate of the folder and its Git,
  dependency and build subfolders, plus the agent's transcripts.

CPU history and peak memory cover the time LiquidScope has been sampling. Git
runs with optional locks off and the repository's file-system monitor
disabled. Sorting by CPU uses a smoothed value, so rows move only when a
session stays busier.

To jump to the terminal tab that runs a session, click the terminal icon on
its sidebar row, double-click the row, or press **⌘J** while the session or
one of its processes is selected. LiquidScope follows the session's parent
processes to the terminal app and selects the tab with the matching TTY in
Ghostty, Terminal or iTerm2. Other terminal apps are brought to the front.
The first use asks for Automation permission to control the terminal app.
Sessions inside tmux or without a terminal app have no button.

## Resource details

Toggle **Resource details** in the toolbar for load per logical CPU, network
throughput on the Mac's `en` interfaces and estimated power for the selected
row, or for the top row when nothing is selected. App power includes only the
members LiquidScope can read. The panel starts sampling when opened and needs
two readings before it shows rates.

Temperature on the bar opens Activity Monitor instead.
