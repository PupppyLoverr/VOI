//! In-process bridge to the Glide computer-use engine (`src/glide/`, Zig).
//!
//! The engine is linked into this binary with the rest of the Zig core. Each
//! call is one JSON request and one JSON reply; see `docs/glide-engine.md`.
//! Calls are serialized behind one mutex because the engine keeps the last
//! snapshot (element ids refer to it). Every reply gets `ms`, the wall time of
//! the call, so callers can show and log latency. `halt` is the exception: it
//! skips the mutex (see `halt`).

use serde_json::{Value, json};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

unsafe extern "C" {
    fn vouy_glide_call(req: *const u8, req_len: usize, out_len: *mut usize) -> *mut u8;
    fn vouy_glide_free(reply: *mut u8, len: usize);
}

static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
/// The app's copy of the engine's emergency stop, set by `halt` and cleared
/// by `resume_for`. The per-OS paths in `computer.rs` act without the engine, so
/// they check this instead.
static HALTED: AtomicBool = AtomicBool::new(false);
/// Counts stops, so a resume for a request made before the latest stop does
/// nothing (see `resume_for`).
static STOPS: AtomicU64 = AtomicU64::new(0);
/// Held only while the latch flips, never during a call, so `halt` never
/// waits long. It keeps a stop from landing between a resume's check and
/// its flip.
static FLIP: Mutex<()> = Mutex::new(());
const HALT_REQUEST: &[u8] = br#"{"op":"halt"}"#;
const RESUME_REQUEST: &[u8] = br#"{"op":"resume"}"#;
static PROBE: OnceLock<Value> = OnceLock::new();
/// The latest probe and when it ran; see `capabilities`.
static CAPS: OnceLock<Mutex<(Instant, Value)>> = OnceLock::new();
/// How long a probe that found something missing is trusted. The user may
/// grant a permission (macOS Accessibility) while the app runs.
const REPROBE_AFTER: Duration = Duration::from_secs(30);

/// Runs one engine request. Errors are engine replies with `"ok": false`
/// passed through as `Ok`; `Err` means the call itself failed.
pub fn call(req: &Value) -> Result<Value, String> {
    let bytes = serde_json::to_vec(req).map_err(|e| e.to_string())?;
    let lock = LOCK.get_or_init(|| Mutex::new(()));
    let _guard = lock.lock().unwrap_or_else(|p| p.into_inner());
    let started = Instant::now();
    let mut value = engine_call(&bytes)?;
    if let Some(obj) = value.as_object_mut() {
        obj.insert("ms".into(), json!(ms_since(started)));
    }
    Ok(value)
}

/// `call`, but only when no other call is under way: `None` when one is.
/// For best-effort requests (such as hiding the overlay for a screenshot)
/// that must not wait behind a long action.
pub fn call_if_idle(req: &Value) -> Option<Result<Value, String>> {
    let bytes = match serde_json::to_vec(req) {
        Ok(b) => b,
        Err(e) => return Some(Err(e.to_string())),
    };
    let lock = LOCK.get_or_init(|| Mutex::new(()));
    let _guard = match lock.try_lock() {
        Ok(g) => g,
        Err(std::sync::TryLockError::Poisoned(p)) => p.into_inner(),
        Err(std::sync::TryLockError::WouldBlock) => return None,
    };
    Some(engine_call(&bytes))
}

/// One request to the engine, without the lock.
fn engine_call(req: &[u8]) -> Result<Value, String> {
    let mut len = 0usize;
    // SAFETY: `req` outlives the call; the engine returns a buffer it
    // allocated, which we copy and hand back with the same length.
    let reply = unsafe {
        let ptr = vouy_glide_call(req.as_ptr(), req.len(), &mut len);
        if ptr.is_null() {
            return Err("Glide engine is out of memory".into());
        }
        let out = std::slice::from_raw_parts(ptr, len).to_vec();
        vouy_glide_free(ptr, len);
        out
    };
    serde_json::from_slice(&reply).map_err(|e| format!("Glide engine reply: {e}"))
}

/// Turns on the engine's emergency stop: until `resume_for`, `act`, `do`,
/// `input` and `batch` fail at once with code `halted`, and a call under way
/// stops at its next check (docs/glide-engine.md, "halt and resume").
///
/// This skips the call lock on purpose. `call` holds that lock for a whole
/// call, so a halt sent through it would wait behind the very action it should
/// stop. The engine allows it: `halt` and `resume` only flip an atomic flag
/// and touch no other engine state. Returns false if the engine did not
/// confirm (the app's own copy is set either way).
pub fn halt() -> bool {
    let _flip = FLIP.lock().unwrap_or_else(|p| p.into_inner());
    let count = STOPS.fetch_add(1, Ordering::SeqCst) + 1;
    HALTED.store(true, Ordering::SeqCst);
    // Waiters for the input lease see the stop and return `halted`.
    crate::glide_lease::global().release_all();
    let confirmed = latch(HALT_REQUEST);
    // A separate `vouy glide mcp` process runs its own engine; it watches
    // this file. The stop above is already set, so a failed write only
    // means that process misses this stop.
    let _ = write_stop_file(&stop_file(), count);
    confirmed
}

/// The file the user's Stop rewrites on every halt, so a separate
/// `vouy glide mcp` process (its own engine) stops too. It holds the stop
/// count as decimal text; readers watch its mtime or contents. Only `halt`
/// writes it.
pub fn stop_file() -> std::path::PathBuf {
    #[cfg(test)]
    {
        std::env::temp_dir().join(format!("vouy-test-{}", std::process::id())).join("glide").join("stop")
    }
    #[cfg(not(test))]
    {
        crate::config::dir().join("glide").join("stop")
    }
}

/// Writes `count` to `path` through a temp file and a rename, so a reader
/// never sees a half-written file and the mtime changes on every stop. The
/// directory is created 0700 and the file is 0600 (Unix).
fn write_stop_file(path: &std::path::Path, count: u64) -> std::io::Result<()> {
    use std::io::Write;
    let dir = path.parent().ok_or_else(|| std::io::Error::other("no directory"))?;
    let mut builder = std::fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(dir)?;
    let tmp = dir.join(format!(".stop-{}-{count}.tmp", std::process::id()));
    let mut open = std::fs::OpenOptions::new();
    open.write(true).create(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut open, 0o600);
    let written = open.open(&tmp).and_then(|mut f| f.write_all(count.to_string().as_bytes()));
    match written.and_then(|_| std::fs::rename(&tmp, path)) {
        Ok(()) => Ok(()),
        Err(e) => {
            let _ = std::fs::remove_file(&tmp);
            Err(e)
        }
    }
}

/// How many stops there have been. Read it when the user makes a request and
/// pass it to `resume_for`.
pub fn stops() -> u64 {
    STOPS.load(Ordering::SeqCst)
}

/// Turns the emergency stop off for a request the user made when `stops`
/// read `seen`. Call it only for a new request from the user, off the UI
/// thread: it waits for the call in flight, so an action that started before
/// the stop ends at its next check instead of carrying on unstopped. Does
/// nothing and returns false if the user stopped again since `seen`.
pub fn resume_for(seen: u64) -> bool {
    let lock = LOCK.get_or_init(|| Mutex::new(()));
    let _guard = lock.lock().unwrap_or_else(|p| p.into_inner());
    let _flip = FLIP.lock().unwrap_or_else(|p| p.into_inner());
    if STOPS.load(Ordering::SeqCst) != seen {
        return false;
    }
    lift()
}

/// Clears the stop in the engine and the app's copy. Hold `FLIP`.
fn lift() -> bool {
    let ok = latch(RESUME_REQUEST);
    HALTED.store(false, Ordering::SeqCst);
    ok
}

/// True while the emergency stop is on. Reads the app's copy, so it is cheap
/// and never waits for the engine.
pub fn is_halted() -> bool {
    HALTED.load(Ordering::SeqCst)
}

fn latch(req: &[u8]) -> bool {
    engine_call(req).is_ok_and(|reply| ok(&reply))
}

/// Serializes tests that use the process-wide emergency stop, and turns the
/// stop off again when dropped, also after a failed assert.
#[cfg(test)]
pub struct TestLatch(#[allow(dead_code)] std::sync::MutexGuard<'static, ()>);

#[cfg(test)]
impl Drop for TestLatch {
    fn drop(&mut self) {
        let _flip = FLIP.lock().unwrap_or_else(|p| p.into_inner());
        lift();
    }
}

#[cfg(test)]
pub fn test_latch() -> TestLatch {
    static TEST_LOCK: Mutex<()> = Mutex::new(());
    TestLatch(TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner()))
}

/// Like `call`, but a failed call becomes an engine-style failure reply
/// (`"code": "internal"`), so callers can treat both the same way.
pub fn call_or_fail(req: &Value) -> Value {
    call(req).unwrap_or_else(|e| json!({"ok": false, "code": "internal", "error": e}))
}

/// Milliseconds since `started`, rounded to two decimals like engine replies.
pub fn ms_since(started: Instant) -> f64 {
    (started.elapsed().as_secs_f64() * 100_000.0).round() / 100.0
}

/// The engine's capabilities as first probed in this process. Use
/// `tree_available`, `input_available` or `probe_summary` for the current
/// state, which picks up permissions granted later.
pub fn probe() -> &'static Value {
    PROBE.get_or_init(run_probe)
}

fn run_probe() -> Value {
    call(&json!({"op": "probe"})).unwrap_or_else(|e| json!({"ok": false, "error": e}))
}

/// The latest probe. A probe that found everything is kept; one that found a
/// gap is repeated after `REPROBE_AFTER`. The engine runs outside the lock.
fn capabilities() -> Value {
    let caps = CAPS.get_or_init(|| Mutex::new((Instant::now(), probe().clone())));
    {
        let cached = caps.lock().unwrap_or_else(|p| p.into_inner());
        if complete(&cached.1) || cached.0.elapsed() < REPROBE_AFTER {
            return cached.1.clone();
        }
    }
    let fresh = run_probe();
    *caps.lock().unwrap_or_else(|p| p.into_inner()) = (Instant::now(), fresh.clone());
    fresh
}

fn complete(p: &Value) -> bool {
    ["tree", "actions", "input"].iter().all(|k| p[*k].as_bool() == Some(true))
}

/// True when the accessibility tree can be read natively.
pub fn tree_available() -> bool {
    capabilities()["tree"].as_bool().unwrap_or(false)
}

/// True when synthetic input can be posted natively.
pub fn input_available() -> bool {
    capabilities()["input"].as_bool().unwrap_or(false)
}

/// True when the reply reports success.
pub fn ok(reply: &Value) -> bool {
    reply["ok"].as_bool().unwrap_or(false)
}

/// The failure code of a reply (`unsupported`, `permission`, ...), or "".
pub fn code(reply: &Value) -> &str {
    reply["code"].as_str().unwrap_or("")
}

/// The probe fields a model or a status line needs.
pub fn probe_summary() -> Value {
    summarize_probe(&capabilities())
}

/// Set when the engine accepted the overlay config and has a native overlay
/// (Linux X11 and Windows), so the older Python overlay is not drawn twice.
static NATIVE_OVERLAY: AtomicBool = AtomicBool::new(false);

/// True when the engine draws the agent cursor itself.
pub fn native_overlay_on() -> bool {
    NATIVE_OVERLAY.load(Ordering::SeqCst)
}

/// `0xRRGGBB` as `#rrggbb`.
pub fn hex(rgb: u32) -> String {
    format!("#{:06x}", rgb & 0xff_ffff)
}

/// A theme colour as `0xRRGGBB`.
pub fn rgb(color: gpui::Hsla) -> u32 {
    let c = gpui::Rgba::from(color);
    let byte = |v: f32| (v.clamp(0.0, 1.0) * 255.0).round() as u32;
    (byte(c.r) << 16) | (byte(c.g) << 8) | byte(c.b)
}

/// The engine's overlay config op (docs/glide-engine.md, "overlay").
pub fn overlay_request(accent: u32, bg: u32, fg: u32, reduce_motion: bool) -> Value {
    json!({"op": "overlay", "enable": true, "accent": hex(accent), "bg": hex(bg), "fg": hex(fg), "reduce_motion": reduce_motion})
}

/// True when an overlay reply means the engine draws the overlay itself:
/// `enabled` is false when the backend has no overlay.
fn overlay_active(reply: &Value) -> bool {
    ok(reply) && reply["overlay"].as_bool() != Some(false) && reply["enabled"].as_bool() != Some(false)
}

/// `overlay_active` for live tests in other modules.
#[cfg(test)]
pub fn overlay_active_for_test(reply: &Value) -> bool {
    overlay_active(reply)
}

/// Sends the theme's colours and the reduced-motion setting to the engine's
/// overlay (Linux and Windows; macOS keeps the Swift HUD). Runs on its own
/// thread. The engine runs `overlay` without its call lock, so this skips
/// ours too and never waits for an action in flight.
pub fn sync_overlay(theme: &crate::theme::Theme, reduce_motion: bool) {
    if !cfg!(any(target_os = "linux", target_os = "windows")) {
        return;
    }
    // A grey accent (the default Graphite) would vanish over light apps.
    let accent = crate::theme::overlay_accent(rgb(theme.accent));
    let req = overlay_request(accent, rgb(theme.canvas), rgb(theme.text), reduce_motion);
    std::thread::spawn(move || {
        let Ok(bytes) = serde_json::to_vec(&req) else { return };
        let on = engine_call(&bytes).is_ok_and(|reply| overlay_active(&reply));
        NATIVE_OVERLAY.store(on, Ordering::SeqCst);
    });
}

/// The engine's `config` request for browser pages: `web` is "auto" or
/// "off", and `profile` is Vouy's own browser profile folder, which the
/// engine tries first and uses for `web_open`.
pub fn web_request(mode: &str, profile: &std::path::Path) -> Value {
    let mode = if mode == "off" { "off" } else { "auto" };
    let profiles: Vec<String> = profile.to_str().filter(|p| !p.is_empty()).map(|p| vec![p.to_string()]).unwrap_or_default();
    json!({"op": "config", "web": mode, "web_profiles": profiles})
}

/// Sends the browser page setting and Vouy's browser profile to the engine.
/// Runs on its own thread; an engine without the fields ignores the reply.
pub fn sync_web() {
    let req = web_request(crate::config::glide_web(), &crate::config::glide_browser_profile());
    std::thread::spawn(move || {
        let _ = call(&req);
    });
}

/// Whether the user is using the mouse or keyboard, from an engine reply.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct UserActivity {
    pub active: bool,
    pub takeovers_20s: u64,
}

/// The `user` object of an `act`, `input`, `do`, `batch` or `takeover`
/// reply. `None` when the backend does not report user input.
pub fn user_activity(reply: &Value) -> Option<UserActivity> {
    let user = reply.get("user").filter(|u| u.is_object())?;
    Some(UserActivity {
        active: user["active"].as_bool().unwrap_or(false),
        takeovers_20s: user["takeovers_20s"].as_u64().unwrap_or(0),
    })
}

/// Two takeovers in 20 seconds: the user is busy, so offer Ghost mode.
pub const BUSY_TAKEOVERS: u64 = 2;

/// True when the reply says the user took over often enough to offer Ghost.
pub fn user_is_busy(reply: &Value) -> bool {
    user_activity(reply).is_some_and(|u| u.takeovers_20s >= BUSY_TAKEOVERS)
}

/// How long the engine waited for the app to settle after an action:
/// `(ms, timed_out)`. `None` when the reply has no settle object.
pub fn settle_info(reply: &Value) -> Option<(f64, bool)> {
    let settle = reply.get("settle").filter(|s| s.is_object())?;
    Some((settle["ms"].as_f64()?, settle["timed_out"].as_bool().unwrap_or(false)))
}

/// The engine's settle op: wait up to `timeout_ms` for the target app to
/// stop changing.
pub fn settle_request(timeout_ms: u64) -> Value {
    json!({"op": "settle", "timeout_ms": timeout_ms.clamp(10, 10_000), "quiet_ms": 50, "idle_ms": 120, "observe": false})
}

/// The engine request for the model's explicit wait of `ms`: like
/// `settle_request`, but it waits the whole time for a first change
/// (`idle_ms` = `timeout_ms`), so a page that starts to load late is still
/// waited for. It ends early only after a change and a quiet spell.
pub fn wait_request(ms: u64) -> Value {
    let mut req = settle_request(ms);
    req["idle_ms"] = req["timeout_ms"].clone();
    req
}

/// True when a settle reply really watched an app. The engine waits at
/// least `idle_ms` (120) for a first change when it can watch; a reply that
/// came back sooner with no change had nothing to watch (no snapshot, or the
/// window could not be read), so a caller's wait should still sleep.
pub fn watched(reply: &Value) -> bool {
    let Some(settle) = reply.get("settle").filter(|s| ok(reply) && s.is_object()) else { return false };
    settle["changes"].as_u64().unwrap_or(0) > 0 || settle["timed_out"] == true || settle["ms"].as_f64().unwrap_or(0.0) >= 100.0
}

/// Starts a new run for takeover counting, so the user's input from before
/// the task is not counted as taking over. Off the UI thread.
pub fn reset_takeovers() {
    let _ = call(&json!({"op": "takeover", "reset": true}));
}

/// True when the engine does not know an op or field yet, so the caller
/// should use its older path.
pub fn unsupported(reply: &Value) -> bool {
    !ok(reply) && matches!(code(reply), "unsupported" | "bad_request")
}

/// Tells the engine whether Live input should wait while the user acts
/// (code `user_active`). Off the UI thread.
pub fn set_yield_to_user(on: bool) -> bool {
    call(&json!({"op": "config", "yield_to_user": on})).is_ok_and(|reply| ok(&reply))
}

/// The engine's view of the user's input right now. `None` when the
/// backend cannot tell.
pub fn takeover() -> Option<UserActivity> {
    call(&json!({"op": "takeover"})).ok().filter(ok).and_then(|reply| user_activity(&reply).or_else(|| {
        // `{"op":"takeover"}` may answer with the fields at the top level.
        reply.get("active").map(|_| UserActivity {
            active: reply["active"].as_bool().unwrap_or(false),
            takeovers_20s: reply["takeovers_20s"].as_u64().unwrap_or(0),
        })
    }))
}

fn summarize_probe(p: &Value) -> Value {
    let reason = p["reason"].as_str().filter(|r| !r.is_empty()).or_else(|| p["error"].as_str()).unwrap_or("");
    json!({
        "backend": p["backend"].as_str().unwrap_or("none"),
        "tree": p["tree"].as_bool().unwrap_or(false),
        "actions": p["actions"].as_bool().unwrap_or(false),
        "input": p["input"].as_bool().unwrap_or(false),
        "reason": reason,
    })
}

#[cfg(test)]
mod tests {
    #[test]
    fn web_request_sends_mode_and_profile() {
        let req = super::web_request("off", std::path::Path::new("/home/u/.vouy/glide/browser"));
        assert_eq!(req["op"], "config");
        assert_eq!(req["web"], "off");
        assert_eq!(req["web_profiles"][0], "/home/u/.vouy/glide/browser");
        // Anything else is auto; an empty path sends no profile.
        let req = super::web_request("maybe", std::path::Path::new(""));
        assert_eq!(req["web"], "auto");
        assert_eq!(req["web_profiles"].as_array().map(Vec::len), Some(0));
    }

    use serde_json::json;

    #[test]
    fn probe_summary_reads_capabilities_and_falls_back_to_the_error() {
        let full = super::summarize_probe(&json!({"ok": true, "backend": "atspi+xtest", "tree": true, "actions": true, "input": false, "reason": "no XTest"}));
        assert_eq!(full, json!({"backend": "atspi+xtest", "tree": true, "actions": true, "input": false, "reason": "no XTest"}));
        let failed = super::summarize_probe(&json!({"ok": false, "code": "internal", "error": "not implemented"}));
        assert_eq!(failed["backend"], "none");
        assert_eq!(failed["tree"], false);
        assert_eq!(failed["reason"], "not implemented");
    }

    #[test]
    fn only_a_probe_with_every_capability_is_kept_for_good() {
        assert!(super::complete(&json!({"ok": true, "tree": true, "actions": true, "input": true})));
        assert!(!super::complete(&json!({"ok": true, "tree": true, "actions": true, "input": false})));
        assert!(!super::complete(&json!({"ok": false, "code": "internal", "error": "not implemented"})));
    }

    #[test]
    fn overlay_config_uses_theme_hex_colours() {
        let req = super::overlay_request(0x2563eb, 0x0a0e17, 0xf0f4fa, true);
        assert_eq!(req, json!({"op": "overlay", "enable": true, "accent": "#2563eb", "bg": "#0a0e17", "fg": "#f0f4fa", "reduce_motion": true}));
        assert_eq!(super::hex(0x0000ff), "#0000ff");
        assert_eq!(super::rgb(gpui::Hsla { h: 0.0, s: 0.0, l: 1.0, a: 1.0 }), 0xffffff);
        assert_eq!(super::rgb(gpui::Hsla { h: 0.0, s: 0.0, l: 0.0, a: 1.0 }), 0x000000);
        assert!(super::overlay_active(&json!({"ok": true})));
        assert!(!super::overlay_active(&json!({"ok": true, "overlay": false})));
        assert!(super::overlay_active(&json!({"ok": true, "overlay": true, "enabled": true})));
        assert!(!super::overlay_active(&json!({"ok": true, "overlay": true, "enabled": false})));
        assert!(!super::overlay_active(&json!({"ok": false, "code": "unsupported"})));
    }

    #[test]
    fn reads_user_activity_and_busy() {
        let reply = json!({"ok": true, "user": {"active": true, "takeovers_20s": 2}});
        assert_eq!(super::user_activity(&reply), Some(super::UserActivity { active: true, takeovers_20s: 2 }));
        assert!(super::user_is_busy(&reply));
        assert!(!super::user_is_busy(&json!({"ok": true, "user": {"active": false, "takeovers_20s": 1}})));
        assert_eq!(super::user_activity(&json!({"ok": true})), None);
        assert!(!super::user_is_busy(&json!({"ok": true})));
    }

    #[test]
    fn reads_settle_and_builds_the_settle_op() {
        assert_eq!(super::settle_info(&json!({"ok": true, "settle": {"ms": 34.5, "changes": 3, "timed_out": false}})), Some((34.5, false)));
        assert_eq!(super::settle_info(&json!({"ok": true, "settle": {"ms": 1000, "timed_out": true}})), Some((1000.0, true)));
        assert_eq!(super::settle_info(&json!({"ok": true})), None);
        let req = super::settle_request(50_000);
        assert_eq!(req["op"], "settle");
        assert_eq!(req["timeout_ms"], 10_000);
        assert_eq!(super::settle_request(0)["timeout_ms"], 10);
        assert!(super::unsupported(&json!({"ok": false, "code": "unsupported"})));
        assert!(super::unsupported(&json!({"ok": false, "code": "bad_request", "error": "unknown op"})));
        assert!(!super::unsupported(&json!({"ok": false, "code": "halted"})));
        assert!(!super::unsupported(&json!({"ok": true})));
    }

    #[test]
    fn a_settle_that_watched_nothing_is_not_a_wait() {
        assert!(super::watched(&json!({"ok": true, "settle": {"ms": 130, "changes": 0, "timed_out": false}})));
        assert!(super::watched(&json!({"ok": true, "settle": {"ms": 40, "changes": 3, "timed_out": false}})));
        assert!(super::watched(&json!({"ok": true, "settle": {"ms": 10, "changes": 0, "timed_out": true}})));
        assert!(!super::watched(&json!({"ok": true, "settle": {"ms": 0, "changes": 0, "timed_out": false}})));
        assert!(!super::watched(&json!({"ok": false, "code": "unsupported"})));
    }

    #[test]
    fn code_is_empty_when_missing() {
        assert_eq!(super::code(&json!({"ok": false, "code": "permission"})), "permission");
        assert_eq!(super::code(&json!({"ok": true})), "");
    }

    #[test]
    fn latch_requests_are_the_engine_ops() {
        let halt: serde_json::Value = serde_json::from_slice(super::HALT_REQUEST).unwrap();
        let resume: serde_json::Value = serde_json::from_slice(super::RESUME_REQUEST).unwrap();
        assert_eq!(halt, json!({"op": "halt"}));
        assert_eq!(resume, json!({"op": "resume"}));
    }

    #[test]
    fn halt_refuses_actions_until_resume() {
        let _latch = super::test_latch();
        // No snapshot is taken, so the engine never reaches the desktop:
        // without the stop this act fails with not_found.
        let act = json!({"op": "act", "id": "e1", "action": "press", "ghost": true});
        assert!(super::halt());
        assert!(super::is_halted());
        let reply = super::call(&act).unwrap();
        assert_eq!(super::code(&reply), "halted", "{reply}");
        assert_eq!(reply["delivery"], "not_delivered");
        assert!(super::resume_for(super::stops()));
        assert!(!super::is_halted());
        let reply = super::call(&act).unwrap();
        assert!(!super::ok(&reply));
        assert_ne!(super::code(&reply), "halted", "{reply}");
    }

    #[test]
    fn every_halt_rewrites_the_stop_file_with_the_count() {
        let _latch = super::test_latch();
        let path = super::stop_file();
        super::halt();
        let first = std::fs::read_to_string(&path).unwrap();
        assert_eq!(first, super::stops().to_string());
        super::halt();
        let second = std::fs::read_to_string(&path).unwrap();
        assert_eq!(second, super::stops().to_string());
        assert_ne!(first, second);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
            assert_eq!(std::fs::metadata(path.parent().unwrap()).unwrap().permissions().mode() & 0o777, 0o700);
        }
        // No temp file is left behind.
        let leftovers = std::fs::read_dir(path.parent().unwrap()).unwrap().filter(|e| e.as_ref().is_ok_and(|e| e.file_name() != "stop")).count();
        assert_eq!(leftovers, 0);
        assert!(super::resume_for(super::stops()));
        let _ = std::fs::remove_dir_all(path.parent().unwrap().parent().unwrap());
    }

    #[test]
    fn halt_does_not_wait_for_the_call_lock() {
        let _latch = super::test_latch();
        let lock = super::LOCK.get_or_init(|| std::sync::Mutex::new(()));
        let held = lock.lock().unwrap_or_else(|p| p.into_inner());
        // `call` is blocked while the lock is held; halt is not.
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let _ = tx.send((super::halt(), super::is_halted()));
        });
        let done = rx.recv_timeout(std::time::Duration::from_secs(5));
        drop(held);
        assert_eq!(done, Ok((true, true)));
    }

    #[test]
    fn resume_waits_for_the_call_in_flight_and_loses_to_a_later_stop() {
        let _latch = super::test_latch();
        super::halt();
        let seen = super::stops();
        let lock = super::LOCK.get_or_init(|| std::sync::Mutex::new(()));
        let held = lock.lock().unwrap_or_else(|p| p.into_inner());
        let waiter = std::thread::spawn(move || super::resume_for(seen));
        std::thread::sleep(std::time::Duration::from_millis(100));
        // The call in flight started before the stop, so it still runs halted.
        assert!(super::is_halted());
        drop(held);
        assert!(waiter.join().unwrap());
        assert!(!super::is_halted());

        // A stop after the request was made wins over that request's resume.
        let seen = super::stops();
        super::halt();
        assert!(!super::resume_for(seen));
        assert!(super::is_halted());
        let reply = super::call(&json!({"op": "act", "id": "e1", "action": "press", "ghost": true})).unwrap();
        assert_eq!(super::code(&reply), "halted", "{reply}");
    }
}
