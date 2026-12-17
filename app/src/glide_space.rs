//! Where a Glide run acts: this computer, or a paired host.
//!
//! `call` is the one entry for engine requests. `Local` runs them in this
//! process through `computer::glide_step`, the same path the Glide panel uses.
//! `Host` sends the same JSON to the host's `POST /api/glide`
//! (`vouy-app remote-serve`, see `remote_server.rs`), so nothing on this
//! computer moves: no pointer, no keys, no screenshot.
//!
//! Only the request and that host's own pairing token leave this computer.
//! Plain `http://` is allowed only to this computer (a VM behind a forwarded
//! port, a test host); any other host needs `https://` (a tunnel), because
//! snapshot replies carry the host's screen text. Replies are untrusted: they
//! are size-capped and parsed as JSON only, and redirects are never followed.

// The Glide loop in view_glide.rs routes its calls here once wired.
#![allow(dead_code)]

use std::io::{Read, Write};
use std::net::{IpAddr, TcpStream, ToSocketAddrs};
use std::process::Stdio;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::i18n::tr;

/// Largest reply accepted from a host.
const MAX_REPLY_BYTES: usize = 16 * 1024 * 1024;
const CONNECT_TIMEOUT: Duration = Duration::from_millis(1500);

thread_local! {
    /// Engine calls that took the local path, on this thread. Tests read it to
    /// show that a run on a host never touched this computer; per thread, so
    /// tests running at the same time do not count each other's calls.
    static LOCAL_CALLS: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
}

fn count_local() {
    LOCAL_CALLS.with(|n| n.set(n.get() + 1));
}

/// Where Glide acts.
#[derive(Clone, PartialEq, Eq, Default)]
pub enum GlideSpace {
    #[default]
    Local,
    /// A paired host from Settings > Remote instances.
    Host { id: String, name: String, url: String, token: String },
}

impl std::fmt::Debug for GlideSpace {
    // Never print the pairing token.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            GlideSpace::Local => f.write_str("Local"),
            GlideSpace::Host { id, name, url, .. } => f.debug_struct("Host").field("id", id).field("name", name).field("url", url).finish_non_exhaustive(),
        }
    }
}

impl GlideSpace {
    pub fn is_local(&self) -> bool {
        matches!(self, GlideSpace::Local)
    }

    /// `Local`, or the host's name (its address when it has none).
    pub fn name(&self) -> String {
        match self {
            GlideSpace::Local => tr("Local"),
            GlideSpace::Host { name, url, .. } => {
                if name.trim().is_empty() {
                    url.trim().to_string()
                } else {
                    name.trim().to_string()
                }
            }
        }
    }

    /// The saved id: None for Local.
    pub fn id(&self) -> Option<&str> {
        match self {
            GlideSpace::Local => None,
            GlideSpace::Host { id, .. } => Some(id),
        }
    }

    /// The label form the Glide UI keeps in its state.
    pub fn ui(&self) -> crate::glide_ui::GlideSpace {
        match self {
            GlideSpace::Local => crate::glide_ui::GlideSpace::Local,
            GlideSpace::Host { .. } => crate::glide_ui::GlideSpace::Host(self.name()),
        }
    }

    fn from_instance(i: crate::remote_server::RemoteInstance) -> Self {
        GlideSpace::Host { id: i.id, name: i.name, url: i.url, token: i.token }
    }
}

/// Local, then every host under Settings > Remote instances that has an address.
pub fn spaces() -> Vec<GlideSpace> {
    let mut out = vec![GlideSpace::Local];
    out.extend(crate::remote_server::instances().into_iter().filter(|i| !i.url.trim().is_empty()).map(GlideSpace::from_instance));
    out
}

/// The space with this id or name; Local when none matches.
pub fn resolve(key: &str) -> GlideSpace {
    let key = key.trim();
    if key.is_empty() {
        return GlideSpace::Local;
    }
    let hosts = crate::remote_server::instances();
    hosts
        .iter()
        .find(|i| i.id == key)
        .or_else(|| hosts.iter().find(|i| i.name.trim() == key))
        .cloned()
        .map(GlideSpace::from_instance)
        .unwrap_or_default()
}

/// The space Glide uses for new runs (the `glide_space` setting). A removed
/// host falls back to Local.
pub fn selected() -> GlideSpace {
    crate::config::glide_space().map(|id| resolve(&id)).unwrap_or_default()
}

/// Saves the space for new runs: None or an unknown id means Local.
pub fn select(space: &GlideSpace) {
    crate::config::set_glide_space(space.id());
}

/// Ops that only read, so they still travel to a host while this computer's
/// stop is on.
const HOST_READS: &[&str] = &["snapshot", "find", "apps", "probe", "classify", "settle", "halt", "resume"];

/// The refusal for a host action while this computer's stop is on. Nothing
/// is sent.
fn stopped_here(request: &Value) -> Option<Value> {
    let op = request["op"].as_str().unwrap_or_default();
    (crate::glide_native::is_halted() && !HOST_READS.contains(&op))
        .then(|| json!({"ok": false, "code": "halted", "error": tr("Stopped by the user."), "delivery": "not_delivered"}))
}

/// Runs one engine request in `space`. `Err` means the call itself failed
/// (computer use is off here, or the host could not be reached); a refusal
/// from the engine or the host is an `Ok` reply with `"ok": false`. While
/// this computer's stop is on, a host gets reads only: the user's Stop here
/// also stops a run on a host.
pub fn call(space: &GlideSpace, request: &Value) -> Result<Value, String> {
    match space {
        GlideSpace::Local => {
            count_local();
            crate::computer::glide_step(request)
        }
        GlideSpace::Host { .. } => match stopped_here(request) {
            Some(refusal) => Ok(refusal),
            None => call_host(space, request),
        },
    }
}

/// `call` for one owner of the input lease. On this computer the request goes
/// through the lease (`computer::glide_step_as`), so the user preempts a
/// teammate or agent; a host keeps its own one-device lease.
pub fn call_as(space: &GlideSpace, owner: &crate::glide_lease::Owner, name: &str, request: &Value, label: Option<&str>) -> Result<Value, String> {
    match space {
        GlideSpace::Local => {
            count_local();
            crate::computer::glide_step_as(owner, name, request, label)
        }
        GlideSpace::Host { .. } => match stopped_here(request) {
            Some(refusal) => Ok(refusal),
            None => call_host(space, request),
        },
    }
}

/// Hosts this computer sent Glide calls to since the last `resume_for`, by
/// id, so the user's Stop can reach them (`halt_all_hosts`).
static USED_HOSTS: std::sync::Mutex<Vec<GlideSpace>> = std::sync::Mutex::new(Vec::new());

fn note_used(space: &GlideSpace) {
    let GlideSpace::Host { id, .. } = space else { return };
    let mut used = USED_HOSTS.lock().unwrap_or_else(|p| p.into_inner());
    used.retain(|s| s.id() != Some(id.as_str()));
    used.push(space.clone());
}

/// Names of the hosts `halt_all_hosts` would stop now.
pub fn hosts_in_use() -> Vec<String> {
    USED_HOSTS.lock().unwrap_or_else(|p| p.into_inner()).iter().map(GlideSpace::name).collect()
}

/// Sends the stop to every paired host used since the last `resume_for`, on
/// background threads, and returns at once with how many hosts it is
/// stopping. Call it from the user's Stop, next to `glide_native::halt()`;
/// it does not set this computer's own stop.
pub fn halt_all_hosts() -> usize {
    let hosts = USED_HOSTS.lock().unwrap_or_else(|p| p.into_inner()).clone();
    for host in &hosts {
        let host = host.clone();
        std::thread::spawn(move || {
            let _ = post(&host, "/api/glide/halt", "{}", Duration::from_secs(3));
        });
    }
    hosts.len()
}

/// Stops Glide in `space` at once. The local stop is always set too, so this
/// computer's loop stops at its next check even if the host cannot be reached.
/// Blocks for at most a few seconds for a host: call it off the UI thread.
pub fn halt(space: &GlideSpace) -> bool {
    let local = crate::glide_native::halt();
    match space {
        GlideSpace::Local => local,
        GlideSpace::Host { .. } => post(space, "/api/glide/halt", "{}", Duration::from_secs(3)).is_ok_and(|(_, v)| ok(&v)),
    }
}

/// Lifts the stop for a new request the user made when `glide_native::stops()`
/// read `seen`. For a host, its stop must be lifted too; the host refuses when
/// someone stopped Glide there.
///
/// A new run starts a new set of hosts for `halt_all_hosts`. The host's
/// resume waits for the call in flight there; a `busy` reply is tried once
/// more.
pub fn resume_for(space: &GlideSpace, seen: u64) -> Result<(), String> {
    if !crate::glide_native::resume_for(seen) {
        return Err(tr("Glide was stopped."));
    }
    USED_HOSTS.lock().unwrap_or_else(|p| p.into_inner()).clear();
    if space.is_local() {
        return Ok(());
    }
    let mut reply = call_host(space, &json!({"op": "resume"}))?;
    if reply["code"] == "busy" {
        reply = call_host(space, &json!({"op": "resume"}))?;
    }
    if ok(&reply) { Ok(()) } else { Err(reply["error"].as_str().unwrap_or("The host did not resume Glide.").to_string()) }
}

/// What a host can do now, for the place menu.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HostStatus {
    /// Reads the screen as text and can act.
    Ready,
    /// The host has no readable screen (no desktop session or accessibility).
    NoScreen(String),
    /// Glide for paired devices or computer use is off on the host.
    GlideOff,
    /// The host does not accept this device's token.
    NotPaired,
    /// Another device is using Glide on the host.
    Busy,
    /// The host could not be reached.
    Offline(String),
}

impl HostStatus {
    /// A few words for the menu row.
    pub fn label(&self) -> String {
        match self {
            HostStatus::Ready => tr("Ready"),
            HostStatus::NoScreen(_) => tr("No screen"),
            HostStatus::GlideOff => tr("Glide off"),
            HostStatus::NotPaired => tr("Not paired"),
            HostStatus::Busy => tr("In use"),
            HostStatus::Offline(_) => tr("Offline"),
        }
    }
}

static STATUS: std::sync::OnceLock<std::sync::Mutex<std::collections::HashMap<String, (Instant, HostStatus)>>> = std::sync::OnceLock::new();
const STATUS_TTL: Duration = Duration::from_secs(30);
/// An offline result is kept a short time only, so one slow probe does not
/// hide a host for long.
const OFFLINE_TTL: Duration = Duration::from_secs(5);

/// Probes a host (at most 3 s, like any probe) and caches the result. Call it
/// off the UI thread; `Local` is always ready.
pub fn host_status(space: &GlideSpace) -> HostStatus {
    let GlideSpace::Host { id, .. } = space else { return HostStatus::Ready };
    let probe = json!({"op": "probe"});
    let status = match post(space, "/api/glide", r#"{"op":"probe"}"#, timeout_for(&probe)) {
        Err(e) => HostStatus::Offline(e),
        Ok((401, _)) => HostStatus::NotPaired,
        Ok((403, _)) => HostStatus::GlideOff,
        Ok((409, _)) => HostStatus::Busy,
        Ok((200, v)) if v["tree"] == true => HostStatus::Ready,
        Ok((200, v)) => HostStatus::NoScreen(v["reason"].as_str().unwrap_or_default().to_string()),
        Ok((code, v)) => HostStatus::Offline(v["error"].as_str().map(str::to_string).unwrap_or_else(|| format!("HTTP {code}"))),
    };
    let cache = STATUS.get_or_init(Default::default);
    cache.lock().unwrap_or_else(|p| p.into_inner()).insert(id.clone(), (Instant::now(), status.clone()));
    status
}

/// The last probe of a host within 30 s (5 s when it was offline), without
/// waiting. None means run `host_status` in the background.
pub fn host_status_cached(space: &GlideSpace) -> Option<HostStatus> {
    let GlideSpace::Host { id, .. } = space else { return Some(HostStatus::Ready) };
    let cache = STATUS.get_or_init(Default::default);
    let map = cache.lock().unwrap_or_else(|p| p.into_inner());
    map.get(id).filter(|(at, s)| at.elapsed() < status_ttl(s)).map(|(_, s)| s.clone())
}

fn status_ttl(status: &HostStatus) -> Duration {
    if matches!(status, HostStatus::Offline(_)) { OFFLINE_TTL } else { STATUS_TTL }
}

/// Engine calls that took the local path so far on this thread.
pub fn local_calls() -> u64 {
    LOCAL_CALLS.with(|n| n.get())
}

fn ok(v: &Value) -> bool {
    v["ok"].as_bool().unwrap_or(false)
}

/// How long one call may take, from the op. A `settle` or `do` asks the
/// engine to wait, so it gets that wait plus a margin. A host's `resume`
/// waits for the call in flight there (up to 4 s), so it gets more.
pub fn timeout_for(request: &Value) -> Duration {
    let op = request["op"].as_str().unwrap_or_default();
    let base = match op {
        "resume" => 8,
        "probe" | "classify" | "halt" | "takeover" => 3,
        "do" | "batch" => 25,
        _ => 8,
    };
    let wait_ms = request["timeout_ms"].as_u64().or_else(|| request["settle"]["timeout_ms"].as_u64()).unwrap_or(0).min(30_000);
    Duration::from_secs(base) + Duration::from_millis(wait_ms)
}

fn call_host(space: &GlideSpace, request: &Value) -> Result<Value, String> {
    let op = request["op"].as_str().unwrap_or_default();
    if !crate::remote_server::REMOTE_GLIDE_OPS.contains(&op) {
        return Ok(json!({"ok": false, "code": "unsupported", "error": format!("Glide does not run \"{op}\" on a paired host.")}));
    }
    let body = serde_json::to_string(request).map_err(|e| e.to_string())?;
    if body.len() > crate::remote_server::GLIDE_MAX_BODY {
        return Ok(json!({"ok": false, "code": "bad_request", "error": tr("The Glide request is too large.")}));
    }
    if op != "probe" && op != "halt" {
        note_used(space);
    }
    let started = Instant::now();
    let path = if op == "halt" { "/api/glide/halt" } else { "/api/glide" };
    let (status, mut reply) = post(space, path, &body, timeout_for(request))?;
    let name = space.name();
    if !reply.is_object() {
        return Err(format!("{name} sent a reply Glide cannot read (HTTP {status})."));
    }
    match status {
        200 => {}
        401 => {
            reply = json!({"ok": false, "code": "permission", "error": format!("{name} does not accept this device. Pair it again in Settings > Remote instances.")});
        }
        404 => {
            reply = json!({"ok": false, "code": "unsupported", "error": format!("{name} runs an older Vouy without Glide for paired devices.")});
        }
        _ if !reply["error"].is_string() => {
            reply = json!({"ok": false, "code": "internal", "error": format!("{name} answered HTTP {status}.")});
        }
        _ => {
            if reply["code"].as_str().is_none() {
                reply["code"] = json!("internal");
            }
            reply["ok"] = json!(false);
        }
    }
    if let Some(obj) = reply.as_object_mut() {
        if let Some(host_ms) = obj.get("ms").cloned() {
            obj.insert("host_ms".into(), host_ms);
        }
        obj.insert("ms".into(), json!(crate::glide_native::ms_since(started)));
    }
    Ok(reply)
}

/// Checks a host address before anything is sent to it.
pub fn url_allowed(url: &str) -> Result<(), String> {
    let url = url.trim();
    if url.chars().any(|c| c.is_whitespace() || c.is_control() || c == '"' || c == '\\') {
        return Err(tr("The host address has spaces or quotes in it."));
    }
    let (scheme, rest) = url.split_once("://").ok_or_else(|| tr("The host address must start with https://."))?;
    let authority = rest.split('/').next().unwrap_or_default();
    if authority.is_empty() || authority.contains('@') {
        return Err(tr("The host address has no host name."));
    }
    match scheme.to_ascii_lowercase().as_str() {
        "https" => Ok(()),
        "http" if is_loopback(host_of(authority)) => Ok(()),
        "http" => Err(tr("Use an https:// address (a tunnel) for this host. Plain http:// only works on this computer.")),
        _ => Err(tr("The host address must start with https://.")),
    }
}

/// The host part of `host[:port]` or `[v6]:port`.
fn host_of(authority: &str) -> &str {
    if let Some(rest) = authority.strip_prefix('[') {
        return rest.split(']').next().unwrap_or_default();
    }
    authority.rsplit_once(':').map(|(h, _)| h).unwrap_or(authority)
}

fn is_loopback(host: &str) -> bool {
    host.eq_ignore_ascii_case("localhost") || host.parse::<IpAddr>().is_ok_and(|ip| ip.is_loopback())
}

/// POSTs `body` to the host and returns the status and the JSON reply.
fn post(space: &GlideSpace, path: &str, body: &str, timeout: Duration) -> Result<(u16, Value), String> {
    let GlideSpace::Host { url, token, .. } = space else {
        return Err("Not a host".into());
    };
    let name = space.name();
    url_allowed(url).map_err(|e| format!("{name}: {e}"))?;
    let base = url.trim().trim_end_matches('/');
    let (status, raw) = if base.to_ascii_lowercase().starts_with("https://") {
        post_curl(&format!("{base}{path}"), token, body, timeout)
    } else {
        post_plain(base, path, token, body, timeout)
    }
    .map_err(|e| format!("Can't reach {name}: {e}"))?;
    let value = serde_json::from_slice::<Value>(&raw).unwrap_or(Value::Null);
    Ok((status, value))
}

/// Plain HTTP/1.1 over a socket, for loopback hosts only (see `url_allowed`).
fn post_plain(base: &str, path: &str, token: &str, body: &str, timeout: Duration) -> Result<(u16, Vec<u8>), String> {
    let rest = &base[base.find("://").map(|i| i + 3).unwrap_or(0)..];
    let (authority, prefix) = match rest.find('/') {
        Some(i) => (&rest[..i], rest[i..].trim_end_matches('/')),
        None => (rest, ""),
    };
    let with_port = if authority.starts_with('[') {
        if authority.contains("]:") { authority.to_string() } else { format!("{authority}:80") }
    } else if authority.contains(':') {
        authority.to_string()
    } else {
        format!("{authority}:80")
    };
    let addrs: Vec<_> = with_port.to_socket_addrs().map_err(|e| e.to_string())?.collect();
    let started = Instant::now();
    let mut last_err = String::from("no address");
    let mut stream = None;
    for addr in addrs {
        if !addr.ip().is_loopback() {
            continue;
        }
        match TcpStream::connect_timeout(&addr, CONNECT_TIMEOUT) {
            Ok(s) => {
                stream = Some(s);
                break;
            }
            Err(e) => last_err = e.to_string(),
        }
    }
    let mut stream = stream.ok_or(last_err)?;
    let _ = stream.set_nodelay(true);
    let _ = stream.set_write_timeout(Some(timeout));
    let request = format!(
        "POST {prefix}{path} HTTP/1.1\r\nHost: {authority}\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    stream.write_all(request.as_bytes()).map_err(|e| e.to_string())?;
    let mut raw = Vec::with_capacity(4096);
    let mut buf = [0u8; 16 * 1024];
    loop {
        let left = timeout.checked_sub(started.elapsed()).filter(|d| !d.is_zero()).ok_or_else(|| format!("timed out after {} s", timeout.as_secs()))?;
        let _ = stream.set_read_timeout(Some(left));
        match stream.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => {
                raw.extend_from_slice(&buf[..n]);
                if raw.len() > MAX_REPLY_BYTES {
                    return Err("the reply is too large".into());
                }
                if response_complete(&raw) {
                    break;
                }
            }
            Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {
                return Err(format!("timed out after {} s", timeout.as_secs()));
            }
            Err(e) => return Err(e.to_string()),
        }
    }
    parse_response(&raw)
}

/// True once the headers and `Content-Length` bytes of body are in.
fn response_complete(raw: &[u8]) -> bool {
    let Some(end) = raw.windows(4).position(|w| w == b"\r\n\r\n") else { return false };
    let head = String::from_utf8_lossy(&raw[..end]).to_ascii_lowercase();
    let len = head.lines().find_map(|l| l.strip_prefix("content-length:").and_then(|v| v.trim().parse::<usize>().ok()));
    len.is_some_and(|len| raw.len() >= end + 4 + len)
}

/// Status and body of a raw HTTP/1.1 response.
fn parse_response(raw: &[u8]) -> Result<(u16, Vec<u8>), String> {
    let end = raw.windows(4).position(|w| w == b"\r\n\r\n").ok_or("the host closed the connection")?;
    let head = String::from_utf8_lossy(&raw[..end]);
    let status = head.lines().next().and_then(|l| l.split_whitespace().nth(1)).and_then(|s| s.parse::<u16>().ok()).ok_or("not an HTTP reply")?;
    let mut body = raw[end + 4..].to_vec();
    let len = head.to_ascii_lowercase().lines().find_map(|l| l.strip_prefix("content-length:").and_then(|v| v.trim().parse::<usize>().ok()));
    if let Some(len) = len {
        body.truncate(len);
    }
    Ok((status, body))
}

/// Quotes a value for a curl config file.
fn curl_quote(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// The curl config for one POST. It goes over stdin, so the token is never in
/// the process list.
fn curl_config(url: &str, token: &str, body: &str, timeout: Duration) -> String {
    [
        format!("url = {}", curl_quote(url)),
        "request = \"POST\"".into(),
        format!("header = {}", curl_quote(&format!("Authorization: Bearer {token}"))),
        "header = \"Content-Type: application/json\"".into(),
        format!("data-binary = {}", curl_quote(body)),
        format!("max-time = {:.3}", timeout.as_secs_f64().max(0.5)),
        "connect-timeout = 5".into(),
        "proto = \"=https\"".into(),
        "proto-redir = \"=https\"".into(),
        "max-redirs = 0".into(),
        format!("max-filesize = {MAX_REPLY_BYTES}"),
        "silent".into(),
        "show-error".into(),
        "write-out = \"\\n%{http_code}\"".into(),
    ]
    .join("\n")
        + "\n"
}

/// HTTPS through curl (the app has no TLS library). No redirects are followed.
/// `-q` comes first so a `~/.curlrc` (`insecure`, `location`, `proxy`) is not
/// read. The reply is read as it arrives and curl is stopped once it passes
/// the size cap, also for a chunked reply that `max-filesize` does not stop.
fn post_curl(url: &str, token: &str, body: &str, timeout: Duration) -> Result<(u16, Vec<u8>), String> {
    if !body.starts_with('{') {
        // curl reads a file for a body that starts with @.
        return Err("bad request body".into());
    }
    let mut child = crate::engine::silent_cmd("curl")
        .args(curl_args())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("curl: {e}"))?;
    if let Some(mut stdin) = child.stdin.take() {
        if let Err(e) = stdin.write_all(curl_config(url, token, body, timeout).as_bytes()) {
            let _ = child.kill();
            let _ = child.wait();
            return Err(e.to_string());
        }
    }
    // stderr on its own thread, read to the end so curl never blocks on a
    // full pipe; only its start is kept.
    let stderr = child.stderr.take().map(|mut err| {
        std::thread::spawn(move || {
            let mut kept = Vec::new();
            let mut buf = [0u8; 4096];
            while let Ok(n) = err.read(&mut buf) {
                if n == 0 {
                    break;
                }
                let room = (64 * 1024usize).saturating_sub(kept.len());
                kept.extend_from_slice(&buf[..n.min(room)]);
            }
            kept
        })
    });
    let read = match child.stdout.take() {
        Some(out) => read_capped(out, MAX_REPLY_BYTES + 16),
        None => Ok(Vec::new()),
    };
    if read.is_err() {
        let _ = child.kill();
    }
    let _ = child.wait();
    let err_text = stderr.and_then(|h| h.join().ok()).unwrap_or_default();
    let text = read?;
    // curl's first error line ("curl: (60) SSL certificate problem: ...").
    let curl_error = || {
        let err = String::from_utf8_lossy(&err_text);
        let line = err.lines().map(str::trim).find(|l| !l.is_empty()).unwrap_or_default().to_string();
        if line.is_empty() { "no reply".to_string() } else { line }
    };
    let split = text.iter().rposition(|b| *b == b'\n').ok_or_else(curl_error)?;
    let status = String::from_utf8_lossy(&text[split + 1..]).trim().parse::<u16>().unwrap_or(0);
    if status == 0 {
        return Err(curl_error());
    }
    Ok((status, text[..split].to_vec()))
}

/// curl's arguments: `-q` must be first to skip `~/.curlrc`; the rest of the
/// config comes over stdin.
fn curl_args() -> [&'static str; 3] {
    ["-q", "-K", "-"]
}

/// Reads `r` to the end, or fails once more than `cap` bytes came.
fn read_capped(mut r: impl Read, cap: usize) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(16 * 1024);
    let mut buf = [0u8; 16 * 1024];
    loop {
        match r.read(&mut buf) {
            Ok(0) => return Ok(out),
            Ok(n) => {
                out.extend_from_slice(&buf[..n]);
                if out.len() > cap {
                    return Err("the reply is too large".into());
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e.to_string()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_https_or_this_computer() {
        assert!(url_allowed("https://studio.tail123.ts.net").is_ok());
        assert!(url_allowed("https://x.trycloudflare.com/base/").is_ok());
        assert!(url_allowed("http://127.0.0.1:7341").is_ok());
        assert!(url_allowed("http://localhost:7331").is_ok());
        assert!(url_allowed("http://[::1]:1").is_ok());
        assert!(url_allowed("http://10.0.0.5:7331").is_err());
        assert!(url_allowed("http://host.local").is_err());
        assert!(url_allowed("http://127.0.0.1.evil.com").is_err());
        assert!(url_allowed("http://user@127.0.0.1:1").is_err());
        assert!(url_allowed("ftp://127.0.0.1").is_err());
        assert!(url_allowed("https://a b").is_err());
        assert!(url_allowed("studio.local").is_err());
    }

    #[test]
    fn curl_config_quotes_and_keeps_the_token_off_argv() {
        assert_eq!(curl_quote(r#"a"b\c"#), r#""a\"b\\c""#);
        let cfg = curl_config("https://h.example/api/glide", "t\"k", r#"{"op":"find","text":"a \"b\" \\ c"}"#, Duration::from_secs(8));
        assert!(cfg.contains(r#"header = "Authorization: Bearer t\"k""#));
        assert!(cfg.contains(r#"data-binary = "{\"op\":\"find\",\"text\":\"a \\\"b\\\" \\\\ c\"}""#));
        assert!(cfg.contains("proto = \"=https\""));
        assert!(!cfg.contains("location"));
        // No redirect is followed, also not to another https host.
        assert!(cfg.contains("proto-redir = \"=https\""));
        assert!(cfg.contains("max-redirs = 0"));
        assert!(cfg.contains("max-time = 8.000"));
        // A 1.5 s budget is not cut to 1 s.
        assert!(curl_config("https://h.example", "t", "{}", Duration::from_millis(1500)).contains("max-time = 1.500"));
        // ~/.curlrc is skipped only when -q is the very first argument.
        assert_eq!(curl_args(), ["-q", "-K", "-"]);
    }

    #[test]
    fn an_endless_reply_is_cut_off_at_the_cap() {
        // A host that streams without end: refused once past the cap, not
        // buffered for the whole max-time.
        let err = read_capped(std::io::repeat(b'a'), 64 * 1024).unwrap_err();
        assert_eq!(err, "the reply is too large");
        let ok = read_capped(&b"{\"ok\":true}\n200"[..], 64).unwrap();
        assert_eq!(ok, b"{\"ok\":true}\n200");
    }

    #[test]
    fn offline_status_is_kept_briefly() {
        assert_eq!(status_ttl(&HostStatus::Offline("timed out".into())), Duration::from_secs(5));
        assert_eq!(status_ttl(&HostStatus::Ready), Duration::from_secs(30));
    }

    #[test]
    fn local_stop_keeps_host_actions_here() {
        let _latch = crate::glide_native::test_latch();
        // Port 9 on loopback: a request that is sent fails with "Can't reach".
        let s = GlideSpace::Host { id: "vm-stop".into(), name: "VM".into(), url: "http://127.0.0.1:9".into(), token: "t".into() };
        crate::glide_native::halt();
        let owner = crate::glide_lease::Owner::Crew("ada".into());
        for req in [
            json!({"op": "act", "id": "e1", "action": "press", "ghost": true}),
            json!({"op": "do", "text": "click Send"}),
            json!({"op": "input", "kind": "key", "combo": "enter"}),
            json!({"op": "batch", "steps": [{"op": "act", "id": "e1", "action": "press", "ghost": true}]}),
        ] {
            for reply in [call(&s, &req).unwrap(), call_as(&s, &owner, "Ada", &req, None).unwrap()] {
                assert_eq!(reply["code"], "halted", "{req} -> {reply}");
                assert_eq!(reply["delivery"], "not_delivered");
                assert_eq!(reply["error"], "Stopped by the user.");
            }
        }
        // Reads still travel (and fail here only because nothing listens).
        for req in [json!({"op": "snapshot"}), json!({"op": "probe"}), json!({"op": "find", "query": "x"})] {
            assert!(call(&s, &req).unwrap_err().starts_with("Can't reach VM"), "{req}");
        }
    }

    #[test]
    fn halt_all_hosts_posts_the_stop_to_hosts_in_use() {
        use std::net::TcpListener;
        let _latch = crate::glide_native::test_latch();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let (mut conn, _) = listener.accept().unwrap();
            let _ = conn.set_read_timeout(Some(Duration::from_secs(3)));
            let mut buf = vec![0u8; 4096];
            let n = conn.read(&mut buf).unwrap_or(0);
            let head = String::from_utf8_lossy(&buf[..n]).lines().next().unwrap_or_default().to_string();
            let _ = conn.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 25\r\nConnection: close\r\n\r\n{\"ok\":true,\"halted\":true}");
            let _ = tx.send(head);
        });
        let host = GlideSpace::Host { id: "halt-all".into(), name: "Studio".into(), url: format!("http://127.0.0.1:{port}"), token: "t".into() };
        USED_HOSTS.lock().unwrap().clear();
        note_used(&host);
        note_used(&host);
        assert_eq!(hosts_in_use(), vec!["Studio".to_string()]);
        let t0 = Instant::now();
        assert_eq!(halt_all_hosts(), 1);
        assert!(t0.elapsed() < Duration::from_millis(100), "returns at once");
        let head = rx.recv_timeout(Duration::from_secs(5)).expect("the host got the stop");
        assert_eq!(head, "POST /api/glide/halt HTTP/1.1");
        // A probe alone does not count as using a host.
        USED_HOSTS.lock().unwrap().clear();
        let gone = GlideSpace::Host { id: "gone".into(), name: "Gone".into(), url: "http://127.0.0.1:9".into(), token: "t".into() };
        let _ = call(&gone, &json!({"op": "probe"}));
        assert!(hosts_in_use().is_empty());
        let _ = call(&gone, &json!({"op": "snapshot"}));
        assert_eq!(hosts_in_use(), vec!["Gone".to_string()]);
        USED_HOSTS.lock().unwrap().clear();
    }

    #[test]
    fn timeouts_follow_the_op() {
        assert_eq!(timeout_for(&json!({"op": "probe"})), Duration::from_secs(3));
        assert_eq!(timeout_for(&json!({"op": "resume"})), Duration::from_secs(8));
        assert_eq!(timeout_for(&json!({"op": "snapshot"})), Duration::from_secs(8));
        assert_eq!(timeout_for(&json!({"op": "do", "text": "x"})), Duration::from_secs(25));
        assert_eq!(timeout_for(&json!({"op": "settle", "timeout_ms": 1000})), Duration::from_millis(9000));
        assert_eq!(timeout_for(&json!({"op": "act", "settle": {"timeout_ms": 2000}})), Duration::from_millis(10_000));
    }

    #[test]
    fn debug_hides_the_token() {
        let s = GlideSpace::Host { id: "vm".into(), name: "Test VM".into(), url: "http://127.0.0.1:1".into(), token: "secret-token".into() };
        let shown = format!("{s:?}");
        assert!(shown.contains("Test VM"));
        assert!(!shown.contains("secret-token"));
        assert_eq!(s.name(), "Test VM");
        assert_eq!(s.ui(), crate::glide_ui::GlideSpace::Host("Test VM".into()));
        assert!(GlideSpace::Local.is_local());
    }

    #[test]
    fn reads_raw_responses() {
        let raw = b"HTTP/1.1 403 Forbidden\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":false}extra";
        assert!(response_complete(raw));
        let (status, body) = parse_response(raw).unwrap();
        assert_eq!(status, 403);
        assert_eq!(body, b"{\"ok\":false");
        assert!(!response_complete(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nab"));
    }

    #[test]
    fn refuses_ops_a_host_does_not_run_without_sending() {
        // Other tests turn the stop on; with it on, the refusal is `halted`.
        let _latch = crate::glide_native::test_latch();
        // Port 9 on loopback: nothing should even be tried.
        let s = GlideSpace::Host { id: "vm".into(), name: "VM".into(), url: "http://127.0.0.1:9".into(), token: "t".into() };
        let before = local_calls();
        let reply = call(&s, &json!({"op": "config", "confirm_destructive": false})).unwrap();
        assert_eq!(reply["code"], "unsupported");
        let reply = call(&s, &json!({"op": "click", "x": 1, "y": 1})).unwrap();
        assert_eq!(reply["code"], "unsupported");
        assert_eq!(local_calls(), before);
    }

    /// Live check against a running host (see docs/remote-engine.md):
    /// VOUY_GLIDE_LIVE_URL=http://127.0.0.1:7341 VOUY_GLIDE_LIVE_TOKEN=... with
    /// gtk3-widget-factory open on the host display.
    #[test]
    #[ignore]
    fn live_host_click_menu() {
        let (Ok(url), Ok(token)) = (std::env::var("VOUY_GLIDE_LIVE_URL"), std::env::var("VOUY_GLIDE_LIVE_TOKEN")) else {
            eprintln!("set VOUY_GLIDE_LIVE_URL and VOUY_GLIDE_LIVE_TOKEN");
            return;
        };
        let space = GlideSpace::Host { id: "live".into(), name: "Live host".into(), url, token };
        let before = local_calls();
        let probe = call(&space, &json!({"op": "probe"})).unwrap();
        println!("probe: backend={} host={} client_ms={} host_ms={}", probe["backend"], probe["host"], probe["ms"], probe["host_ms"]);
        assert!(ok(&probe), "{probe}");
        for i in 0..3 {
            let snap = call(&space, &json!({"op": "snapshot", "max_nodes": 300})).unwrap();
            assert!(ok(&snap), "{snap}");
            println!("snapshot {i}: client_ms={} host_ms={}", snap["ms"], snap["host_ms"]);
        }
        for i in 0..3 {
            let reply = call(&space, &json!({"op": "do", "text": "click Menu", "ghost": true})).unwrap();
            println!("click Menu {i}: tier={} say={} client_ms={} host_ms={}", reply["tier"], reply["say"], reply["ms"], reply["host_ms"]);
            assert!(ok(&reply) && reply["done"] == true, "{reply}");
            std::thread::sleep(Duration::from_millis(300));
            let esc = call(&space, &json!({"op": "do", "text": "press escape"})).unwrap();
            println!("press escape {i}: tier={} client_ms={} host_ms={}", esc["tier"], esc["ms"], esc["host_ms"]);
            std::thread::sleep(Duration::from_millis(300));
        }
        assert_eq!(local_calls(), before, "a host run took the local path");
    }

    /// The https path through curl against a local TLS stand-in:
    /// VOUY_GLIDE_TLS_URL=https://localhost:7443 with CURL_CA_BUNDLE set to its
    /// certificate. Checks quoting of an awkward body, the token header and
    /// that a wrong token is refused.
    #[test]
    #[ignore]
    fn live_https_through_curl() {
        let Ok(url) = std::env::var("VOUY_GLIDE_TLS_URL") else {
            eprintln!("set VOUY_GLIDE_TLS_URL");
            return;
        };
        let space = GlideSpace::Host { id: "tls".into(), name: "TLS host".into(), url: url.clone(), token: "tls-token".into() };
        let req = json!({"op": "find", "text": "quote \" backslash \\ newline \n tab \t @file"});
        let reply = call(&space, &req).unwrap();
        println!("https reply: {reply}");
        assert_eq!(reply["echo"], req, "{reply}");
        assert_eq!(reply["path"], "/api/glide");
        assert!(reply["ms"].is_number() && reply["host_ms"] == 0.5);
        assert_eq!(host_status(&space), HostStatus::Ready);
        let bad = GlideSpace::Host { id: "tls2".into(), name: "TLS host".into(), url, token: "wrong".into() };
        let reply = call(&bad, &json!({"op": "probe"})).unwrap();
        assert_eq!(reply["code"], "permission", "{reply}");
    }

    #[test]
    fn unreachable_host_is_a_clear_error() {
        let s = GlideSpace::Host { id: "vm".into(), name: "VM".into(), url: "http://127.0.0.1:9".into(), token: "t".into() };
        let err = call(&s, &json!({"op": "probe"})).unwrap_err();
        assert!(err.starts_with("Can't reach VM"), "{err}");
        let lan = GlideSpace::Host { id: "lan".into(), name: "LAN".into(), url: "http://192.168.1.4:7331".into(), token: "t".into() };
        let err = call(&lan, &json!({"op": "probe"})).unwrap_err();
        assert!(err.contains("https://"), "{err}");
    }
}
