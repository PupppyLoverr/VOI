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

## Target: at least 5 times faster than Skydive, measured

"Faster" means the time from an instruction, or a screen change, to the first correct action. Skydive's measured figure is about 500 ms, so 5 times faster means a first action within 100 ms for every step we can handle locally. 50 ms (10 times) is the stretch goal.

| Tier | What runs | Target | Model |
| --- | --- | --- | --- |
| 0 | A phrase such as "open Safari", "scroll down" or "press cmd+s" becomes an OS call | under 5 ms plus the OS | none |
| 1 | "click Export PDF": snapshot or diff, fuzzy match, element action | under 100 ms on a typical window (stretch: 50 ms) | none |
| 2 | A Desktop DOM diff (tens of tokens) goes to a fast text model, which streams element actions | the model's time to first token, plus under 100 ms of our own. Measured first-token times in the field are 0.34 to 1.4 s. | any text model |
| 3 | A screenshot goes to a vision model | only when the DOM is nearly empty or the user asks about pixels. Expect 1 to 2 s per step. | vision model |

The Aurelion plan's 80 to 150 ms target for tier 2 and 250 to 600 ms for tier 3 do not match measured model latency, so we drop them. The speed advantage comes from three things. Many steps never reach a model. The steps that do reach one send no image. Our own overhead stays in milliseconds.

Vouy's [feature decisions](feature-decisions.md) hold back comparative claims until both products are measured on the same tasks. We will publish "5 times faster" only after the replay bench (phase 3) runs the same task set against Skydive with the same checks. Until then, the app shows its own measured milliseconds for each step and makes no comparison.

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
| Linux computer use | Two Python children (`cu_linux_daemon.py`, `cu_overlay.py`) with pyatspi, PIL and xdotool | The native engine on X11 and XWayland. Python stays only for the Wayland portal and the overlay until native versions land. The engine now has native Wayland input through the portal (`linux_portal.zig`), tested against a fake portal; the app does not route to it yet. |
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
| 2 | Ghost pointer input through public APIs: `CGEventPostToPid` on macOS, and `PostMessage` with a per-framework drop table on Windows. CDP for Chromium browsers. Native overlay and agent cursor on Linux and Windows. Global takeover detection and the Ghost suggestion. `vouy glide mcp`. OCR for apps that expose nothing. Wayland input through the portal in Zig. | Tier 1 under 100 ms (stretch: 50 ms) on standard apps on all three OSes. Other agents can drive the desktop over MCP. |
| 3 | Replay bench. Macro compiler. Windows voice and the ONNX voice stack. Crew teammates using Glide with an input lock. | The bench runs the same tasks against Skydive. Claims are published only from its results. |
| 4 | Remote and VM spaces through `vouy serve`. Space picker in the pill. | A Glide task runs on a paired host without touching the local pointer. |

## Status, 17 December 2026

Every phase in the table above is built on this branch. What has run, and where, differs by part. "Compile-checked" means `zig build glide-check` (or `cargo build`) passes for that target; the code has not run there.

| Part | State | Evidence |
| --- | --- | --- |
| Engine core (`src/glide/`) | Built and run | `zig test`: 252 pass, 14 skipped (live and other-OS tests), 0 fail. |
| Size | 566,840 bytes | `libvouy_glide.a`, ReleaseSmall, Linux x86-64, under the 1 MB limit. |
| Linux, X11 (AT-SPI + XTest) | Built and run | Live test under Xvfb against `gtk3-widget-factory`: 22 pass, 5 skipped (browser, overlay and portal tests that need their own setup and run separately), 0 fail. Settle waits for AT-SPI events, user input is counted through XInput2, HiDPI scale is applied. |
| Linux, Wayland | Built, run against a fake portal only | Input through xdg-desktop-portal RemoteDesktop in Zig. A fake portal on a private bus passes all five scenarios (approve, restore token, deny, a failed start, no portal). Not yet run on a real compositor. |
| macOS (AX + CGEvent) | Built, compile-checked only | aarch64-macos and x86_64-macos. Ghost input through `CGEventPostToPid`, Cmd shortcuts as AXPress on the menu item, keys read through the active keyboard layout's own tables, Vision OCR of the app's own window. |
| Windows (UIA + SendInput) | Built, compile-checked only | x86_64 and aarch64. Ghost input through `PostMessage` with a per-class allow table, WinRT OCR of the app's own window (`PrintWindow`), the overlay window. |
| Settle and takeover | Built and run | After an action the engine waits for the app's change events, with polling as the fallback: 50 to 55 ms on most steps. When the user moves the mouse or types, the agent yields (`user_active`) and the app offers Ghost mode. |
| Overlay and agent cursor | Run on X11; compile-checked on Windows | Drawn by the engine (`raster.zig`) in the theme's accent, hidden while a screenshot is taken. [Screenshot](../research/glide-overlay-linux.png). |
| OCR | Built and run on Linux | Tesseract on X11; Vision on macOS and WinRT on Windows are compile-checked only. OCR reads only the target app's window, never the whole screen. |
| Browser pages (CDP) | Built and run | Chromium under Xvfb: page read 0.9 to 4.6 ms, press 1.6 to 3.1 ms. Glide checks the port belongs to the window's own process before it sends anything. See [glide-engine.md](glide-engine.md). |
| `vouy glide mcp` | Built and run | Over stdio: `find` 0.8 to 1.5 ms, `act` 0.4 to 4 ms; `halt` answered in 0.33 ms, also mid-batch. Stop in Vouy halts it through `~/.vouy/glide/stop`. |
| Replay bench | Built and run | `zig build glide-bench` and `scripts/glide-bench.sh`. In the latest live run every local step met the 100 ms first-action target at p95: tier 1 about 26 ms p50, tier 0 under 13 ms. With settle on and the machine loaded, one run of "click Menu" reached 109.5 ms at p95; run alone it was 52.1 ms. See [glide-bench.md](glide-bench.md). |
| Glide UI | Built and run on Linux | The capsule (mark, status pill, Stop), the panel, confirmation and Ghost cards, and the `/ @ #` popover. `cargo test`: 261 pass, 0 fail, 10 ignored. Screenshots: [idle](../research/glide-ui-idle.png), [acting](../research/glide-ui-acting.png), [acting, light](../research/glide-ui-acting-light.png), [confirm](../research/glide-ui-confirm.png), [Ghost](../research/glide-ui-ghost.png), [slash](../research/glide-ui-slash.png). The macOS capsule is Swift and was not compiled here. |
| On-device voice | Built and run on Linux | sherpa-onnx loaded at run time: Piper speech, Moonshine tiny speech to text, Silero voice detection. 219 MB download, 253 MB on disk, peak memory 360 to 382 MB. First audio 47 to 251 ms; about 4 s of speech transcribed in 246 to 568 ms. Windows audio is compile-checked only. |
| Remote spaces | Built and run on loopback | `POST /api/glide` on a paired `vouy serve` host: snapshot 29 to 64 ms, Ghost click 18 to 63 ms. Stop reaches every host. |
| Shortcuts (macros) | Built | A step sequence becomes a shortcut after two successful runs, or by `/record`. Replay resumes a gated step on the exact element. |
| Crew input lease | Built | Teammates use Glide through one lease: Live is exclusive, Ghost runs side by side. Stop cancels a teammate's queued desktop requests. |

Independent reviews this round found 125 confirmed issues across the engine, the macOS, Windows and Linux backends, the Wayland portal, the browser bridge, the MCP server and the app. Each finding was checked by a second agent that tried to refute it. All are fixed except the ones under known limits.

Known limits:

- Nothing has run on a real Mac or Windows PC yet. Both backends, the Windows overlay and the macOS Swift capsule are unverified there.
- Wayland input has run only against a fake portal.
- Ghost input is not available on Linux: there is no public per-app input API. Ghost there uses element actions only, and refuses what needs raw input.
- Tier 2 streaming from a local Ollama model is built but not measured live.
- The capsule can cover the top of Vouy's own window, such as its error toast. On X11 only the pill takes clicks; the mark and the margins let them through. Windows has no such input region yet.
- Enter and Return ask first when they would submit through a destructive button. This judges by labels and position, so it is best effort.
- Voice: speech heard within 300 ms after Glide stops talking is treated as its own echo.

No comparison with Skydive has been run. The manual protocol in [glide-bench.md](glide-bench.md) needs a Mac on macOS 26 with Skydive. Until it runs, the app shows its own measured milliseconds and the docs make no comparative claim.

Not built from the Aurelion plan: the local VM add-on, InstaBox, OpenUI, voice-driven UI self-editing, signed installers and time-travel undo. Composio is dropped in favour of the MCP server.

## Out of scope

- Recreating Skydive's branding or exact design. Glide has its own quiet look within Vouy's theme.
- Streaming screen video to a cloud model by default.
- Automatic retries after an action that changed state, as in [feature decisions](feature-decisions.md).
