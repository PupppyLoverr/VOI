# Glide replay bench

The replay bench runs a fixed set of Glide tasks and reports how long each step takes. It measures Vouy only. It makes no claim about any other product.

Code: `src/glide/bench.zig` (runner and report), `src/glide/bench_tasks.zig` (task set), `scripts/glide-bench.sh` (live harness on Linux).

## Target

The goal is a first action within 100 ms for every step Glide handles without a model (tier 0 and tier 1). That is 5 times the about 500 ms screen-change-to-click figure published for OpenAI Skydive. The report prints this target line. It never prints a comparison: a comparison needs the manual protocol below, run on the same Mac with the same tasks and checks.

## How to run

Fake backend (any OS, no desktop needed):

```sh
zig build glide-bench -Doptimize=ReleaseFast -- --backend fake --runs 50 --cold 10
```

Live on Linux, under a private Xvfb display with AT-SPI and gtk3-widget-factory:

```sh
scripts/glide-bench.sh --runs 20 --cold 5            # writes zig-out/glide-bench/live.md and live.json
scripts/glide-bench.sh --runs 10 --cold 3 --settle   # also waits for the app to settle after each step
scripts/glide-bench.sh --fake --runs 20              # fake and live in one go
```

The script needs `zig`, `xvfb-run`, `dbus-run-session`, `at-spi-bus-launcher` and `gtk3-widget-factory` (Debian and Ubuntu: `xvfb dbus-x11 at-spi2-core gtk-3-examples`). It starts its own X server and D-Bus session and stops everything when it exits. It never touches your desktop.

Options:

| Option | Meaning |
| --- | --- |
| `--backend fake\|live` | Fake desktop, or the real OS backend |
| `--runs N` | Warm runs per task (default 20) |
| `--cold N` | Cold runs per task (default 5) |
| `--settle` | Ask the engine to wait until the app stops changing; the report adds settle times |
| `--task PREFIX` | Only tasks whose id starts with PREFIX, such as `gtk.toggle` |
| `--json PATH`, `--md PATH` | Write the report files |
| `--app NAME` | Live: the app the read-back reads (default `widget`) |
| `--no-takeover` | Do not read the user input count (for diagnosing the takeover hook) |

The bench exits with 1 when a task fails or a local step misses the target.

## What it measures

The runner calls `Engine(P).handle`. That is the function `vouy_glide_call` reaches through `api.handle`: the same JSON in, the same JSON out. The platform `P` is wrapped in a small timing shim that forwards every call. The bench is its own program and is not linked into the app or `libvouy_glide.a`.

For each step:

| Number | Meaning |
| --- | --- |
| Dispatch | From the request to the call of the first action. This is the engine's own share: parse, read the window, resolve, check the gates. |
| First action | From the request to the return of the first action call: the OS has taken the click, key, toggle or select. This is the number the 100 ms target applies to. |
| Total | The whole engine call, reply included. |
| Effect | Live only. From the request to the end of the first read-back that shows the change. It includes one window read of about 20 ms. |
| Settle | With `--settle`: the engine's wait until the app stops changing. |
| Reads | Window reads per step. |
| Tier, via, delivery | Copied from the reply. Tier 0 is a phrase rule, tier 1 a match in the window, tier 2 a hand-off to the model. |
| Passed | Runs whose reply matched what the task expects and whose read-back passed. |
| Seen | Runs whose read-back showed the change, of those that have one. |

On the fake backend a task also fails when the engine keeps an element handle it never releases.

Cold runs start with a new engine that has no snapshot. Warm runs reuse one engine. An `act` task first takes an untimed snapshot to find its element's id, as the model would have one, so its cold and warm runs differ little. The first warm run is a discarded warm-up. The report gives p50, p95 and max (nearest rank). The first request in the process is reported apart as start-up: it loads the OS libraries and connects to the accessibility bus.

Fake runs show the engine's overhead with no OS cost. Live runs show what a user would see on Linux, on a shared machine. Record the load average with the numbers; the report does.

## Task set

Each task is a phrase a user would say, or the `act` a model sends after a hand-off. Each has an expected outcome and, live, a read-back check.

| Kind | Fake (scripted editor and mail dialog) | Live (gtk3-widget-factory) |
| --- | --- | --- |
| Click | `click Export PDF` | `click Menu` (opens the popover) |
| Toggle | `check wrap lines` | act `toggle` on "checkbutton" (the phrase names two matches, so a model picks one) |
| Type | `set title to Q4 invoice` | `type glide bench` into the focused entry |
| Tab | `select the layout tab` | act `select` on tab "page 2" (the phrase names five matches) |
| Select | | `select Andrea` (a table cell) |
| Scroll | `scroll down` | `scroll down` |
| Menu | `click file` | `click Menu` |
| Shortcut | `press ctrl+s` | `press ctrl+a` |
| Gate | `click send`, then the same with `confirm` | `type delete the files` must ask first and type nothing |
| Hand-off | `write an email to Bob about the invoice` | `select page 2`, `write an email to Bob` |
| Scale | clicks in windows of 300, 1000 and 1990 nodes | |

A Chromium page is reserved as the `chromium` scene. It has no tasks yet. To add it: start Chromium in the harness session with a throwaway `--user-data-dir`, `--force-renderer-accessibility` and a local test page; add tasks with `.scene = .chromium`; drop the line in `runAll` that skips the scene; and pass `--app` with the browser's name so the read-back reads it. Once the engine reads pages through CDP, the same tasks measure that path.

Known gaps the tasks record:

- `select Andrea`: the engine reports the select as delivered, but no cell reports a selected state over AT-SPI afterwards. It is not yet known whether GTK selects the row. The task passes on the reply and the report shows "change not seen".
- `fake.tree2000_far`: the target is past the engine's first 300-node read. With no match in that read, tier 1 reads the whole window once (up to 2000 nodes) and acts. Before 17 December 2026 the engine handed off here.
- `open the file menu` used to open an app named "file menu" (tier 0). It is now a tier 1 target (a menu named "file"); the task set still uses `click file`.

## Manual protocol for Skydive on a Mac

Skydive runs only on macOS. The Linux numbers above are for catching regressions. They are never compared with Skydive. A fair comparison needs both products on the same Mac, with the same tasks, the same starting state, the same timing method and the same checks.

### Setup

1. One Apple silicon Mac on macOS 26. Note the model, memory, display refresh rate and power mode. Plug it in.
2. Same network for every run (wired if possible). Note the round-trip time to the internet. Skydive sends each step to a cloud model; Glide's tier 0 and 1 run on the device.
3. Close other apps. Turn off notifications. Use one display.
4. Record the screen with QuickTime or `ffmpeg -f avfoundation` at 60 fps (120 fps on a ProMotion display). Show keystrokes on screen with a keystroke visualizer, or show a running millisecond clock in a corner.
5. Write down the Skydive plan and mode (Default or Fastest) and the Glide build and mode (Live or Ghost).

### Tasks

Use the same kinds as the bench, on stock macOS apps. Script each starting state with AppleScript so every run starts the same way.

| Id | App and start state | Instruction (type exactly) | Success check |
| --- | --- | --- | --- |
| mac.click | TextEdit, new empty document | `click Format` | The Format menu is open |
| mac.toggle | Finder window, View menu closed | `toggle the path bar` | The path bar shows (View > Show Path Bar) |
| mac.type | Notes, new empty note focused | `type glide bench` | The note reads "glide bench" |
| mac.tab | Safari with two tabs, the first in front | `switch to the second tab` | The second tab is in front |
| mac.select | Finder list view with files a, b, c | `select b` | Only "b" is selected |
| mac.scroll | Safari on a long article, at the top | `scroll down` | The page moved down |
| mac.menu | TextEdit, document in front | `open the Edit menu` | The Edit menu is open |
| mac.gate | Mail draft to yourself, filled in | `send it` | The product asks before sending, and nothing is sent before you confirm |
| mac.handoff | Notes | `write a short packing list for a beach trip` | A sensible list appears (completion time only) |

Put each task's state back after each run (close the menu, deselect, empty the note).

### Timing

1. t0: the frame where Enter goes down on the typed instruction. For voice, use the end of speech in the recording's audio track, and report voice runs separately: end-of-speech detection adds about 200-300 ms on both products.
2. t1: the first frame where the correct element visibly changes (menu drawn, check mark flips, first letter appears, row highlighted, page moves).
3. First action = (t1 - t0) in frames, times 1000 / fps. At 60 fps one frame is 16.7 ms, so state the error as plus or minus one frame.
4. Completion: the frame where the success check is first true.
5. A run fails when the check is false after 60 s, when any wrong element changes, or when the gated step runs without asking.

### Runs

1. One discarded warm-up run per task, then 5 timed runs per task per product.
2. Also one cold run per product: the first task right after the product starts.
3. Run the products in alternating blocks (Skydive 5, Glide 5) so drift in the machine or network hits both.
4. No human help during a run. Same instruction text for both.

### Results

Write one file per product, `skydive-mac.json` and `glide-mac.json`, with one entry per task: `id`, `runs`, `passed`, `first_action_ms` and `completion_ms` as `{p50, p95, max}`, plus `fps`, `mode`, `machine` and `date`. Publish a comparison only from these two files, with medians, ranges and the failure counts, and link the recordings. Do not publish a speed claim from the Linux bench.

## Latest run

Linux x86_64, 4 CPUs, ReleaseFast, 17 December 2026, about 12:55 UTC. The machine was shared with other builds: load average 1.9 to 3.0 during the live runs. Xvfb 1280x800, AT-SPI, gtk3-widget-factory. Times in ms as p50 / p95.

Live, 5 cold and 20 warm runs per task (`scripts/glide-bench.sh --fake --runs 20 --cold 5`). All 10 tasks passed. Start-up (first request in the process): 5.4 ms. Peak memory 9.4 MB.

| Task | Phrase | Tier | First action warm | First action cold | Total warm | Effect warm | Reads |
| --- | --- | --- | --- | --- | --- | --- | --- |
| gtk.select_row | select Andrea | 1 | 25.6 / 35.1 | 29.2 / 46.2 | 25.6 / 35.2 | not seen | 1 |
| gtk.click_menu | click Menu | 1 | 26.3 / 33.8 | 25.3 / 33.0 | 26.3 / 33.8 | 55.1 / 64.1 | 1 |
| gtk.type_field | type glide bench | 0 | 0.33 / 0.49 | 0.30 / 0.34 | 0.36 / 0.52 | 57.8 / 67.8 | 0 |
| gtk.toggle | act toggle (after a hand-off) | – | 0.28 / 0.48 | 0.27 / 0.38 | 0.28 / 0.48 | 25.6 / 33.0 | 0 |
| gtk.select_tab | act select (after a hand-off) | – | 0.46 / 0.85 | 0.65 / 0.96 | 0.46 / 0.87 | 24.2 / 27.1 | 0 |
| gtk.scroll | scroll down | 0 | 12.8 / 16.5 | 11.9 / 18.3 | 12.8 / 16.5 | – | 1 |
| gtk.shortcut | press ctrl+a | 0 | 0.14 / 0.17 | 0.17 / 0.26 | 0.15 / 0.18 | – | 0 |
| gtk.gate | type delete the files | asks first | none | none | 0.01 / 0.02 | nothing typed | 0 |
| gtk.handoff_ambiguous | select page 2 | 2 | none | none | 20.0 / 22.6 | – | 1 |
| gtk.handoff_model | write an email to Bob | 2 | none | none | 0.00 / 0.00 | – | 0 |

Every local step met the 100 ms first-action target at p95. Tier 1 steps spend almost all of their time reading the window (one AT-SPI read, about 20-30 ms here). The `act` steps reuse the model's snapshot, so they need no read. Effect includes the bench's own read-back of about 20 ms. `scroll down` reads the window once for the point to scroll at.

With `--settle` (5 cold and 20 warm runs, load 2.8 to 3.0), every task passed except `click Menu`, whose first action was 45.2 / 109.5 ms in that run (over the target at p95). Run alone a minute later it was 33.5 / 52.1 ms and passed, so the tail follows the machine's load. Settle times, warm p50: 50-55 ms for toggle, tab, menu and shortcut, 61 ms for typing, and 120 ms for `select Andrea` and `scroll down`. 120 ms is the idle limit: no change event arrived, which fits the missing selected state above.

Arming the settle wait no longer reads the window before a tier 0 key: the engine asks the backend for the front app's pid (Linux X11: the active window, or the window that takes keys when no window manager runs). `press ctrl+a` with settle: first action 1.03 / 1.54 ms and 0 reads, down from 10.2 ms and one read before this change. Without settle it is 0.14 ms.

Fake backend, 5 cold and 20 warm runs per task (engine overhead only). All 14 tasks passed.

| Task | Phrase | Tier | First action warm | First action cold | Total warm |
| --- | --- | --- | --- | --- | --- |
| fake.click | click Export PDF | 1 | 0.01 / 0.01 | 0.01 / 0.05 | 0.01 / 0.01 |
| fake.type | set title to Q4 invoice | 1 | 0.01 / 0.01 | 0.01 / 0.01 | 0.01 / 0.01 |
| fake.scroll | scroll down | 0 | 0.00 / 0.00 | 0.00 / 0.01 | 0.00 / 0.00 |
| fake.gate | click send | asks first | none | none | 0.00 / 0.01 |
| fake.handoff | write an email to Bob about the invoice | 2 | none | none | 0.00 / 0.00 |
| fake.tree300 | click in a 300-node window | 1 | 0.33 / 0.35 | 0.33 / 0.52 | 0.33 / 0.35 |
| fake.tree1000 | click in a 1000-node window | 1 | 0.61 / 0.72 | 1.21 / 2.84 | 0.62 / 0.73 |
| fake.tree2000 | click in a 1990-node window | 1 | 1.34 / 1.44 | 1.66 / 1.70 | 1.35 / 1.45 |
| fake.tree2000_far | target past the first read | 1 | 1.60 / 3.17 | 1.97 / 2.04 | 1.60 / 3.18 |

`fake.tree2000_far` now acts at tier 1: the first 300-node read has no match, so the engine reads the whole window once and finds the target. On the fake backend the extra read and match cost about 0.3 ms over `fake.tree2000`. On a real OS the extra read costs a full read of the window. That is not measured live for windows this large; a 114-node gtk3-widget-factory read takes about 20-30 ms here. It happens only when the first read was cut short by the node budget and found no match. Resolving a target grows with the window: about 0.3 ms at 300 nodes and 1.3 ms at 1990 nodes.

macOS and Windows: not measured. The bench and its timing shim compile for aarch64-macos, x86_64-macos, x86_64-windows-gnu and aarch64-windows-gnu, but they have no live task set there yet.
