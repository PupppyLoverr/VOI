# Computer use: OpenAI Skydive, the open-source field and the Aurelion plan

2026-12-17

**Scope.** This note informs the final plan for native computer use in Vouy, which pairs a Zig engine with a Rust/GPUI app. It has three inputs:

- Teardowns of the 59 repositories in `research/repos/INDEX.tsv`. They were cloned shallowly and read by agents who grepped and read the source.
- A Skydive fact sheet built from press coverage and one third-party reverse engineering. OpenAI's own pages could not be reached.
- The Aurelion plan.

Limits:

- No repository was built or run here.
- Figures are each project's own unless they are marked *code*, meaning a constant or a test in the repository.
- Where a README and the code disagree, the code wins, and the mismatch is noted.
- Statements about what Glide already does come from grepping `src/glide/` at commit `ff3c170`.

## OpenAI Skydive at a glance

**Facts** (from secondary sources)

- **Launch and access.** Launched 2026-12-14 as a feature of the ChatGPT macOS app. It needs macOS 26 and a Pro ($100/$200/$500) or Business Premium plan. Pro is not offered in the EEA, UK or Switzerland.
- **Perception.** It streams continuous desktop video: ScreenCaptureKit, then H.264/H.265 encoding with VideoToolbox, then LiveKit WebRTC. This comes from a third-party reverse engineering. The frame rate is not published; one blog says a 30 fps stream with 3–5 fps effective. The AX tree is used only for inspection or as a fallback.
- **Actions.** It injects synthetic HID events, using IOHIDPostEvent first and CGEvent as a fallback. A command language streamed from the server over a WebRTC data channel drives them. A separate agent cursor is the default, and taking over the system cursor is optional. It works in the foreground only.
- **More reverse-engineering claims** (unverified, `crawfordxx__skywan/docs/skydive-parity.md`): a 43 MB client (12 MB of it LiveKitWebRTC), a `SkydiveEvents/1` JSON data channel, and line commands (`move`, `click`, `key`, `text`, `inspect`, `zoom_in`) plus ink primitives. Freefall's local protocol copies the event names.
- **Model and voice.** Inference runs in the cloud on "GPT-6.1 Terra" (press). Audio goes straight to the model as 48 kHz Opus over WebRTC, with no separate speech-to-text step, and it supports barge-in.
- **Speed.**
  - OpenAI says it is more than 10 times faster than ChatGPT's old computer use.
  - Secondary sources say 17 times in Default and 26 times in Fastest, measured from perception to click.
  - One OSWorld task went from about 11 minutes to about 2, at "similar" accuracy; no score is published.
  - One third-party measurement gives 502 ms from an image change to the first click.
  - Claimed throughput is about 200–300 actions per minute.
- **Cost.** The allowance is shared with ChatGPT Work and Codex. That is about 2.7 hours a week at Fastest on the $500 Pro plan, and idle listening uses it up.
- **Safety.**
  - A pause you can cancel before it sends messages or deletes something permanently.
  - A safety probe on every action.
  - A blocklist of six password-manager apps.
  - No redaction of individual windows before video leaves the Mac.
  - To stop it: move the mouse, press Esc twice, or click the stop button.
- **Reported weaknesses.** Lag on simple actions, slowing down while being spoken to, mistakes at speed, getting stuck on review pages, cost, macOS only, foreground only, and no MCP or API.

**Where it can be beaten**

1. **Simple steps.** Its one measured figure, about 500 ms, is a network round trip plus vision inference. Local paths in the field measure:
   - 65 ms from instruction to click (nafisfaysal; its in-app practice note only);
   - 266 ms from voice to changed pixels, including local Whisper (saadkamal, *measured*);
   - 41 ms for an accessibility "set text" (xa11y, *measured*).
2. **Reach.** It is macOS only and foreground only. Accessibility actions and events sent to a specific process can act without taking the pointer.
3. **Privacy.** A text tree with secure fields masked inside the engine leaks far less than unredacted video.
4. **Cost and choice.** A user's own model, local voice with no allowance used in silence, and no quota.
5. **Integration.** It has no API. Vouy can expose the same engine over MCP and ACP.

Skydive stays hard to beat in three places: canvas and visual work, where a frontier vision model on video is the right tool; continuous spoken conversation with vision; and product polish.

## Landscape

Background column:

- **Yes**: acts on background windows without moving the user's pointer, by default.
- **Partial**: only some elements, or opt-in.
- **No**: moves the real cursor or needs the window in front.
- **VM**: isolation instead.

### Skydive look-alikes (group a)

| Repo | Platforms | Stack | Perception | Actions | Background | Maturity |
| --- | --- | --- | --- | --- | --- | --- |
| Rikinshah787__open-skydive | macOS (others untested) | Rust, egui | 10 fps video to a VLM; AX only checks clicks | HID; AXPress on checked buttons | Partial | ~30k LOC, 270 tests, one author |
| lymvista__DeskDive | X11 (main), Win, macOS, KDE Wayland | Rust, 16.3 MB | Pixels only; VLM or Dexter grounding | HID only | No | ~566 tests, CI |
| wr-web__openskydive | Win (best); mac and Linux via CLI tools | Python, Electron | Screenshot; optional UIA anchor | SendInput; opt-in UIA patterns | Partial | ~680 tests; real desktop unverified |
| Anil-matcha__open-skydive | macOS (+ Freefall clients) | Python, Swift, Rust | Freefall fork | Freefall, older | Partial | Rebranded fork, behind upstream |
| walidboulanouar__freefall | macOS; Win and Linux preview | Python brain, Swift, Rust clients | Change-gated JPEG + `#N` AX/UIA/AT-SPI table every turn | AX → postToPid (fields 91/92); UIA → PostMessage; AT-SPI | Yes | ~3k tests; strongest in group |
| crawfordxx__skywan | macOS | Freefall fork | Inherited + multi-display view | Inherited, older | Partial | Fork; Rust clients are stubs |
| Abhishek764__opensky | Win; mac and Linux pixels only | Python, Electron | Gridded screenshot + UIA list (Win) | pyautogui; UIA pattern ladder | Partial | ~200 tests, installer |
| abuzar0013__spacedive | macOS | Swift, no deps | Screenshot + bounded AX read; OCR if sparse | CGEvent only | No | 37 tests |
| BOT-HARI-01__opendive | GNOME Wayland; mac and Win experimental | TS, Electron, helpers | 4 fps PipeWire JPEG; AT-SPI lookups | RemoteDesktop portal; osascript / PowerShell | No | ~150 tests, signed releases |
| EschatiaLabs__localdive | mac, Win, X11 | Python, Qt, Ollama | Screenshot + shared a11y snapshot; VLM fallback | HID at element centre | No | ~770 tests |
| icodehq__opensky | Win, mac, X11 | Go sidecar, Electron | Active-window pixels | HID only | No | ~95 tests; README overclaims |
| nafisfaysal__OpenSkydive | macOS | Swift (+ MLX) | 6 fps SCStream + Vision OCR labels | CGEvent with revalidation | No | ~137 tests, CSV benchmarks |
| Nexting-ai__open-skydive | macOS | Swift | 8 fps SCStream + 60 ms AX snapshot + OCR | CGEvent at element centre | No | ~220 tests |
| okyssta__opendive | 3 OS via pyautogui | Python | Screenshots | pyautogui | No | Thin, 84 tests |
| saadkamal__opensky | mac, Win, X11, GNOME Wayland | Electron, koffi, PowerShell C#, Python | AX first on 3 OSes; screenshots on demand | AXPress / Invoke / DoAction for buttons; else HID | Partial | v0.8, ~650 tests, signed |
| UllrAI__OpenSkydive | macOS | Swift | Window SCStream + AX control list | AX only | Yes (allowlisted apps) | Early, ~30 tests |
| Valen-Team__open-skydive | X11; mac and Win experimental | Electron, koffi | Pixels, OCR, edge blobs | HID via FFI | No | ~518 tests, benchmarks |
| zicojiao__opendive | macOS | Swift | Screenshot to Gemini Live | postToPid + private window location (mouse) | Partial | ~96 tests |

### Established agents (group b)

| Repo | Platforms | Stack | Perception | Actions | Background | Maturity |
| --- | --- | --- | --- | --- | --- | --- |
| andykr1k__OpenComputer | X11; others experimental | TS, Electron, nut-js | Screenshots | Global HID | No | Early alpha |
| browser-use__browser-use | Browsers | Python + external CDP daemon | CDP AX tree; images on request | CDP input events | Yes (tabs) | Mature; harness is external |
| bytebot-ai__bytebot | Docker Linux | TS, NestJS | Screenshots | XTest in the VM | VM | No tests; shell injection |
| bytedance__UI-TARS-desktop | mac, Win | TS, Electron | Screenshot to UI-TARS VLM | Global HID | No | Large; thin desktop operator |
| e2b-dev__open-computer-use | E2B cloud VM | Python | VLM narration + grounding | SDK in the VM | VM | Prototype |
| iFurySt__open-computer-use | macOS; Linux and Win experimental | Swift, Go, PowerShell | AX / AT-SPI / UIA tree + bounded `query` | AX ladder → postToPid; private SkyLight opt-in | Yes | ~51k LOC, ~475 Swift tests |
| microsoft__OmniParser | Any image; Win VM | Python, PyTorch | YOLO + OCR + captions | pyautogui in the VM (off by default) | VM | Research |
| microsoft__UFO | Windows | Python | UIA FindAllBuildCache + annotated screenshot | SendInput by default; Office COM | No | Large, 181 test files |
| OpenInterpreter__open-interpreter | Terminal | Rust (Codex fork) | None | Shell / MCP only | n/a | Not a computer-use engine |
| simular-ai__Agent-S | 3 OS; mac app | Python, Swift, C# | Screenshot + grounding; AX outline via closed runtime | exec'd pyautogui; AX press → pointer | Partial | Research; closed AX runtime |
| trycua__cua | mac, Win, X11, Wayland | Rust (~400k LOC driver) | Budgeted AX / UIA / MSAA / AT-SPI | AX → CDP → SkyLight → PID keys → refuse | Yes | Very mature, huge |

### Accessibility libraries and MCP servers (group c)

| Repo | Platforms | Stack | Perception | Actions | Background | Maturity |
| --- | --- | --- | --- | --- | --- | --- |
| AccessKit__accesskit | Provider side | Rust | Exposes an app's own UI | Receives AT requests | n/a | Mature |
| agent-sh__computer-use-linux | Linux, many compositors | Rust, ~87k LOC | AT-SPI BFS, about 10 D-Bus reads per node | AT-SPI; uinput; portal/libei; MPX seat | Partial | ~1k tests; two desktops hand-validated |
| CursorTouch__MacOS-MCP | macOS | Python | Two-phase batched AX | Global CGEvent at coordinates | No | ~341 tests; telemetry on |
| CursorTouch__Windows-MCP | Windows | Python | Cached UIA, level by level | Real cursor, SendKeys | No | ~1,354 tests |
| eiz__accessibility | macOS | Rust FFI | AX bindings | AXPerformAction | Yes | Small, no tests |
| enigo-rs__enigo | 3 OS incl. libei | Rust | None | Global HID | No | Widely used |
| georgemandis__poltergeist | 3 OS | Zig 0.16, C ABI | AX / UIA / AT-SPI, one attribute per call, no timeouts | AXPress (also at a point); Invoke; do_action | Yes | No tests |
| ghostwright__ghost-os | macOS | Swift + Python VLM | AX → CDP → ShowUI-2B | AXPress → CGEvent | Partial | One test file |
| huseyinstif__oculos | 3 OS | Rust daemon | AX / cached UIA / AT-SPI, hashed ids | Pattern ladder → SendInput | Partial | 25 tests |
| hyprcat__mac-cua | macOS | Python + private CGS | AX + SCK window shot every call | AX ladder → postToPid | Yes | 270 tests |
| Jackpkn__apexuse | mac (verified); Win and Linux unverified | Rust with no crates, ObjC bridge | Batched AX + diffs | AXPress → NSEvent→postToPid | Yes (mac) | ~110 tests |
| leexgone__uiautomation-rs | Windows | Rust | UIA wrapper, uncached matcher | Patterns; `click()` is SendInput | Partial | Maintained |
| mediar-ai__mcp-server-macos-use | macOS | Swift (core SDK external) | AX tree written to /tmp | Clicks via SDK; restores cursor | No | No tests; BUSL |
| mediar-ai__terminator | Windows | Rust | UIA cache, selectors, tree diff | SendInput click by default | Partial | Telemetry on |
| munimtechnologies__munim-computer-use | mac (Swift); Win, Linux (Rust) | Swift, Rust | Visible-only AX / UIA subtree / AT-SPI; OCR | AXPress; SkyLight focus without raising; UIA / PostMessage | Yes (mac) | Signed releases |
| nashaofu__xcap | 3 OS | Rust | Capture only | None | n/a | Widely used |
| nut-tree__nut.js | 3 OS | TS + external addon | Screenshot | Global HID | No | Stale |
| odilia-app__atspi | Linux | Rust, zbus | Full AT-SPI client (Cache, Collection, P2P) | AT-SPI actions | Yes | 143 tests |
| openclaw__AXorcist | macOS | Swift | AX walker with deadlines | AX actions; HID fallback | Partial | 52 test files |
| shishtpal__zmouse | Windows | Zig | GDI | SendInput | No | Unsafe HTTP API |
| steipete__macos-automator-mcp | macOS | TS, osascript | None | AppleScript / JXA | Partial | Mostly recipes |
| The-Best-Codes__computer-use-rs | 3 OS (Linux X11) | Rust, ~10k LOC | Indexed tree + window shot | AX action → postToPid + SkyLight; PostMessage | Yes | ~95 tests; used in production |
| tmc__axmcp | macOS | Go, purego | Staged, batched AX; OCR | AXPress; SkyLight routing + postToPid | Yes | ~877 tests |
| vercel-labs__agent-desktop | 3 OS incl. Wayland | Rust, ~460k LOC | Snapshot refs; private AX tokens | Ladder gated by effect; headless by default | Yes | Production |
| watzon__semantouch | macOS | Swift | Batched AX, fingerprint ids, diffs | AX; keys via postToPid | Partial | ~878 tests; performance not yet measured |
| xa11y__xa11y | 3 OS incl. Wayland | Rust, ~77k LOC | Trees, selectors, push events | Semantic actions; global for coordinates | Partial | Very mature, measured |
| zavora-ai__computer-use-mcp | 3 OS | TS + Rust N-API + helpers | SCK stills, AX/UIA/AT-SPI, OCR | postToPid; SendInput; libei / ydotool / XTest | Partial | 115 test files |

### Voice (group d)

| Repo | Platforms | Stack | Perception | Actions | Background | Maturity |
| --- | --- | --- | --- | --- | --- | --- |
| aspelund__earshot | Linux/Win client | Rust client + Python servers | Silero VAD, local STT | TTS | n/a | Prototype, no licence |
| mrtozner__vox | 3 OS | Rust | Silero, Whisper, sherpa-onnx | TTS, full duplex | n/a | v0.8; GPL binaries |
| SaynaAI__sayna | Server | Rust | Silero + smart-turn ONNX | Cloud TTS | n/a | Production server |

## Patterns that matter

### Perception, cheapest first

| Rank | Approach | Measured or code cost | Tokens to model |
| --- | --- | --- | --- |
| 1 | No perception: phrase or regex command | Freefall claims about 1 ms; saadkamal 266 ms voice-to-pixels including STT | 0 |
| 2 | Targeted query: AX at a point, `query` with caps | ElementFromPoint ~2 ms (agent-desktop); iFurySt caps at 500 nodes / 2 s | 0 to tens |
| 3 | Batched tree snapshot, then diffs | xa11y: shallow tree 7 ms, 32 nodes 27 ms; iFurySt: Chrome AX walk 26–81 ms; munim: Finder 0.04–0.12 s (~1.0K tokens), Explorer 0.13 s (~2.9K) | Hundreds to ~3K; diffs tens |
| 4 | Platform OCR on a region | Apple Vision 11–36 ms (nafisfaysal CSVs); Tesseract with a 700 ms timeout (saadkamal) | Text only |
| 5 | Screenshot + set-of-marks numbered from AX | Capture 5.7 ms (MIT-SHM) to ~200 ms (SCScreenshotManager) | Image |
| 6 | Screenshot to a grounding VLM | Qwen3-VL 2B 1.1–2.0 s (saadkamal); ShowUI-2B 0.5–3 s; OmniParser seconds on a GPU | Image |
| 7 | Continuous video to a realtime model | Skydive 502 ms change-to-click; Gemini Live first audio 0.6–0.7 s (Rikinshah) vs 2.4–3.0 s (DeskDive) | Highest |

Takeaways:

- **Unbounded walks are what fails, not trees.** MacOS-MCP took 1.6–64 s on Finder as the folder grew (munim's benchmark). ghost-os needs about 11 s to find a field in web apps.
- **What works:** batched reads, caps on visible rows, per-call timeouts and wall-clock deadlines.
- **Capture method matters a lot on macOS.** The private SLSHWCaptureWindowList takes 14.8–32.6 ms against 86.9–154.6 ms for ScreenCaptureKit (iFurySt, *measured*). Spawning `screencapture` for every frame is the anti-pattern (icodehq, wr-web).

### Actions: HID, accessibility actions, events to a process, CDP

| OS | In the background | Caveats |
| --- | --- | --- |
| macOS | AXPress, AXConfirm, AXShowMenu, AXValue and AXSelectedText | Only for elements that expose the action |
| macOS | `CGEventPostToPid` with fields 91/92 set to the window ID (freefall, zavora, mac-cua), or an NSEvent built with `windowNumber` (apexuse) | Public API. Apps that poll the hardware cursor ignore it, and it cannot drive window-server drags (iFurySt). |
| macOS | SkyLight `SLEventPostToPid` + `SLPSPostEventRecordTo` focus records (cua, munim, computer-use-rs, axmcp) | Makes Chromium accept the input. Private ABI with hand-built byte layouts. `CGSPostKeyboardEventToProcess` is already gone in macOS 26 (mac-cua comments). |
| Windows | UIA Invoke, Toggle, SelectionItem, ExpandCollapse, Value, and LegacyIAccessible DoDefaultAction | Can block on modal dialogs. Abhishek wraps Invoke in a 2 s watchdog. |
| Windows | `PostMessage` to the child HWND under the point | cua measured silent drops for Chromium, WebView2, WPF, Tk, GTK and VCL (`delivery.rs`). Touch injection is cua's workaround. |
| Linux | AT-SPI Action, EditableText and Value | Toolkit coverage varies. Electron and Chromium need accessibility turned on. |
| Linux (Wayland) | RemoteDesktop portal + libei (opendive, agent-desktop, enigo, computer-use-linux) | Needs consent; save the restore token. uinput needs the `input` group, which can read every keystroke (xa11y). |
| Browser | CDP `Input.dispatchMouseEvent` (browser-use) | Needs a debug port or an extension. The Chrome debug port is unauthenticated (agent-desktop warns). |

Foreground fallback is global HID:

- macOS: CGEventPost to the HID tap.
- Windows: SendInput with `MOUSEEVENTF_VIRTUALDESK` and a UIPI pre-check (xa11y).
- Linux: XTest.

The mature engines (cua, agent-desktop, iFurySt, computer-use-rs) run a **ladder**: semantic action, then CDP, then window-routed events, then process-targeted keys, then **refuse**. They never escalate to global input silently, and they report which route was used.

### What actually works on all three OSes

Fewer than ten projects reach all three operating systems with semantic actions: cua, agent-desktop, xa11y, computer-use-rs, oculos, munim, iFurySt, saadkamal, and Freefall and apexuse with unverified non-macOS paths.

They share a recipe:

- **Batch the tree read:** one subtree `CacheRequest` (Windows), `AXUIElementCopyMultipleAttributeValues` (macOS), `Cache.GetItems` (Linux).
- **Bound every call:** AX messaging timeouts, IUIAutomation2 connection and transaction timeouts, `IsHungAppWindow`.
- **Wake Chromium and Electron** with `AXManualAccessibility`, not `AXEnhancedUserInterface`, which has side effects (xa11y).
- **Shared gaps:** Wayland input, and Qt, GTK4 and canvas apps. agent-desktop's headless mode refuses Qt combo boxes, GTK4 checkboxes and Windows `type`.
- **macOS 26 trap:** without Screen Recording permission, `AXChildren` returns only app wrappers and menu bars (xa11y `ax.rs:4404-4490`).

### Element ids

| Scheme | Used by |
| --- | --- |
| Index in one snapshot | Freefall `#N`, computer-use-rs, mac-cua |
| Refs scoped to a snapshot | agent-desktop `@s8f3k2p9:e8`, cua `snapshot_id:N` |
| Hash of native identity, kept in an LRU with a TTL | oculos |
| Fingerprint of role, subrole, AXIdentifier, parent hash, sibling ordinal and title | semantouch |
| Private AX remote tokens (0.028 ms resolve vs a 53 ms walk) | agent-desktop |
| Single-use observation tokens | axmcp |
| An envelope on every observation and action (session, generation, scene revision, sequence) | DeskDive |

Glide's id, stable while role, name and tree position hold, is the semantouch model. The missing piece is a **revision check**: an action that names an old snapshot is refused before any input is sent (computer-use-linux `server.rs:2149`).

### Diffing and settling

- **Tree diffs.** semantouch (`~`/`+`/`-` lines), apexuse (`state_mode` full/diff/unchanged), terminator (`ui_diff_before_after`), browser-use (`*` marks new ids), AccessKit (`TreeUpdate`).
- **Pixel checks for verification only.** Freefall's luma grid, DeskDive's xxh3 region diff, Nexting's 192×108 scene.
- **Settle on events, not sleeps:** AXObserver with a 75 ms minimum and 150 ms quiet (semantouch), the first AT-SPI change event capped at 500 ms (iFurySt), WinEvents (munim). Fixed sleeps cost at least 0.55 s per click (Windows-MCP), 750 ms (bytebot) and at least 450 ms (OpenComputer).

### Overlays and the agent cursor

- **Keep overlays out of captures:** `WDA_EXCLUDEFROMCAPTURE` (Windows), `NSWindowSharingNone` (macOS), Electron `setContentProtection`, XComposite (X11), or computer-use-linux's capture lock.
- **Best agent cursor: agent-desktop.** It is presentation only, the renderer acknowledges arrival before dispatch, and it never moves the real pointer.
- **Animation costs time:** about 0.3 s per click (munim) and a 350 ms glide (computer-use-linux), so the cursor must not block dispatch.

### Safety gates

- **Gates outside the model:** Freefall's 2,118-line gate (with a Rust port kept in step by parity fixtures); localdive's policy, which also catches Luhn-valid card numbers; DeskDive's Confirm, which only a physical click on the local HUD satisfies. Prompt-only safety is not enough: spacedive admits "the app itself doesn't hold anything back".
- **Takeover detection:** tag injected events (`eventSourceUserData` on macOS; `dwExtraInfo` or `LLMHF_INJECTED` on Windows) and watch with listen-only taps or low-level hooks. Field thresholds run 4–40 px. Esc twice stops. zavora and localdive check an emergency latch before every injected event.
- **Delivery results:** xa11y `not_delivered` / `unknown`; agent-desktop retry safe or unsafe; cua's closed `ActionResult`.
- **Per-app policy:** munim `policy.json`, the Codex computer-use schema in open-interpreter, nafisfaysal's blocklist. Mask secure fields fail-closed (Freefall `SecureFieldMask.swift`).
- **Telemetry on by default** in browser-use, terminator, MacOS-MCP and Windows-MCP.

### Voice

- **Realtime speech-to-speech.** Results vary widely: first audio in 0.6–0.7 s (Rikinshah) against 2.4–3.0 s (DeskDive), and 13.4 s from request to first audio on a phone (opendive).
- **Cascaded local.**
  - On-device SFSpeech: hold-to-talk accepted in about 100 ms (nafisfaysal).
  - Parakeet about 0.1 s vs Whisper 0.55 s (Abhishek, a claim).
  - sherpa-onnx Moonshine and Kokoro (localdive), and Silero VAD with the smart-turn end-of-turn model (sayna).
- **Plan while the user speaks.** Valen sends stable transcript prefixes early: 249 ms from the last audio to the second click, against 891 ms. nafisfaysal drafts the first step locally while the user is still talking.
- **Barge-in hygiene.**
  - Keep only the sentences the user heard (vox).
  - Require 250 ms of voiced speech before cancelling (vox).
  - Mark a window during which TTS cannot be interrupted (sayna).
  - Use a generation counter to cancel the stale turn (earshot).
- **Gemini Live lesson.** Send frames inside tool responses or `clientContent`, not on the video stream (spacedive, zicojiao).

## Best ideas to adopt

The "Glide today" column comes from grepping `src/glide/` at `ff3c170`.

| Idea | Source | Vouy component | Glide today |
| --- | --- | --- | --- |
| Batched AX reads, per-element messaging timeout, `AXManualAccessibility` | spacedive `UIElements.swift`; xa11y `ax.rs:360-420` | `platform/darwin.zig` | Present (0.25 s read, 1.0 s act) |
| Wall-clock deadline plus a `complete` flag; a partial tree never yields a unique tier 1 match | Nexting `WindowElements.swift`; cua `walk_budget.rs` | Backends, `dom.zig`, `resolve.zig` | Node budget only |
| Check Screen Recording on macOS 26 in `probe` | xa11y `ax.rs:4404-4490` | `darwin.zig`, onboarding | Missing |
| One subtree `CacheRequest`, plus connection/transaction timeouts and a hung-window probe | UFO `inspector.py:205-331`; xa11y `uia.rs:2115-2260` | `platform/windows.zig` | Cache present; timeouts declared but not set |
| AT-SPI `Collection.GetMatches` for `find`; P2P per app, lazily and never fatal | odilia atspi `collection.rs`, `p2p.rs`; computer-use-linux `Cargo.toml` note | `platform/linux*.zig` | GetItems present |
| A ladder that refuses honestly and reports the route in every result | cua background-input plan §3; agent-desktop `delivery_chain.rs`; oculos `windows.rs:915-975` | `backend.zig`, `api.zig` | Element actions present; no route field |
| macOS Ghost pointer via `CGEventPostToPid` + fields 91/92 (public API) | freefall `EventPoster.swift`; zavora `mouse.rs:900-960`; apexuse `macos_bridge.m:2807` | `darwin.zig` | Only `CGEventPost` |
| SkyLight focus without raising, behind a flag | munim `main.swift:315-600`; cua `input/skylight.rs` | `darwin.zig` (off by default) | Missing; private API |
| Windows `PostMessage` to the child HWND, plus the per-framework drop table | cua `platform-windows/src/input/delivery.rs`; computer-use-rs `windows/input.rs` | `windows.zig` | Missing |
| Wayland input via the RemoteDesktop portal and libei | opendive `portal.ts`; agent-desktop `remote_desktop.rs`, `eis_wire.rs` | New Linux portal module | Missing (phase 2) |
| Text ladder: AXSelectedText → AXValue → keys, with readback; type keys only if the toolkit refused | freefall `Executor.swift`; iFurySt `writes.go` | Backend `set_value`/`text` | No readback |
| Cmd shortcuts as AXPress on the menu item, so they work in the background | computer-use-rs `macos/menu.rs` | `darwin.zig`, `phrase.zig` | Missing |
| Snapshot revision: refuse stale acts | DeskDive `src/control/mod.rs`; computer-use-linux `server.rs:2149`; axmcp `docs/native-observations.md` | `api.zig`, `dom.zig` | Retries a stale handle once; no revision |
| Delivery field in errors (`not_delivered` / `unverified` / `uncertain`) | xa11y `AGENT_GUIDE.md`; cua `docs/action-result-contract.md` | `api.zig` error codes | Codes only |
| Event-driven settle, with a tiny scene diff as fallback | semantouch `SettleDetector.swift`; iFurySt `docs/linux-action-read-back.md`; munim `Settle.swift` | Backends + `act`/`do` | Missing |
| Return the diff in the `act` reply | apexuse `gateway.rs`; terminator `ui_tree_diff.rs`; opendive `liveCommands.ts` | `api.zig` | Diff exists (`writeDiff`) |
| Checked-click resolver: the model sends (x, y, label), which is snapped to an element | Rikinshah `src/ax.rs` decide/labelled_near | `resolve.zig` | Name match only |
| No-LLM "click <name>" that hands off when the match is ambiguous or the name is risky; polite-phrase normalization | Abhishek `engine.py` press_named; nafisfaysal `ExactLabel.swift` | `phrase.zig`, `resolve.zig` | Tiers 0 and 1 present |
| Tag injected events; listen-only tap or hook for takeover; emergency latch before each event | spacedive `Takeover.swift`; Windows-MCP `control_hooks.py`; zavora `activity.rs` | Input paths + app | Not tagged (`dwExtraInfo` 0) |
| Overlay hidden from capture; agent cursor acknowledges before dispatch | agent-desktop `cursor_overlay/*.m`; Windows-MCP `control_overlay.py` | Glide HUD; replaces `cu_overlay.py` | App side |
| Per-app allow/ask/block policy that fails closed | munim `policy.json`; open-interpreter `config/src/computer_use.rs` | `safety.zig` | Sensitive apps + masking present |
| Luhn check on typed text; Confirm that only the local HUD satisfies | localdive `safety/policy.py`; DeskDive `control/gate.rs` | `safety.zig`, `needs_confirmation` | Classifier present |
| Replay recorded steps with `expect` checks (4–28 times faster in zavora's runs) | zavora `docs/EFFICIENCY.md`; ghost-os `recipes/` | `memory.rs` macros, Tides | Phase 3 |
| Plan while the user speaks, keyed to a frame or DOM digest | Valen `incremental.mjs`; nafisfaysal `LivePreparation.swift` | Glide loop (`computer.rs`) | Missing |
| Expose the engine over MCP with read-only mode and tool annotations | agent-desktop `--read-only`; computer-use-linux | `src/mcp`, `vouy glide mcp` | Phase 2 |

## Aurelion plan vs reality

| Claim | Verdict | Reason |
| --- | --- | --- |
| A separate MIT product with its own monorepo | **Drop** | Vouy already ships the app, Crew, Tides, memory, MCP, skills and ACP. |
| `gpui-fast` (−82–88% CPU, 0.73 vs 5.91 ms frames, 20–35 MB idle), later `zgx` | **Drop** | Unverifiable: no source in this research, and no numbers are sourced. Unrelated to computer-use speed. Vouy pins upstream `gpui = "0.3.0"`. |
| Vision-free Desktop DOM | **Keep** | The strongest evidence in the field: tens of ms per read when bounded. Already in `src/glide/`. |
| "Near-100% accuracy, zero coordinate hallucination, 95% fewer tokens" | **Adjust** | Not measured anywhere. Trees are sparse in canvas, Qt and GTK4 apps, and Electron needs waking. Real snapshots run about 1–3K tokens (munim). Publish only bench results. |
| Vision fallback when fewer than 5 nodes | **Adjust** | Also trigger when resolve fails. Try platform OCR first: spacedive uses OCR below 8 non-menu elements. |
| Local `ocrs` OCR at ~20 ms | **Adjust** | Figure unverified. In-box Apple Vision (11–36 ms measured) and Windows.Media.Ocr cost nothing extra. |
| CDP browser bridge | **Adjust** | Needs a debug port (unauthenticated) or an extension. Wake browser AX trees first, and use CDP for content AX misses. |
| Live cursor by default, Ghost via AX actions "in background windows without stealing focus" | **Keep, adjust the claim** | Ghost covers elements that expose an action. Typing and pointer input into background windows need extra paths: AXSelectedText, postToPid or SkyLight on macOS, and `PostMessage` on Windows, which Chromium and WPF silently drop. Wayland needs the portal. Report the route; never escalate silently. |
| Busy detection: 2 or more takeovers in 20 s, 12 px | **Keep** | A reasonable heuristic with no evidence behind it. It needs tagged events and taps; field thresholds run 4–40 px. |
| Tier 0 under 15 ms | **Keep** | Realistic for the dispatch. Speech endpointing dominates end to end: 266 ms total in saadkamal; Freefall's simulation assumes about 500 ms. |
| Tier 1 under 40 ms | **Adjust to under 50 ms typical, report p95** | xa11y: first button 10.5 ms, set text 41 ms, press to a visible dialog about 287 ms. Blender snapshots take about 1 s (iFurySt). |
| Tier 2 at 80–150 ms | **Drop the number** | It cannot beat model time to first token: 1,359 ms for deepseek-chat (DeskDive), 341–529 ms for local Qwen JSON (nafisfaysal), 3.4–3.8 s per task (Freefall). The Cerebras/Groq-class speed it assumes is unverified. |
| Tier 3 at 250–600 ms | **Drop the number** | Measured VLM steps take 1.1–2.0 s, and Gemini Live takes 1.31 s to request a label. |
| "5x faster than Skydive Fastest"; Skydive at "250–600 ms per step" | **Adjust** | The only Skydive measurement is 502 ms. Compare through the replay bench only. |
| Start action 1 while later actions still stream | **Keep** | Freefall, Abhishek, Rikinshah and opendive all do it. Pair it with revision checks. |
| Silero VAD v5, whisper.cpp, Kokoro-82M | **Keep** | Used in vox, sayna, localdive and earshot. Kokoro's "4.47+ UTMOS" is unverified. |
| Moonshine v2 STT at under 50 ms | **Adjust** | Moonshine is used via sherpa-onnx in localdive. "v2" and the latency are unverified. |
| Mach Boom, Phonon 31m and PiVo-1.4M TTS with UTMOS figures | **Flag** | None of them appears in any repository. Existence and figures cannot be verified; treat them as likely wrong until they are sourced. |
| In-process AEC with barge-in under 15 ms | **Adjust** | No repository ships it. vox uses browser AEC plus mic gating; opendive uses PulseAudio echo cancellation. Start with gating, heard-only memory and a voiced threshold. |
| OpenUI Lang ("3x faster, 67% fewer tokens") | **Drop or defer** | Unverifiable, and nothing in the field uses it. Vouy already renders cards. Build confirmation cards natively. |
| Local VMs (Virtualization.framework, Hyper-V/WHPX, KVM, Omarchy) | **Defer** | Precedents are real (cua Lume, Agent-S, agent-desktop `vmhost.swift`) but the scope is large. Reuse `vouy serve`. |
| InstaBox free cloud tier and its endpoints | **Drop as default** | The product and its terms cannot be verified and may not exist as described. Bring-your-own SSH via the remote engine instead. |
| `aurelion-daemon` at ~6 MB | **Adjust** | The engine library is already small; the daemon is `vouy serve`. |
| Teammates and Swarm | **Keep via Crew** | On-screen parallel agents need an input lease, as in agent-desktop's interaction lease or Agent-S's `lockf` screen mutex. Parallel work should be Ghost-only. Per-agent seats exist only on X11 MPX and sway. |
| Composio built in ("100k calls, 2,000+ apps, 7 meta-tools") | **Drop as built-in** | Third-party figures are unverified and change. Vouy's MCP client already covers it. |
| Harnesses: Codex app-server, Claude Code CLI, Ollama | **Keep** | Precedents: Abhishek `codex_server.py`, Anil-matcha `claude_code.py` (trimmed environment, no tools), Nexting. |
| Antigravity CLI; a Google AI Ultra "pilot whitelist" for OpenCode, Pi and OpenClaw; "ported from meatproxy" | **Flag** | Unverifiable. Check each provider's terms before shipping. |
| Macro compiler (under 20 ms, 0 tokens) | **Keep, phase 3** | zavora's replays ran 4–28 times faster. Every replayed step must re-verify its target (ghost-os preconditions and wait conditions). |
| "Watch me once" recorder | **Keep, later** | terminator (input hooks plus the UIA element under the pointer), ghost-os, bytebot. Scope it to the target app and skip secure fields: zmouse shows that low-level hooks capture passwords. |
| Undo by time travel | **Adjust** | Only for actions with a known inverse. Most UI actions are not reversible. |
| Live UI self-editing; device mesh; demo clip | **Defer** | Not core to computer use. The mesh belongs to the remote engine. |
| `aurelion mcp` | **Keep, as `vouy glide mcp`** | agent-desktop and computer-use-linux show the read-only and annotation patterns. |
| Safety: Esc twice, confirmation gate, sensitive masking, untrusted text | **Keep** | Add a fail-closed mask, per-app policy, an emergency latch and delivery semantics. Note that several reference repos ship telemetry on. |

## Licence notes

- **BUSL-1.1.** `mediar-ai__mcp-server-macos-use`: its LICENSE is BUSL, even though `package.json` says MIT. Reference only.
- **CC-BY-4.0.** `microsoft__OmniParser` code. Its weights differ: `icon_detect_v3` is MIT and older Ultralytics weights are AGPL. Reference only.
- **AGPL and FSL.** cua's OmniParser perception extension is AGPL, and its Spaces app is source-available under FSL. Do not copy either.
- **No licence file.**
  - `aspelund__earshot` has no licence, so all rights are reserved.
  - `shishtpal__zmouse` says MIT only in its README.
  - `nut-tree__nut.js` declares a licence only in `package.json`.

  Reference only.
- **GPL-3.0.** `mrtozner__vox` release binaries are GPL because of espeak-ng, and the repo carries three licence files. Do not copy GPL parts.
- **Attribution.** AccessKit's role schema is derived from Chromium and carries `LICENSE.chromium`; keep that notice if the schema is adopted.
- **Rule for every repository.** We re-implement in Zig and never copy code. Facts such as API names, field numbers and drop tables can be reused. If a non-trivial table is transcribed, record its source in a comment.
- **Not licences, but risks.**
  - SkyLight, CGS and the private AX token APIs can break with any macOS update and are not App Store-safe.
  - iFurySt and computer-use-rs say they are partly AI-generated, so treat their edge cases as hints to verify.
