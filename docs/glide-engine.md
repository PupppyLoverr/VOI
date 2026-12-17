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

## Request format

Every request is one JSON object with an `op`. Every reply is one JSON object with `"ok": true|false`. A failed reply has `"error"` (a short message for the model) and `"code"`: one of `bad_request`, `unsupported`, `permission`, `not_found`, `action_failed`, `blocked`, `needs_confirmation` or `internal`.

The engine keeps the last snapshot. Element ids (`e12`) refer to it. An id stays the same across snapshots while the element keeps its role, name and position in the tree.

### `probe`

```json
{"op":"probe"}
```

```json
{"ok":true,"backend":"atspi+xtest","tree":true,"actions":true,"input":true,"reason":"","version":"0.1.0"}
```

### `snapshot`

Reads the focused app's front window.

```json
{"op":"snapshot","max_nodes":300,"app":"","diff":false,"query":""}
```

- `max_nodes`: default 300, capped at 2000.
- `app`: read this app instead of the focused one (case-insensitive substring).
- `diff`: when true and a previous snapshot exists, `text` holds only the changes.
- `query`: when set, keep only nodes whose name, value or role matches, plus their ancestors.

```json
{
  "ok": true,
  "app": "Firefox", "window": "Invoice Q4 — Mozilla Firefox", "pid": 4121,
  "screen": {"w": 1920, "h": 1080},
  "nodes": 87, "masked": false, "diff": false,
  "text": "APP: Firefox — \"Invoice Q4 — Mozilla Firefox\" [1920x1080]\n[e1] button \"Share\" @1280,44 [press]\n..."
}
```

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

```json
{"ok":true,"id":"e5","via":"element"}
```

### `find`

Tier 1 matching without acting.

```json
{"op":"find","query":"export pdf","limit":5}
```

```json
{"ok":true,"matches":[{"id":"e5","score":0.97,"line":"[e5] button \"Export PDF\" @1340,44 [press]"}]}
```

### `do`

Runs a natural-language command when tiers 0 and 1 can handle it alone. Otherwise it reports that a model is needed, so the app can send it on.

```json
{"op":"do","text":"click export pdf","confirm":false}
```

```json
{"ok":true,"done":true,"tier":1,"steps":[{"action":"press","id":"e5","via":"element"}],"say":"Pressed Export PDF"}
{"ok":true,"done":false,"tier":2,"reason":"needs_model"}
{"ok":false,"code":"needs_confirmation","error":"\"Send\" sends a message. Confirm to continue.","steps":[...]}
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

### `batch`

```json
{"op":"batch","steps":[{"op":"act","id":"e2","action":"set_value","value":"x"},{"op":"act","id":"e5","action":"press"}],"continue_on_error":false}
```

Steps are validated together first (`plan.zig`): at most 32 steps, known ops only, coordinates on screen, no repeated identical step more than 3 times. Then they run in order.

```json
{"ok":true,"results":[{"ok":true,...},{"ok":true,...}]}
```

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
