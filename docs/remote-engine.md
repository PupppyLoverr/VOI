# Vouy anywhere: one engine, many places

The goal: your agent keeps working when your laptop is closed. You run the same Vouy core engine on a machine that is always on (a home server, a small cloud box, a Raspberry Pi class device) and connect the desktop app, the CLI or your phone to it.

## What already exists

- One engine. The app and the CLI are the same Zig core engine. The app runs it as `Vouy acp` children and talks to it over ACP (JSON-RPC over stdio).
- Shared state in `~/.vouy`: sessions, skills, settings, MCP servers, keys.
- Monitors: the engine already schedules recurring work (`src/core/monitor`). Tides builds on them.

## Plan

1. **Headless host.** `vouy serve` runs the engine with no window. It keeps sessions, Tides and MCP connections alive, and accepts ACP over a WebSocket on one port instead of stdio. The ACP messages stay exactly the same, so nothing in the agent changes.
2. **Pairing, not passwords.** `vouy serve` prints a one-time pairing code. The app adds the host under Settings > Hosts by entering that code. The host keeps a device key per paired app and you can revoke it. All traffic is TLS. Keys and provider tokens stay on the host and never travel to the app.
3. **The app picks where a task runs.** Each project is either Local or on a host. The composer's place chip ("Local" today) becomes a picker. Tasks on a host keep running when the app quits. The app reconnects and replays history through the existing `_vouy/session/history` pages.
4. **Files.** A host task works on the host's copy of the repo. Review and Files read through ACP from the host, so the right panel works the same.
5. **Tides on the host.** Scheduled and triggered work (every morning, on a new ticket, when tagged) runs on the host, so it runs even when every laptop is off. Results land in the sidebar on every connected device.
6. **Triggers.** Webhooks into the host (GitHub, Linear, email, calendar) start a Tide. Mentions in Slack or Discord can start one through the matching connector.
7. **Packaging.** A single static binary for Linux x86_64 and arm64, a Docker image, and a one-line install. The same binary is the desktop app on macOS and Windows.

## Order of work

1. `vouy serve` with ACP over WebSocket and pairing.
2. Hosts in the app, and the place picker in the composer.
3. Tides running on the host.
4. Webhook triggers.
5. Phone app as a thin ACP client.

## Glide on a paired host (built)

A Glide run can act on another computer instead of this one. This computer keeps the model call and the run; only engine requests travel. Nothing here moves: no pointer, no keys, no screenshot.

The host is the existing remote server, `vouy-app remote-serve`. It links the same Glide engine as the app.

### Start a host

On the host (a desktop session, or a Linux box with only Xvfb):

```sh
vouy-app remote-serve --host 127.0.0.1 --port 7341 --glide --pair
```

- `--glide` lets paired devices use Glide on this computer, for this process only. The `remote_glide` setting turns it on for good.
- `--pair` prints a pairing token once. The host keeps only its SHA-256 hash.
- No window opens. On Linux the server needs `DISPLAY` and the session D-Bus (AT-SPI) bus of the desktop it should act on. Under Xvfb:

```sh
Xvfb :97 -screen 0 1440x900x24 -nolisten tcp &
export DISPLAY=:97
eval "$(dbus-launch --sh-syntax)"
/usr/libexec/at-spi-bus-launcher --launch-immediately &
GTK_MODULES=gail:atk-bridge gtk3-widget-factory &
vouy-app remote-serve --host 127.0.0.1 --port 7341 --glide --pair
```

The server speaks plain HTTP. Reach it through an HTTPS tunnel (`--tunnel cloudflared|tailscale|ngrok`) or a forwarded port on this computer. The app refuses plain `http://` to any host other than this computer, because snapshot replies carry the host's screen text. For `https://` it checks the host's certificate and follows no redirects; a self-signed certificate is refused. The pairing token goes to curl on stdin, never on the command line. curl runs with `-q`, so a `~/.curlrc` cannot turn off these checks, and a reply over 16 MB is cut off as it arrives.

### Pair the app

Add the host under Settings > Remote instances with its address and the pairing token. Pick it in the Glide place menu. The app keeps the choice in the `glide_space` setting.

### API

`POST /api/glide` with `Authorization: Bearer <token>` and one engine request as the body, in the shapes of `docs/glide-engine.md`:

```sh
curl -H "Authorization: Bearer $TOKEN" --data-binary '{"op":"do","text":"click Menu","ghost":true}' http://127.0.0.1:7341/api/glide
```

- Allowed ops: `probe`, `snapshot`, `find`, `act`, `do`, `input`, `batch`, `classify`, `settle`, `takeover`, `halt`, `resume`. `config`, `overlay` and the older ops (`click`, `type`, `open_app`, ...) stay local and get 400 `bad_request`.
- The reply is the engine's reply, unchanged. `probe` adds `host` and `os`.
- `POST /api/glide/halt` (or `{"op":"halt"}`) is the emergency stop. It is always accepted from a paired device, also when Glide for paired devices is off or the device is over a limit.
- `resume` lifts only a stop that the same device made. It is refused with code `halted` when someone stopped Glide on the host, or another device stopped it, and that stop is still in effect. The host's stop wins, also when the device sends its own halt after it. When the host is still finishing a step, `resume` waits up to 4 s, then replies code `busy`; the app tries once more.
- Requests from a device go through the host's input lease as their own owner. The person at the host always comes first: while someone else holds the keyboard and pointer, the device's element actions run as Ghost actions, and its keys, pointer input and `do` wait up to 1.5 s, then get code `busy` with the holder's name.
- One device drives Glide at a time. Another device gets 409 `busy` until the first has been idle for 60 s. `probe` never takes this lease, so any paired device can check the host's status.
- A host with no readable screen still answers: `probe` replies `"tree": false` with a `reason` (for example `no AT-SPI bus: enable accessibility`), and `snapshot` fails with code `permission` and the same reason.
- Limits: 256 KB per request, 300 calls per 10 s per address. A bad token gets 401 but does not count toward the login lockout: behind a tunnel every caller has the same address, so a stranger could otherwise lock out every paired device.
- When the user presses Stop on the device, the app stops its own engine and sends the stop to every host it used since the last run started. While the device's own stop is on, it sends hosts only reads (`snapshot`, `find`, `probe`, `classify`, `settle`) and refuses actions itself with code `halted`.
- Errors: 401 `unauthorized` (not paired), 403 `permission` (Glide for paired devices or computer use is off on the host), 429 `rate_limited`.

### Measured on loopback

Linux, Xvfb, gtk3-widget-factory, `remote-serve` and the client on one machine (debug build). The engine time is the host's `ms`; the client time includes HTTP and JSON.

| Call | Host engine | Client |
| --- | --- | --- |
| `probe` | 0.4-3.7 ms | 1.3-12 ms (first call) |
| `snapshot` (300 nodes) | 25-44 ms | 26-45 ms |
| `do` "click Menu" (tier 1) | 25-53 ms | 26-55 ms |
| `do` "press escape" (tier 0) | 0.4-1 ms | 1.5-4.7 ms |

HTTP adds about 1-1.6 ms per call on loopback. The host pointer did not move for Ghost calls.
