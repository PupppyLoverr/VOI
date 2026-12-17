# Glide: native computer use in Vouy

This is the final plan for building fast, cross-platform computer use into Vouy. It adapts the Aurelion plan, which described a separate product, to the app we already ship. It also draws on a teardown of OpenAI Skydive and 59 open-source projects (see [research/COMPARISON.md](../research/COMPARISON.md)).

## Decision in one paragraph

We will not build a second app. Glide, Vouy's existing voice and desktop panel, becomes the product surface. A new native engine, `src/glide/` in Zig, becomes the computer-use layer for both Glide and the coding agent's `computer_use` tool.

The engine reads the screen as a compact accessibility tree, the Desktop DOM, instead of video. It acts on elements directly where the OS allows it, and falls back to synthetic input otherwise. It resolves simple commands with no model at all. It runs inside the app process and replaces the Python, PowerShell and `osascript` helpers on the hot path. The engine library is measured in kilobytes, not megabytes.

## What we are competing with

OpenAI Skydive launched on 14 December 2026. It is a ChatGPT macOS feature that streams live desktop video and voice to a cloud model. It acts by injecting synthetic HID events.

Public facts are thin. OpenAI's own pages could not be fetched from our build environment, so the figures below come from press coverage and one reverse-engineering write-up.

- **Speed.** The only measured figure is about 500 ms from a screen change to the first click. OpenAI claims it is 10 times faster than its older screenshot loop. Secondary sources say 17 times in Default mode and 26 times in Fastest, measured from perception to click.
- **Whole tasks.** One OSWorld task went from about 11 minutes to about 2, at "similar" accuracy. No accuracy score is published.
- **Availability.** macOS 26 or later. Pro or Business Premium plans only, sharing one allowance with Codex. Listening while you are silent still uses that allowance.
- **Where it falls short.**
  - Every step is a cloud vision round trip.
  - It does not redact windows before video leaves the Mac.
  - It runs in the foreground only and offers no API or MCP.
  - Confirmation prompts are limited.
  - It is macOS only.
  - Reviewers report lag on simple actions and mistakes made at speed.

The open-source field splits into three groups:

- **Skydive look-alikes.** About 18 projects, most of them days old. Nearly all use screenshot or video loops into a vision model; macOS-first projects add AX. The closest to us is `Rikinshah787/open-skydive` (Rust, macOS only): it has fast on-device "reflexes", but a vision model still drives the screen.
- **Established agents.** These include Agent S, UFO, UI-TARS, cua, Bytebot and browser-use. They are screenshot and grounding-model loops, or browser-only, and usually ship as Python or Electron.
- **Native accessibility libraries.** These include xa11y, terminator, poltergeist, AXorcist, Windows-MCP, uiautomation-rs, atspi and enigo. They show that a single API over AX, UIA and AT-SPI is practical. Their lesson is to batch the tree read: cache requests on Windows, multi-attribute reads on macOS.

Nobody ships what we are building: a vision-free-first engine for all three OSes, linked into an app that people already use for agent work.

## Target: 10 times faster than Skydive, measured

"Faster" means the time from an instruction, or a screen change, to the first correct action. Skydive's measured figure is about 500 ms, so 10 times faster means 50 ms or less for the steps we can handle locally.

| Tier | What runs | Target | Model |
| --- | --- | --- | --- |
| 0 | A phrase such as "open Safari", "scroll down" or "press cmd+s" becomes an OS call | under 5 ms plus the OS | none |
| 1 | "click Export PDF": snapshot or diff, fuzzy match, element action | under 50 ms on a typical window | none |
| 2 | A Desktop DOM diff (tens of tokens) goes to a fast text model, which streams element actions | the model's time to first token, plus under 50 ms of our own. Measured first-token times in the field are 0.34 to 1.4 s. | any text model |
| 3 | A screenshot goes to a vision model | only when the DOM is nearly empty or the user asks about pixels. Expect 1 to 2 s per step. | vision model |

The Aurelion plan's 80 to 150 ms target for tier 2 and 250 to 600 ms for tier 3 do not match measured model latency, so we drop them. The speed advantage comes from three things. Many steps never reach a model. The steps that do reach one send no image. Our own overhead stays in milliseconds.

Vouy's [feature decisions](feature-decisions.md) hold back comparative claims until both products are measured on the same tasks. We will publish "10 times faster" only after the replay bench (phase 3) runs the same task set against Skydive with the same checks. Until then, the app shows its own measured milliseconds for each step and makes no comparison.

## Architecture

```
Glide panel / HUD (Rust, GPUI; Swift HUD on macOS)       coding agent (Zig engine, ACP)
        |                                                          |
        |  computer::glide_step                       libvouy/tool_call "computer_use"
        v                                                          v
               app/src/glide_native.rs  ->  vouy_glide_call (C ABI, in process)
                                      |
                              src/glide/ (Zig)
        phrase (tier 0) . resolve (tier 1) . dom (ids, text, diff) . safety . plan
                                      |
              platform/linux     platform/darwin      platform/windows
              AT-SPI + XTest     AX + CGEvent         UIA (cached) + SendInput
              (dlopen)           (dlopen)             (system DLLs)
```

- **One engine, two callers.** The Glide loop and the `computer_use` tool both call the engine. Glide owns the voice-first fast loop. The coding agent uses the same ops as tools.
- **In process.** A step makes no process hop. Today one Linux click crosses the engine, the app and a Python daemon, and often a spawned `xdotool` as well.
- **Ghost or Live.** Element actions (AXPress, UIA InvokePattern, AT-SPI do_action) work on background windows without moving the pointer; this is Ghost. Synthetic input is Live, and is used when an element cannot be driven directly. The pill shows which mode is active.
- **Stable ids.** Each element keeps its `e12` while its role, name and place in the tree stay the same. The model refers to elements by id, so it never invents coordinates.
- **Diffs.** After the first step the model sees only `+`, `-` and `~` lines.
- **No new link dependencies.** On Linux and macOS, OS libraries are opened at run time. If one is missing, the engine reports why, and the app falls back to its older path.

## What changes in the app

| Area | Today | Plan |
| --- | --- | --- |
| Linux computer use | Two Python children (`cu_linux_daemon.py`, `cu_overlay.py`) with pyatspi, PIL and xdotool | The native engine on X11 and XWayland. Python stays only for the Wayland portal and the overlay until native versions land. |
| Windows | A PowerShell daemon compiles C# on every start. Glide actions are a stub that always fails. | Native UIA with one cached tree read, plus SendInput. Glide works on Windows. |
| macOS | `osascript` `entire contents` limited to 60 elements, `screencapture` and `sips`. The Swift HUD clamps pixel coordinates. | Native AX with batched attribute reads and CGEvent. The HUD coordinate bug is fixed. |
| Glide loop | One inference per utterance, a screenshot every 1.8 s, and a new `vouy ask` process per request | Tiers 0 and 1 run first. Then a multi-step loop over DOM diffs, with steering mid-task, confirmation cards, per-step timings and vision only when needed. |
| `computer_use` tool | Screenshot paths (an extra read round trip), coordinate clicks, `click_text` that walks the tree again every time | New ops: `snapshot`, `act`, `find` and `do`. Old ops route to the engine first. |
| Look | An in-window panel plus the macOS HUD | A quiet command pill: a place dot (`Local · Live` or `Local · Ghost`), one input, and mic or stop. Step rows show the tier and milliseconds. |

## Aurelion plan, adjusted

| Aurelion item | Decision for Vouy | Why |
| --- | --- | --- |
| Separate product, monorepo, `gpui-fast` and a later move to `zgx` | **Drop** | Vouy already ships Rust with upstream GPUI 0.3 and a Zig engine. A UI framework swap is unrelated to computer-use speed. |
| Vision-free Semantic Screen Graph (AX, UIA, AT-SPI, CDP, OCR) | **Keep, as `src/glide/`** | This is the core advantage. CDP and OCR come in phase 2: browsers already expose much of the page through accessibility, and OCR is only for apps that expose nothing. |
| Live cursor by default, Ghost mode, takeover detection | **Keep** | Live is the default. Ghost comes from element actions. Takeover detection (two or more takeovers within 20 s, then offer Ghost) is phase 2; it needs a global input hook on each OS. |
| Four-tier speed engine | **Keep** | Tiers 0 to 3 as above, with honest targets and a bench before any claim |
| Local ONNX voice (Silero, Moonshine, Kokoro and others) | **Adjust** | Keep today's voice: on-device speech on macOS, and Kokoro with faster-whisper on Linux. Add Windows voice and an ONNX stack in phase 3. Some named TTS models in the Aurelion plan could not be verified. |
| OpenUI generative cards | **Defer** | Vouy already renders markdown, tool cards and permission prompts. Confirmation cards for Glide are built natively now. |
| Local VMs, InstaBox, bring-your-own cloud | **Defer, then reuse the remote engine** | [Remote engine](remote-engine.md) already plans `vouy serve`. The Glide engine runs wherever the client runs, so a VM or cloud box only needs the same binary. The InstaBox free-tier details are unverified. |
| Teammates and Swarm | **Reuse Crew** | Crew already has named teammates. Each teammate gets a Glide mode and space. An input lease stops two agents from typing into the same field. Only Ghost actions run in parallel; Live input is exclusive. |
| Composio | **Drop as built-in** | Vouy has an MCP client. Users can add Composio or any other MCP server. |
| Memory and the macro compiler | **Keep, phase 3** | Use the existing memory store. A tier 2 sequence that succeeds twice becomes a tier 0 macro keyed by its phrase. |
| Live UI self-editing by voice | **Defer** | It is not core to computer use. Themes already exist. |
| `aurelion mcp` server | **Keep, as `vouy glide mcp`, phase 2** | It exposes the same engine ops to other agents over MCP. |
| Safety: kill switch, confirmation gate, sensitive masking, prompt-injection tagging | **Keep, now** | Destructive steps need confirmation. Password managers and secure fields are masked inside the engine before anything leaves it. On-screen text is treated as untrusted. Double-Esc stays. |
| Price and access | **Keep** | No account, any provider, local models included. The engine needs no model for tiers 0 and 1. |

## Phases

| Phase | Scope | Gate |
| --- | --- | --- |
| 1, now | The `src/glide/` engine: core, all three backends and the C ABI. `computer_use` routes to it. The Glide loop uses tiers 0 to 3. The command pill. Confirmation. Per-step timings. | `zig build glide-test` passes. Backends compile for Linux, macOS and Windows. The Linux live test drives a GTK app under Xvfb. The app builds. The library is well under 1 MB. |
| 1b, next | Engine hardening from the research:<br>- A wall-clock deadline and a `complete` flag on snapshots. A partial tree never yields a unique tier 1 match.<br>- A snapshot revision that refuses stale acts.<br>- Readback after `set_value` and typing.<br>- A check that Screen Recording is granted on macOS 26, because without it `AXChildren` is nearly empty.<br>- UIA connection and transaction timeouts.<br>- Tagged injected events and an emergency latch checked before each one.<br>- An event-driven settle after acting instead of fixed waits.<br>- A `delivery` field in replies.<br>- Cmd shortcuts sent as AXPress on the menu item, so they work in the background. | Each item has a unit test or a live Linux test. Nothing silently falls back to global input. |
| 2 | Ghost pointer input through public APIs: `CGEventPostToPid` on macOS, and `PostMessage` with a per-framework drop table on Windows. CDP for Chromium browsers. Native overlay and agent cursor on Linux and Windows. Global takeover detection and the Ghost suggestion. `vouy glide mcp`. OCR for apps that expose nothing. Wayland input through the portal in Zig. | Tier 1 under 50 ms on standard apps on all three OSes. Other agents can drive the desktop over MCP. |
| 3 | Replay bench. Macro compiler. Windows voice and the ONNX voice stack. Crew teammates using Glide with an input lock. | The bench runs the same tasks against Skydive. Claims are published only from its results. |
| 4 | Remote and VM spaces through `vouy serve`. Space picker in the pill. | A Glide task runs on a paired host without touching the local pointer. |

## Status, 17 December 2026

Phase 1 and most of phase 1b are built on this branch.

| Part | State | Evidence |
| --- | --- | --- |
| Engine core (`src/glide/`) | Built | `zig build glide-test`: 93 pass, 1 live test skipped by default. Fuzzed requests: no panics. |
| Linux backend (AT-SPI + XTest) | Built and run | Live test under Xvfb with AT-SPI against `gtk3-widget-factory`: first capture of 148 elements in 40 ms, repeat captures 19 to 28 ms, element actions under 1 ms to send, a hung app fails after about 2 s. |
| macOS backend (AX + CGEvent) | Built, compile-checked only | `zig build glide-check` for aarch64-macos and x86_64-macos. Not yet run on a Mac. |
| Windows backend (UIA + SendInput) | Built, compile-checked only | `zig build glide-check` for x86_64-windows-gnu and aarch64-windows-gnu. Not yet run on Windows. Capture skips Vouy's own windows, so actions reach the app the user was in. |
| Size | 303,936 bytes | `libvouy_glide.a`, ReleaseSmall, Linux x86-64. |
| `computer_use` on the engine | Built | `cargo test`: 149 pass. Old actions try the engine first and fall back to the old helpers. |
| Glide panel loop | Built and run | Under Xvfb, "click Menu" in the Glide panel read `gtk3-widget-factory` (114 elements, 37 ms) and pressed the button at tier 1 in 44 to 47 ms, with no model call; "scroll down" ran at tier 0 in under 1 ms ([screenshot](../research/glide-e2e-tier1.png)). "click Page 2" was refused at tier 1 because five elements match; the reply names all five by id so the model can pick one. |
| Phase 1b hardening | Built | The emergency stop is wired to Stop, the HUD and double Esc. Snapshot revisions with `stale` refusal, capture deadlines with a `complete` flag, `delivery` and read-back in replies, the `halt` latch, tagged input on macOS and Windows, the macOS Screen Recording probe, UIA timeouts. |

An independent review of the whole branch found 28 confirmed issues: four reviewers, with a skeptic checking each finding. All are fixed, or documented where noted below.

Known limits:

- Nothing has run on a real Mac or Windows PC yet; both backends are compile-checked only.
- macOS: shortcuts are not yet translated through the keyboard layout. On layouts that move the ANSI keys (AZERTY, QWERTZ, Dvorak), the engine refuses character shortcuts instead of pressing the wrong key.
- Linux: coordinate input under `GDK_SCALE` 2 or more lands at the wrong place on X11. Element actions are unaffected.
- In the coding agent's `computer_use` tool, `confirm` is advisory: the model is told to ask the user first, but no host prompt enforces it. Glide itself strips a model's `confirm`.
- A confirmed Glide step is resumed by re-running the phrase, not the exact gated element.
- Voice: Glide ignores what it hears for 300 ms after it stops speaking, so its own confirmation is not taken as the answer.
- Enter and Return ask first when they would submit through a destructive button (the focused one, or one in or beside the focused field's group). This judges by labels and position, so it is best effort.
- Still to build: the event-driven settle after acting, and Cmd shortcuts as AXPress on menu items.

The "10 times faster" claim still waits for the phase 3 bench.

## Out of scope

- Recreating Skydive's branding or exact design. Glide has its own quiet look within Vouy's theme.
- Streaming screen video to a cloud model by default.
- Automatic retries after an action that changed state, as in [feature decisions](feature-decisions.md).
