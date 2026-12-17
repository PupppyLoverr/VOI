# Glide engine

The Glide engine is Vouy's native computer-use layer. It reads the screen as a compact text tree (the Desktop DOM) instead of screenshots. It acts on elements directly through each OS's accessibility API, so it does not have to move the user's pointer.

It is written in Zig under `src/glide/` and linked into the app binary. The app calls it in process through three C functions. There is no Python, PowerShell or helper process in the loop.

Build and test it on its own:

| Command | What it does |
| --- | --- |
| `zig build glide-test` | Runs the engine's unit tests on the host |
| `zig build glide-lib -Doptimize=ReleaseSmall` | Builds `libvouy_glide.a` to measure its size |
| `zig build glide-check -Dtarget=aarch64-macos` | Compiles the engine for another OS (also `x86_64-windows-gnu`, `x86_64-linux-gnu`) |

## Layout

| File | Job |
| --- | --- |
| `glide.zig` | Front door. Imports only its own files. |
| `abi.zig` | `vouy_glide_call`, `vouy_glide_free`, `vouy_glide_version` |
| `api.zig` | Parses a JSON request, runs it, writes the JSON reply. Generic over the backend so tests use `platform/fake.zig`. |
| `dom.zig` | Nodes, stable ids, pruning, compact text, diffs |
| `phrase.zig` | Tier 0: commands that need no model |
| `resolve.zig` | Tier 1: fuzzy match a spoken target against the DOM |
| `safety.zig` | Sensitive apps, destructive actions, untrusted text |
| `plan.zig` | Validates an action batch from a model |
| `backend.zig` | The platform contract and comptime selection |
| `platform/linux.zig` | AT-SPI 2 (`libatspi`) for the tree and actions; XTest (`libXtst`) for input on X11 |
| `platform/darwin.zig` | `AXUIElement` (ApplicationServices) for the tree and actions; `CGEvent` for input |
| `platform/windows.zig` | UI Automation (COM) for the tree and patterns; `SendInput` for input |
| `platform/fake.zig` | A scripted desktop for tests |
| `platform/none.zig` | Everything else |

Backends open OS libraries with `std.DynLib` on first use. Nothing is linked at build time. If a library or permission is missing, the call returns `Unsupported` or `PermissionDenied`, and the app falls back to its older path.

Every call to another app is bounded, so a hung app cannot stall the engine:

| OS | Bounds |
| --- | --- |
| macOS | AX reads time out after 0.25 s, actions after 1 s. A snapshot stops after 3 read timeouts, and one read timeout already makes it incomplete. |
| Windows | UI Automation connects within 1.5 s and answers a call within 1 s. A window that does not answer the one-call tree read in time is read level by level instead. A window Windows marks as hung (`IsHungAppWindow`) fails at once with `action_failed`. |
| Linux | AT-SPI calls time out after 0.8 s, bulk D-Bus reads after 2 s. A snapshot fails after the first bulk read that times out, and a window that does not answer at all reads as incomplete, never as an empty complete tree. The wall-clock budget below starts once the window is found. Finding it is not bounded by that budget: an app that times out while the engine scans for the window (newest first) costs its 0.8 s timeouts once, then is skipped for 5 s. An app that answers, however slowly, is not skipped. A snapshot by name that skipped such an app and found nothing fails with `action_failed`, not `not_found`, since the app asked for may be the one not answering. |

A snapshot also has a wall-clock budget: `deadline_ms` from the request, else 250 ms (1 s on macOS, where every element is a separate call). A walk that runs out of it keeps what it has read and reports `"complete": false`. A walk that runs out of its own read budget, which grows with `max_nodes`, also reports `"truncated": true`, so a read with a bigger `max_nodes` can see more. The time budget stops further calls to the app, not the reading of answers already received: elements that came in the one-call tree read (Windows) or the bulk read (Linux) are always walked.

To check a `set_value`, each backend reads the element's value back: `AXValue` on macOS, `ValuePattern` on Windows, and the AT-SPI Value or Text interface on Linux, whichever `set_value` wrote.

## Request format

Every request is one JSON object with an `op`. Every reply is one JSON object with `"ok": true|false`. A failed reply has `"error"` (a short message for the model) and `"code"`: one of `bad_request`, `unsupported`, `permission`, `not_found`, `action_failed`, `blocked`, `needs_confirmation`, `stale`, `halted` or `internal`.

The engine keeps the last snapshot. Element ids (`e12`) refer to it. An id stays the same across snapshots while the element keeps its role, name and position in the tree. Ids carry over only from the snapshot just before, so the fresh read inside `do` and `find` takes at least as many nodes as the current snapshot holds (up to 2000, with the 1.5 s budget above 300). A later `snapshot` with a smaller `max_nodes` still forgets the ids of the elements it does not reach: they get new ids when read again, and their old ids reply `not_found` (ids are never reused).

### Revisions

Every `snapshot` and `find` reply carries `"rev"`, a number that goes up whenever a new read of the screen would show different text (other nodes, values, positions, states, app or window). Reading an unchanged window again keeps the same `rev`, also when `do` or `find` read it.

`act`, `do`, `input` and `batch` accept an optional `"rev"`. If it is not the current revision, or there is no current snapshot, nothing is sent and the reply is:

```json
{"ok":false,"code":"stale","error":"snapshot rev 3 is out of date (now rev 5): the screen changed; take a new snapshot and use its ids","delivery":"not_delivered","rev":5}
```

A `rev` on a batch is checked once before the first step. A `rev` on a step is checked when that step runs, so it fails if an earlier step read a changed window.

### Delivery

Replies to `act`, `input` and `do` say how far an action got in `"delivery"`:

- `delivered`: an element action (or the OS, for opening an app or URL) reported success.
- `unverified`: synthetic input was posted, or a read-back did not match. Nothing confirms it landed.
- `not_delivered`: on every failed reply of these ops. The engine refused before sending anything, or the OS reported a failure. An action that timed out may still have happened.

`do` replies that hand off to the model (`"done": false`) or had nothing to do (`"steps": []`) have no `delivery`. `via` stays as before.

### `probe`

```json
{"op":"probe"}
```

```json
{"ok":true,"backend":"atspi+xtest","tree":true,"actions":true,"input":true,"reason":"","version":"0.1.0","halted":false}
```

`halted` is true while the emergency stop is on (see `halt`).

`reason` can be set while everything is true. On macOS without Screen Recording it says `grant Screen Recording for full window contents ...`: the tree still works, but on macOS 26 a window's children can come back nearly empty until it is granted.

### `snapshot`

Reads the focused app's front window.

```json
{"op":"snapshot","max_nodes":300,"app":"","diff":false,"query":"","deadline_ms":0}
```

- `max_nodes`: default 300, capped at 2000.
- `deadline_ms`: a wall-clock budget for reading the tree, capped at 60000. 0 (the default) uses the backend's own budget. Backends that cannot stop early ignore it.
- `app`: read this app instead of the focused one (case-insensitive substring).
- `diff`: when true and a previous snapshot exists, `text` holds only the changes. A read that stopped early for a reason other than the node budget gets the full text, so elements it did not reach are not reported as removed.
- `query`: when set, keep only nodes whose name, value or role matches, plus their ancestors.

```json
{
  "ok": true,
  "app": "Firefox", "window": "Invoice Q4 — Mozilla Firefox", "pid": 4121,
  "screen": {"w": 1920, "h": 1080},
  "nodes": 87, "masked": false, "diff": false,
  "truncated": false, "complete": true, "rev": 4,
  "text": "APP: Firefox — \"Invoice Q4 — Mozilla Firefox\" [1920x1080]\n[e1] button \"Share\" @1280,44 [press]\n..."
}
```

- `truncated`: the node budget ran out.
- `complete`: false when the read stopped early (the node budget, a deadline or an app that stopped answering), so elements may be missing.
- `rev`: see [Revisions](#revisions).

The compact text form has one line per node:

```text
[e<id>] <role> "<name>" ="<value>" @<cx>,<cy> [<actions>] <states>
```

- Children are indented two spaces per level below their nearest kept ancestor.
- `"<name>"` is omitted when empty. If the name is empty, the description is used instead.
- `="<value>"` appears only when the value is non-empty and differs from the name.
- `@cx,cy` is the element's centre in screen pixels.
- `[<actions>]` lists any of `press`, `set`, `focus`, `toggle`, `select`, `expand`, `scroll` and `menu`.
- States, separated by spaces, can be `focused`, `disabled`, `checked`, `selected`, `expanded`, `editable` and `offscreen`.
- Quotes and newlines inside strings are escaped as `\"` and `\n`.

Pruning keeps every node that has an action, a name, a value or a kept descendant. It drops empty unnamed layout groups and moves their children up a level.

In a diff, each line starts with `+` (added), `-` (removed, id only plus its old role and name) or `~` (changed, the new line). The header line says `DIFF since previous: +3 -1 ~2`. If the app or window changed, the engine sends a full snapshot and sets `"diff": false`.

If the focused app is sensitive (password managers, keychains, the system authentication dialog, or apps listed in `mask_apps`), `text` is only the header plus `MASKED: sensitive app`, and `masked` is true. On macOS the app name is the localized one, except that an app whose executable is on the sensitive list (`Keychain Access`, `Passwords`, `SecurityAgent`, ...) is reported by its executable name, so masking does not depend on the system language.

### `act`

Acts on an element without moving the pointer.

```json
{"op":"act","id":"e5","action":"press"}
{"op":"act","id":"e2","action":"set_value","value":"Invoice Q4 Final"}
```

- `action` is one of `press`, `set_value`, `focus`, `toggle`, `select`, `expand`, `collapse`, `scroll_into_view` or `show_menu`.
- `id` accepts `"e5"` or `5`.
- If the element does not support the action directly, the engine falls back to synthetic input: a click at the element's centre for `press`, or focus, select-all and type for `set_value`. The reply then says `"via":"input"` instead of `"via":"element"`.
- `"live": true` forces synthetic input. `"ghost": true` forbids the fallback.
- `"rev"`: refuse if the screen changed since that snapshot (see [Revisions](#revisions)).
- `"observe": true`: read the window again right after acting and add `rev`, `complete` and `diff` to the reply. `diff` is the diff text against the snapshot acted on, or the full text (starting `APP:`) if the window changed or the read stopped early. The read uses the node budget of the snapshot acted on. A slow app may not have changed yet. If the read fails, the reply has no `diff`.

```json
{"ok":true,"id":"e5","via":"element","delivery":"delivered"}
{"ok":true,"id":"e2","via":"element","delivery":"unverified","verified":false,"observed":"Invoice Q4"}
```

After an element `set_value`, the engine reads the value back when the backend can. `verified` says whether it matches (ignoring surrounding spaces). If not, `delivery` is `unverified` and `observed` holds what the element shows (cut to 200 bytes). Password fields are never read back. The read-back holds at most 1 KiB, cut on a character boundary. A read-back that fills it to within 3 bytes counts as verified when it is the start of the value.

### `find`

Tier 1 matching without acting.

```json
{"op":"find","query":"export pdf","limit":5}
```

```json
{"ok":true,"rev":4,"complete":true,"matches":[{"id":"e5","score":0.97,"line":"[e5] button \"Export PDF\" @1340,44 [press]"}]}
```

If `complete` is false, a better match may be missing from the list.

### `do`

Runs a natural-language command when tiers 0 and 1 can handle it alone. Otherwise it reports that a model is needed, so the app can send it on.

```json
{"op":"do","text":"click export pdf","confirm":false,"ghost":false}
```

```json
{"ok":true,"done":true,"tier":1,"steps":[{"action":"press","id":"e5","via":"element"}],"delivery":"delivered","say":"Pressed Export PDF"}
{"ok":true,"done":false,"tier":2,"reason":"needs_model"}
{"ok":true,"done":false,"tier":2,"reason":"needs_model","detail":"5 elements match \"page 2\": e12 radio \"Page 2\", e20 tab \"page 2\", e31 tab \"page 2\", e40 tab \"page 2\", e52 tab \"page 2\"; act on one by id","rev":7}
{"ok":false,"code":"needs_confirmation","error":"\"Send\" sends a message. Confirm to continue.","delivery":"not_delivered","kind":"send","steps":[...]}
```

A reply with `"done": false` may carry a `"detail"` saying why the engine handed the command on.

Tier 0 phrases:

| Phrase | Action |
| --- | --- |
| `open <app>`, `open up <app>`, `launch <app>`, `start <app>` | Open the app |
| `go to <url>`, `open <domain.tld>` | Open the URL |
| `switch to <app>` | Open or focus the app |
| `scroll up/down/left/right [a lot]` | Scroll |
| `press <combo>`, such as `press cmd+s` or `press ctrl shift t` | Key combination |
| `type <text>`, `type in <text>`, `write "<text>"` | Type the text into the focused element |
| `find "<text>"`, `find <text> on this page`, `search this page for <text>`, `search for <text> on the page` | The find shortcut, then the text |
| `copy`, `paste`, `undo`, `redo`, `select all`, `save`, `new tab`, `close tab`, `find` | Platform shortcuts |

When a phrase could also be a request, it goes to the model. A slow answer costs less than text typed into the wrong place:

- Only `type` types unquoted text. `write` types only quoted text, so `write an email to Bob about the invoice` goes to the model.
- Text or a value that describes what to write instead of being it goes to the model. This is text of more than one word that starts with `a`, `an`, `the`, `this`, `that`, `these`, `those`, `my`, `your`, `his`, `her`, `their`, `our`, `some`, `me`, `up`, `out`, `what`, `whatever`, `today's`, `tomorrow's`, `yesterday's`, `it`, `them`, `something`, `anything` or `everything`, and the single words `it`, `this`, `that`, `them`, `something`, `anything`, `everything` and `whatever`. Examples: `type a reply to Sam`, `type up the notes`, `type the password`, `type it again`, `enter my email in the email field`, `set the title to something catchy`. Quote the text to type it as written: `type "my name is Sam"`.
- `find` and `search` search the page only when the phrase says so (`on this page`, `in the document`, quotes after `find`). `find cheap flights` and `search for cats` go to the model.
- `open`, `launch`, `start` and `switch to` take app names only. Names with words like `next`, `latest`, `new`, `this`, `tab` or `mode` go to the model: `switch to dark mode`, `open the latest invoice`. So does `start` before an `-ing` word (`start recording`); `open Snipping Tool` still opens the app.

`"ghost": true` sends no synthetic input. Tier 0 phrases that type, press keys, use a shortcut, scroll or search the page reply `needs_model` with a `detail` saying that Ghost mode cannot type, press keys or scroll with real input. Opening apps and URLs still runs, and tier 1 element actions run without the input fallback.

Tier 1 phrases have the shape `<verb> <target>`. The verbs are `click`, `press`, `tap`, `hit`, `select`, `choose`, `check`, `uncheck`, `toggle`, `focus`, `open` (when the target matches an element) and `expand`. The form `set <target> to <value>` (also `fill <target> with <value>` and `enter <value> in <target>`) is supported too. Plain English that only looks like these goes to the model: `check out ...`, `check on ...`, `check for ...`, `check my ...`, `check if ...` (also `whether`, `how`, `what`, `why`), and `set a ...`, `set an ...`, `set up ...`. The target must resolve with a score of at least 0.8, and the runner-up must trail by at least 0.1. Otherwise the command goes to the model.

When the best match is good enough but others are within 0.1 of it, the `detail` says how many elements match and names up to five of them by id, role and label. The reply also carries the `rev` of the snapshot those ids belong to. The model can then `act` on one (with that `rev`) without another `find`. An `open <x>` with several matching elements opens the app instead.

A match is never called unique in a window that was read only in part (`complete` false). If only the node budget cut the read short, tier 1 reads the window once more with up to 2000 nodes and a 1.5 s budget. If the read stopped for another reason, or the bigger read is still incomplete, the command goes to the model with a `"detail"` saying so. A `set` whose read-back differs replies `delivery` `unverified` with `verified`, `observed` and a `say` like `Set Title, but it reads Q4`.

Destructive steps return `needs_confirmation` unless `"confirm": true` is set. A step is destructive when its target name or the typed text matches send, delete, remove, pay, buy, purchase, submit order, transfer, erase, format, shut down or sign out. `expand` and `collapse` (in `do` and `act`) are checked like a press unless the element lists `expand`, because the Linux and macOS backends press an element that has no expand state. `uncheck` on an element that is not checked does nothing and says it is already off when the element is a check box, switch or radio button or lists `toggle` (a toggle button or a check menu item).

### `input`

Synthetic input, live mode.

```json
{"op":"input","kind":"click","x":640,"y":400,"button":"left","count":1}
{"op":"input","kind":"move","x":640,"y":400}
{"op":"input","kind":"drag","x":10,"y":10,"to_x":300,"to_y":10}
{"op":"input","kind":"scroll","x":640,"y":400,"dy":-5}
{"op":"input","kind":"key","combo":"cmd+shift+t"}
{"op":"input","kind":"text","text":"hello"}
```

Coordinates are screen pixels. If both `x` and `y` are within 0..1, they are treated as fractions of the screen.

`scroll` takes `dx` and `dy` in wheel notches (lines), each clamped to -1000..1000. `dy > 0` scrolls up, `dy < 0` down, `dx > 0` right and `dx < 0` left. Without `x` and `y` it scrolls at the centre of the front window. Every backend keeps these signs: macOS posts line-unit `CGEvent` wheel events, Windows posts `WHEEL_DELTA` per notch, and X11 clicks buttons 4 (up), 5 (down), 6 (left) and 7 (right) once per notch, at most 100 times per axis.

The reply is `{"ok":true,"delivery":"unverified"}`. `rev` works as for `act`.

A `click`, and both ends of a `drag` (a press and release inside one button is a click, and a drop can delete), are checked against the current snapshot: the deepest element at the point and its ancestors up to the first one that can be pressed, toggled or selected. A destructive one returns `needs_confirmation` unless `"confirm": true` is set. Without a snapshot, or with one older than the screen, the check sees nothing, so it is best effort.

Enter and Return (with any modifiers, from `input` or a tier 0 `do` such as `press enter`) are checked on a fresh read of the front window, kept apart from the current snapshot so no id changes. Enter needs confirmation when the focused element is destructive, or when the focused element is a text field and a destructive button sits in its nearest dialog, group or toolbar, or right beside it (its centre within one field height, at least 48 px, of the field). A search box at the top of a window does not answer for a "Delete" button elsewhere on the page. When the fresh read fails the current snapshot is used, and without either Enter goes through. The read makes a gated Enter cost one capture (tens of milliseconds) rather than under 1 ms.

Every event the engine injects carries the tag `0x564F5559` ("VOUY"), so the app can tell its own input from the user's and notice a takeover:

- macOS: the `kCGEventSourceUserData` field (42) of each `CGEvent`. Events come from the engine's own event source, set so that posting does not hold back the user's mouse and keys.

Keyboard layouts (macOS): `key` maps a character to its US ANSI key code, and apps read a shortcut through the active layout, so on AZERTY the ANSI "a" key under Command is Cmd+Q. The engine reads the layout id from the `com.apple.HIToolbox` preference `AppleCurrentKeyboardLayoutInputSourceID` and refuses (`unsupported`) a character key (by its key code, so `minus` and `Mi_nus` alike) under Command, Control or Option unless the layout keeps it on its ANSI key: any key on US, ABC, U.S. Extended, U.S. International PC and Australian; letters and digits only on a short list of QWERTY layouts (British, Spanish, Swedish, Italian Pro, ...). AZERTY, QWERTZ, Dvorak and third-party layouts get no such shortcuts, including the select-all step of the `set_value` input fallback. Remaining limitation: it does not translate keys through the layout (Text Input Sources must run on the main thread on recent macOS, and the engine does not), and when the preference cannot be read at all the ANSI table is used as before.

Screen (macOS): `screen` is the display that holds most of the front window, so `input` and `batch` points on a second display are accepted. With no window it is the main display. On Windows a `show_menu` that `ShowContextMenu` cannot do fails from the element action and goes through the input fallback (right click), which honours `ghost`. The Windows shell refuses any target with a `scheme:` prefix outside http, https, mailto and ms-settings, whatever follows the colon, and any UNC or device path (`\\host\x`, `\\?\`, `\??\UNC\host\x`).
- Windows: `dwExtraInfo` of each `INPUT`, which a low-level hook sees as `dwExtraInfo` of `MSLLHOOKSTRUCT` and `KBDLLHOOKSTRUCT`.
- Linux (X11): XTest events cannot carry a tag. They reach other clients as real input.

Each backend exports the value as `input_tag`.

Linux input notes:

- In a Wayland session (`XDG_SESSION_TYPE=wayland` or `WAYLAND_DISPLAY` set) `probe` reports `input` false even when `DISPLAY` is set: XTest through XWayland reaches only X11 clients, so the app uses its portal path instead.
- Text and keys are typed in the first layout group with CapsLock released: the engine locks group 1 and clears the Lock modifier for the batch, then restores both (xdotool's `--clearmodifiers`). A `key` of CapsLock or Shift Lock is sent as is, so it toggles the lock. Characters the layout lacks go on spare keycodes, which stay mapped for at least 1 s after their last use, since a client translates queued key events with the keymap as it is then. Text with more distinct missing characters than spare keycodes (about 20 under Xorg) pauses 100 ms each time it runs out.
- Known limitation: node bounds are the AT-SPI screen extents, which GTK reports in logical pixels. With `GDK_SCALE` 2 or more on X11, coordinate input (`input`, live mode, the press and `set_value` input fallback, scroll points) lands at half the intended position. Element actions are not affected. The engine does not yet convert to device pixels.
- With no AT-SPI window marked active, a focused `snapshot` reads the newest app's shown window only when the window manager's `_NET_ACTIVE_WINDOW` belongs to that app (`_NET_WM_PID`), or when that cannot be checked (no EWMH window manager, a Wayland session). Otherwise it fails with `not_found`, so a terminal or game without accessibility, or a hung app, is never stood in for by another app. A focused window that names no `_NET_WM_PID`, or that has just closed, counts as another app's. Vouy's own window is never the target.
- `open_app` with a path to a `.desktop` file launches that file (`gio launch <path>`, `unsupported` without gio) and fails with `not_found` when it cannot be read. Desktop ids found in the XDG data dirs go to `gtk-launch <id>`. The launcher runs detached, so a launcher that starts and then fails is not reported.

Windows notes:

- A `snapshot` with no `app` reads the foreground window (`GetForegroundWindow`), unless that window belongs to the engine's own process (`GetWindowThreadProcessId` equals `GetCurrentProcessId`): Glide runs in Vouy's window, which is in front while the user types. Then it reads the first window below it in z-order (`EnumWindows` order) that belongs to another process and is visible, titled, unowned, not minimized, not cloaked and not a tool window, the window Alt+Tab would switch to. Always-on-top windows above Vouy's (a picture-in-picture, a pinned tool) are passed over. With no such window, or no foreground window at all (a secure desktop), it fails with `not_found`. Vouy's own window is never the target of a focused `snapshot`. A request with `app` picks its window by name as before.

### `batch`

```json
{"op":"batch","steps":[{"op":"act","id":"e2","action":"set_value","value":"x"},{"op":"act","id":"e5","action":"press"}],"continue_on_error":false}
```

Steps are validated together first (`plan.zig`): at most 32 steps, known ops only, coordinates on screen, no repeated identical step more than 3 times. Then they run in order.

```json
{"ok":true,"results":[{"ok":true,...},{"ok":true,...}]}
```

Before every step, read-only ones too, the engine checks the emergency stop. Once it is on, the batch ends with code `halted`, even with `continue_on_error` and even if an earlier step failed.

### `halt` and `resume`

```json
{"op":"halt"}
{"op":"resume"}
```

```json
{"ok":true,"halted":true}
```

`halt` turns on the emergency stop. Until `resume`, every `act`, `input`, `do` and `batch` fails at once with code `halted`. A call already under way checks again before each batch step, after reading the window and before acting, and before each synthetic event it posts (an input fallback, or the shortcut and the text of a tier 0 find). `snapshot`, `find`, `probe`, `classify` and `config` still work.

The stop is process-wide and safe to set from any thread. `halt` and `resume` may be called at any time from any thread without the lock that serializes other calls, because they only touch an atomic latch. The app's stop button and double Esc rely on this, because a long batch may be running. All other calls must not overlap. `halt` and `resume` are not allowed inside a batch.

### `classify`

```json
{"op":"classify","text":"Send","role":"button"}
```

```json
{"ok":true,"destructive":true,"kind":"send"}
```

### `config`

```json
{"op":"config","mask_apps":["Signal"],"confirm_destructive":true}
```

## Latency budget

| Tier | Path | Target |
| --- | --- | --- |
| 0 | Phrase to OS call | under 5 ms plus the OS |
| 1 | Snapshot diff plus fuzzy match to element action | under 30 ms on a typical window |
| 2 | DOM diff to a fast text model, streaming actions | about 1 model round trip, with no image tokens |
| 3 | Screenshot to a vision model | only when the DOM is nearly empty (under 5 named nodes) or the user asks about pixels |

The app measures each call and shows the time in the Glide panel. A claim against another product needs the same tasks, budgets and checks for both (see [feature decisions](feature-decisions.md)).
