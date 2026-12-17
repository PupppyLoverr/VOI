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
| Linux | AT-SPI calls time out after 0.8 s, bulk D-Bus reads after 2 s. A snapshot fails after the first bulk read that times out. |

A snapshot also has a wall-clock budget: `deadline_ms` from the request, else 250 ms (1 s on macOS, where every element is a separate call). A walk that runs out of it keeps what it has read and reports `"complete": false`. A walk that runs out of its own read budget, which grows with `max_nodes`, also reports `"truncated": true`, so a read with a bigger `max_nodes` can see more. The time budget stops further calls to the app, not the reading of answers already received: elements that came in the one-call tree read (Windows) or the bulk read (Linux) are always walked.

To check a `set_value`, each backend reads the element's value back: `AXValue` on macOS, `ValuePattern` on Windows, and the AT-SPI Value or Text interface on Linux, whichever `set_value` wrote.

## Request format

Every request is one JSON object with an `op`. Every reply is one JSON object with `"ok": true|false`. A failed reply has `"error"` (a short message for the model) and `"code"`: one of `bad_request`, `unsupported`, `permission`, `not_found`, `action_failed`, `blocked`, `needs_confirmation`, `stale`, `halted` or `internal`.

The engine keeps the last snapshot. Element ids (`e12`) refer to it. An id stays the same across snapshots while the element keeps its role, name and position in the tree.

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

If the focused app is sensitive (password managers, keychains, the system authentication dialog, or apps listed in `mask_apps`), `text` is only the header plus `MASKED: sensitive app`, and `masked` is true.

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

After an element `set_value`, the engine reads the value back when the backend can. `verified` says whether it matches (ignoring surrounding spaces). If not, `delivery` is `unverified` and `observed` holds what the element shows (cut to 200 bytes). Password fields are never read back.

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
{"op":"do","text":"click export pdf","confirm":false}
```

```json
{"ok":true,"done":true,"tier":1,"steps":[{"action":"press","id":"e5","via":"element"}],"delivery":"delivered","say":"Pressed Export PDF"}
{"ok":true,"done":false,"tier":2,"reason":"needs_model"}
{"ok":false,"code":"needs_confirmation","error":"\"Send\" sends a message. Confirm to continue.","delivery":"not_delivered","kind":"send","steps":[...]}
```

Tier 0 phrases:

| Phrase | Action |
| --- | --- |
| `open <app>`, `launch <app>`, `start <app>` | Open the app |
| `go to <url>`, `open <domain.tld>` | Open the URL |
| `switch to <app>` | Open or focus the app |
| `scroll up/down/left/right [a lot]` | Scroll |
| `press <combo>`, such as `press cmd+s` or `press ctrl shift t` | Key combination |
| `type <text>`, `write <text>` | Type the text into the focused element |
| `copy`, `paste`, `undo`, `redo`, `select all`, `save`, `new tab`, `close tab`, `find <text>` | Platform shortcuts |

Tier 1 phrases have the shape `<verb> <target>`. The verbs are `click`, `press`, `tap`, `hit`, `select`, `choose`, `check`, `uncheck`, `toggle`, `focus`, `open` (when the target matches an element) and `expand`. The form `set <target> to <value>` (also `fill`, `enter <value> in <target>`) is supported too. The target must resolve with a score of at least 0.8, and the runner-up must trail by at least 0.1. Otherwise the command goes to the model.

A match is never called unique in a window that was read only in part (`complete` false). If only the node budget cut the read short, tier 1 reads the window once more with up to 2000 nodes and a 1.5 s budget. If the read stopped for another reason, or the bigger read is still incomplete, the command goes to the model with a `"detail"` saying so. A `set` whose read-back differs replies `delivery` `unverified` with `verified`, `observed` and a `say` like `Set Title, but it reads Q4`.

Destructive steps return `needs_confirmation` unless `"confirm": true` is set. A step is destructive when its target name or the typed text matches send, delete, remove, pay, buy, purchase, submit order, transfer, erase, format, shut down or sign out.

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

The reply is `{"ok":true,"delivery":"unverified"}`. `rev` works as for `act`.

Every event the engine injects carries the tag `0x564F5559` ("VOUY"), so the app can tell its own input from the user's and notice a takeover:

- macOS: the `kCGEventSourceUserData` field (42) of each `CGEvent`. Events come from the engine's own event source, set so that posting does not hold back the user's mouse and keys.
- Windows: `dwExtraInfo` of each `INPUT`, which a low-level hook sees as `dwExtraInfo` of `MSLLHOOKSTRUCT` and `KBDLLHOOKSTRUCT`.
- Linux (X11): XTest events cannot carry a tag. They reach other clients as real input.

Each backend exports the value as `input_tag`.

### `batch`

```json
{"op":"batch","steps":[{"op":"act","id":"e2","action":"set_value","value":"x"},{"op":"act","id":"e5","action":"press"}],"continue_on_error":false}
```

Steps are validated together first (`plan.zig`): at most 32 steps, known ops only, coordinates on screen, no repeated identical step more than 3 times. Then they run in order.

```json
{"ok":true,"results":[{"ok":true,...},{"ok":true,...}]}
```

Before every step the engine checks the emergency stop. Once it is on, the batch ends with code `halted`, even with `continue_on_error` and even if an earlier step failed.

### `halt` and `resume`

```json
{"op":"halt"}
{"op":"resume"}
```

```json
{"ok":true,"halted":true}
```

`halt` turns on the emergency stop. Until `resume`, every `act`, `input`, `do` and `batch` fails at once with code `halted`. A call already under way checks again before each batch step, after reading the window and before acting, and before each synthetic event of an input fallback. `snapshot`, `find`, `probe`, `classify` and `config` still work.

The stop is process-wide and safe to set from any thread. The app's stop button and double Esc call `halt` without taking the lock that serializes other calls, because a long batch may be running. `halt` and `resume` are not allowed inside a batch.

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
